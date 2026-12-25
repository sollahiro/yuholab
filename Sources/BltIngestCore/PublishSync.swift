// Mac のローカル Postgres を正本にし、変わった行だけを公開用の DB（Neon）へ送る。
// 一方通行（ローカル → 公開用）。公開用の行は読み返さない（DB の転送量を使わないため）。
//
// ローカルには `blt_publish.changes`（表と主キーの控え）とトリガーを置く。控えは「この主キーが変わった」
// だけを持ち、送るときにローカルに行があれば upsert、無ければ delete にする。公開用には何も追加しない。
// 手順は .agents/skills/production-ingest/SKILL.md「ローカル正本と publish」。

import BlueTickerCore
import BltStoreCore
import FluentKit
import Foundation
import SQLKit

/// 公開用へ送る表。表を足すマイグレーションはここか `publishExcludedTables` に必ず足す
/// （`PublishSyncTests` が検査する）。
let publishTables = [
    "edinet_documents",
    "edinet_sync_state",
    "edinet_master_snapshot",
    "company_financials",
    "company_breakdowns",
    "company_statements",
    "company_statement_notes",
    "company_overviews",
    "company_icons",
    "company_solvency_ratios",
    "manual_xbrl_overrides",
]

/// 送らない表。`_fluent_migrations` はそれぞれの DB で `migrate` が持つ。
/// `company_filing_sections` と `screen_index` は廃止済み。
let publishExcludedTables: Set<String> = ["_fluent_migrations", "company_filing_sections", "screen_index"]

let publishDefaultBatchSize = 200
/// これを超える削除がたまっていたら止まる（ローカルを誤って空にした場合に公開側を消さないため）。
public let publishDefaultMaxDeletes = 1000

enum PublishSyncError: Error, CustomStringConvertible {
    case databaseUnavailable
    case targetUnavailable
    case sameDatabase
    case sourceIsNeon
    case notSetUp([String])
    case noPrimaryKey(String)
    case schemaMismatch(table: String, columns: [String])
    case tooManyDeletes(count: Int, limit: Int)
    case verificationFailed([String])

    var description: String {
        switch self {
        case .databaseUnavailable:
            return "DATABASE_URL（ローカルの正本）が未設定です。"
        case .targetUnavailable:
            return "\(manualXbrlOverrideWriteDatabaseURLEnv)（公開用の書き込み先）が未設定です。"
        case .sameDatabase:
            return "ローカルの正本と公開用の書き込み先が同じ DB です。"
        case .sourceIsNeon:
            return "DATABASE_URL が Neon を指しています。正本はローカルの Postgres にしてください。"
        case .notSetUp(let tables):
            return "控えのトリガーが無い表があります（\(tables.joined(separator: ", "))）。先に blt-ingest publish setup を実行してください。"
        case .noPrimaryKey(let table):
            return "\(table) に主キーがありません。"
        case .schemaMismatch(let table, let columns):
            return "\(table) の列がローカルと公開用で違います（\(columns.joined(separator: ", "))）。公開用へ migrate してから実行してください。"
        case .tooManyDeletes(let count, let limit):
            return "削除が \(count) 行あり、上限 \(limit) を超えています。意図した削除なら --max-deletes \(count) を付けて実行してください。"
        case .verificationFailed(let tables):
            return "照合で差がありました: \(tables.joined(separator: ", "))"
        }
    }
}

public struct PublishCLIArgs: Sendable {
    public var subcommand: String?
    public var dryRun: Bool
    public var maxDeletes: Int

    public init(subcommand: String? = nil, dryRun: Bool = false, maxDeletes: Int? = nil) {
        self.subcommand = subcommand
        self.dryRun = dryRun
        self.maxDeletes = maxDeletes ?? publishDefaultMaxDeletes
    }
}

public struct PublishTableResult: Equatable, Sendable {
    public var table: String
    public var upserts: Int
    public var deletes: Int
}

public func runPublishCommand(_ args: PublishCLIArgs) async throws {
    guard let sourceURL = bltEnvironmentValue("DATABASE_URL") else {
        throw PublishSyncError.databaseUnavailable
    }
    try requireLocalSource(sourceURL)
    let source = try BltCommandDatabase.connect(urlString: sourceURL, label: "blt-ingest")
    do {
        if args.subcommand == "setup" {
            try await installPublishTracking(on: source.db)
            print("控えのトリガーを置きました（\(publishTables.count) 表）。")
        } else if args.subcommand == nil, args.dryRun {
            printPublishResults(try await pendingPublishChanges(on: source.db), dryRun: true)
        } else {
            guard let targetURL = bltEnvironmentValue(manualXbrlOverrideWriteDatabaseURLEnv) else {
                throw PublishSyncError.targetUnavailable
            }
            guard databaseIdentity(sourceURL) != databaseIdentity(targetURL) else {
                throw PublishSyncError.sameDatabase
            }
            let target = try BltCommandDatabase.connect(urlString: targetURL, label: "blt-ingest")
            do {
                if args.subcommand == "verify" {
                    let differing = try await differingPublishTables(source: source.db, target: target.db)
                    guard differing.isEmpty else { throw PublishSyncError.verificationFailed(differing) }
                    print("照合 OK（\(publishTables.count) 表の件数と要約値が一致）。")
                } else {
                    let results = try await publishChanges(
                        source: source.db, target: target.db, maxDeletes: args.maxDeletes)
                    printPublishResults(results, dryRun: false)
                }
            } catch {
                await target.asyncShutdown()
                throw error
            }
            await target.asyncShutdown()
        }
    } catch {
        await source.asyncShutdown()
        throw error
    }
    await source.asyncShutdown()
}

private func printPublishResults(_ results: [PublishTableResult], dryRun: Bool) {
    let head = dryRun ? "未反映" : "反映"
    if results.isEmpty {
        print("\(head): 変更はありません。")
        return
    }
    for result in results {
        print("\(head): \(result.table) 追加・更新 \(result.upserts) 行、削除 \(result.deletes) 行")
    }
}

/// 正本が公開用（Neon）を指していたら止める。`setup` で本番にトリガーを置かないためのガード。
func requireLocalSource(_ urlString: String) throws {
    if URLComponents(string: urlString)?.host?.hasSuffix("neon.tech") == true {
        throw PublishSyncError.sourceIsNeon
    }
}

/// 同じ DB かの判定に使う（ユーザーや sslmode の違いは無視する）。
private func databaseIdentity(_ urlString: String) -> String {
    guard let url = URLComponents(string: urlString) else { return urlString }
    return "\(url.host ?? ""):\(url.port ?? 5432)\(url.path)"
}

private func sqlDatabase(_ db: any Database) throws -> any SQLDatabase {
    guard let sql = db as? any SQLDatabase else { throw PublishSyncError.databaseUnavailable }
    return sql
}

private func primaryKeyColumns(_ table: String, on sql: any SQLDatabase) async throws -> [String] {
    let rows = try await sql.raw(
        """
        SELECT a.attname::text AS name
        FROM pg_index i
        JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey)
        WHERE i.indrelid = to_regclass(\(bind: "public." + table)) AND i.indisprimary
        ORDER BY a.attnum
        """
    ).all()
    let columns = try rows.map { try $0.decode(column: "name", as: String.self) }
    guard !columns.isEmpty else { throw PublishSyncError.noPrimaryKey(table) }
    return columns
}

private func tableColumns(_ table: String, on sql: any SQLDatabase) async throws -> [String] {
    let rows = try await sql.raw(
        """
        SELECT column_name::text AS name FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = \(bind: table)
        ORDER BY ordinal_position
        """
    ).all()
    return try rows.map { try $0.decode(column: "name", as: String.self) }
}

/// ローカルの正本に控えの表とトリガーを置く（何度実行してもよい）。
func installPublishTracking(on db: any Database) async throws {
    try await db.transaction { tx in
        let sql = try sqlDatabase(tx)
        try await sql.raw("CREATE SCHEMA IF NOT EXISTS blt_publish").run()
        try await sql.raw("CREATE SEQUENCE IF NOT EXISTS blt_publish.seq").run()
        try await sql.raw(
            """
            CREATE TABLE IF NOT EXISTS blt_publish.changes (
                table_name text NOT NULL,
                pk jsonb NOT NULL,
                seq bigint NOT NULL DEFAULT nextval('blt_publish.seq'),
                PRIMARY KEY (table_name, pk)
            )
            """
        ).run()
        try await sql.raw(
            "CREATE INDEX IF NOT EXISTS changes_table_seq ON blt_publish.changes (table_name, seq)"
        ).run()
        try await sql.raw(
            """
            CREATE OR REPLACE FUNCTION blt_publish.record_change() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE
                changed jsonb;
            BEGIN
                FOREACH changed IN ARRAY ARRAY[
                    CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END,
                    CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END
                ] LOOP
                    CONTINUE WHEN changed IS NULL;
                    INSERT INTO blt_publish.changes (table_name, pk)
                    VALUES (TG_TABLE_NAME, (SELECT jsonb_object_agg(c, changed -> c) FROM unnest(TG_ARGV) AS c))
                    ON CONFLICT (table_name, pk) DO UPDATE SET seq = nextval('blt_publish.seq');
                END LOOP;
                RETURN NULL;
            END
            $$
            """
        ).run()
        try await sql.raw(
            """
            CREATE OR REPLACE FUNCTION blt_publish.reject_truncate() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                RAISE EXCEPTION 'TRUNCATE は公開用へ反映できません。DELETE を使ってください';
            END
            $$
            """
        ).run()
        for table in publishTables {
            let keys = try await primaryKeyColumns(table, on: sql)
            let arguments = keys.map { "'\($0)'" }.joined(separator: ", ")
            try await sql.raw("DROP TRIGGER IF EXISTS blt_publish_change ON public.\(ident: table)").run()
            try await sql.raw(
                """
                CREATE TRIGGER blt_publish_change AFTER INSERT OR UPDATE OR DELETE ON public.\(ident: table)
                FOR EACH ROW EXECUTE FUNCTION blt_publish.record_change(\(unsafeRaw: arguments))
                """
            ).run()
            try await sql.raw("DROP TRIGGER IF EXISTS blt_publish_truncate ON public.\(ident: table)").run()
            try await sql.raw(
                """
                CREATE TRIGGER blt_publish_truncate BEFORE TRUNCATE ON public.\(ident: table)
                FOR EACH STATEMENT EXECUTE FUNCTION blt_publish.reject_truncate()
                """
            ).run()
        }
    }
}

/// 控えのトリガーが置かれた正本か（手入力コマンドが書き込み先を決めるのにも使う）。
func isPublishSource(_ db: any Database) async throws -> Bool {
    let sql = try sqlDatabase(db)
    guard sql.dialect.name == "postgresql" else { return false }
    let row = try await sql.raw(
        "SELECT to_regclass('blt_publish.changes') IS NOT NULL AS installed"
    ).first()
    return try row?.decode(column: "installed", as: Bool.self) ?? false
}

/// 手入力（overrides / solvency）の書き込み先。`DATABASE_URL` が控えのある正本ならそこへ書き、
/// そうでなければ明示した WRITE URL。正本があるのに公開用へ直接書くと、正本とずれる。
func manualWriteDatabaseURL() async throws -> String? {
    if let url = bltEnvironmentValue("DATABASE_URL"), (try? requireLocalSource(url)) != nil {
        let database = try BltCommandDatabase.connect(urlString: url, label: "blt-ingest")
        do {
            let isSource = try await isPublishSource(database.db)
            await database.asyncShutdown()
            if isSource { return url }
        } catch {
            await database.asyncShutdown()
            throw error
        }
    }
    return bltEnvironmentValue(manualXbrlOverrideWriteDatabaseURLEnv)
}

private func requirePublishTracking(on sql: any SQLDatabase) async throws {
    let rows = try await sql.raw(
        """
        SELECT c.relname::text AS name FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
        WHERE t.tgname = 'blt_publish_change' AND c.relnamespace = 'public'::regnamespace
        """
    ).all()
    let tracked = Set(try rows.map { try $0.decode(column: "name", as: String.self) })
    let missing = publishTables.filter { !tracked.contains($0) }
    guard missing.isEmpty else { throw PublishSyncError.notSetUp(missing) }
}

/// 控えの主キー `keys`（jsonb 配列）のうち、正本に行が無いもの（= 削除する行）を数える条件。
private func missingRowCondition(table: String, keys: [String]) -> String {
    let match = keys.map { "t.\"\($0)\" = r.\"\($0)\"" }.joined(separator: " AND ")
    return "NOT EXISTS (SELECT 1 FROM public.\"\(table)\" AS t WHERE \(match))"
}

/// まだ送っていない変更を表ごとに数える（正本だけを読む）。
func pendingPublishChanges(on db: any Database) async throws -> [PublishTableResult] {
    let sql = try sqlDatabase(db)
    try await requirePublishTracking(on: sql)
    var results: [PublishTableResult] = []
    for table in publishTables {
        let keys = try await primaryKeyColumns(table, on: sql)
        let row = try await sql.raw(
            """
            SELECT COUNT(*) AS total,
                COUNT(*) FILTER (WHERE \(unsafeRaw: missingRowCondition(table: table, keys: keys))) AS deletes
            FROM blt_publish.changes AS c
            CROSS JOIN LATERAL jsonb_populate_record(NULL::public.\(ident: table), c.pk) AS r
            WHERE c.table_name = \(bind: table)
            """
        ).first()
        let total = try row?.decode(column: "total", as: Int.self) ?? 0
        let deletes = try row?.decode(column: "deletes", as: Int.self) ?? 0
        if total > 0 {
            results.append(PublishTableResult(table: table, upserts: total - deletes, deletes: deletes))
        }
    }
    return results
}

/// 控えの行を公開用へ送り、送れた分の控えを消す。途中で失敗しても、残りは次の実行で送る。
func publishChanges(
    source: any Database, target: any Database, maxDeletes: Int = publishDefaultMaxDeletes,
    batchSize: Int = publishDefaultBatchSize
) async throws -> [PublishTableResult] {
    let sourceSQL = try sqlDatabase(source)
    let targetSQL = try sqlDatabase(target)
    let pending = try await pendingPublishChanges(on: source)
    let deleteCount = pending.reduce(0) { $0 + $1.deletes }
    guard deleteCount <= maxDeletes else {
        throw PublishSyncError.tooManyDeletes(count: deleteCount, limit: maxDeletes)
    }

    var results: [PublishTableResult] = []
    for table in pending.map(\.table) {
        let keys = try await primaryKeyColumns(table, on: sourceSQL)
        let columns = try await tableColumns(table, on: sourceSQL)
        let targetColumns = try await tableColumns(table, on: targetSQL)
        let differing = Set(columns).symmetricDifference(targetColumns)
        guard differing.isEmpty else {
            throw PublishSyncError.schemaMismatch(table: table, columns: differing.sorted())
        }

        // この実行で送るのはここまでの控え。実行中に変わった行は次の実行に回す。
        let limitRow = try await sourceSQL.raw(
            "SELECT COALESCE(MAX(seq), 0) AS seq FROM blt_publish.changes WHERE table_name = \(bind: table)"
        ).first()
        let maxSeq = try limitRow?.decode(column: "seq", as: Int.self) ?? 0

        var result = PublishTableResult(table: table, upserts: 0, deletes: 0)
        while true {
            let batch = try await sourceSQL.raw(
                """
                SELECT COALESCE(jsonb_agg(b.pk), '[]')::text AS keys,
                    COALESCE(jsonb_agg(jsonb_build_object('pk', b.pk, 'seq', b.seq)), '[]')::text AS entries,
                    COUNT(*) AS n
                FROM (
                    SELECT pk, seq FROM blt_publish.changes
                    WHERE table_name = \(bind: table) AND seq <= \(bind: maxSeq)
                    ORDER BY seq LIMIT \(unsafeRaw: String(batchSize))
                ) AS b
                """
            ).first()
            guard let batch, try batch.decode(column: "n", as: Int.self) > 0 else { break }
            let keysJSON = try batch.decode(column: "keys", as: String.self)
            let entriesJSON = try batch.decode(column: "entries", as: String.self)

            let match = keys.map { "t.\"\($0)\" = r.\"\($0)\"" }.joined(separator: " AND ")
            // 手入力の表は「有効な行は 1 つ」の部分一意索引があるので、revoke した行を先に送る。
            let upsertRow = try await sourceSQL.raw(
                """
                SELECT COALESCE(
                    jsonb_agg(to_jsonb(t) ORDER BY (to_jsonb(t) ->> 'revoked_at') IS NULL), '[]'
                )::text AS rows, COUNT(*) AS n
                FROM jsonb_populate_recordset(NULL::public.\(ident: table), \(bind: keysJSON)::jsonb) AS r
                JOIN public.\(ident: table) AS t ON \(unsafeRaw: match)
                """
            ).first()
            let deleteRow = try await sourceSQL.raw(
                """
                SELECT COALESCE(jsonb_agg(e.k), '[]')::text AS keys, COUNT(*) AS n
                FROM jsonb_array_elements(\(bind: keysJSON)::jsonb) AS e(k)
                CROSS JOIN LATERAL jsonb_populate_record(NULL::public.\(ident: table), e.k) AS r
                WHERE \(unsafeRaw: missingRowCondition(table: table, keys: keys))
                """
            ).first()
            let rowsJSON = try upsertRow?.decode(column: "rows", as: String.self) ?? "[]"
            let upserts = try upsertRow?.decode(column: "n", as: Int.self) ?? 0
            let deletedJSON = try deleteRow?.decode(column: "keys", as: String.self) ?? "[]"
            let deletes = try deleteRow?.decode(column: "n", as: Int.self) ?? 0

            try await withDbRetry(context: "publish \(table)") {
                try await target.transaction { tx in
                    let sql = try sqlDatabase(tx)
                    if deletes > 0 {
                        try await deleteRows(table: table, keys: keys, keysJSON: deletedJSON, on: sql)
                    }
                    if upserts > 0 {
                        try await upsertRows(
                            table: table, keys: keys, columns: columns, rowsJSON: rowsJSON, on: sql)
                    }
                }
            }
            try await sourceSQL.raw(
                """
                DELETE FROM blt_publish.changes AS c
                USING jsonb_array_elements(\(bind: entriesJSON)::jsonb) AS e(v)
                WHERE c.table_name = \(bind: table) AND c.pk = e.v -> 'pk' AND c.seq = (e.v ->> 'seq')::bigint
                """
            ).run()
            result.upserts += upserts
            result.deletes += deletes
        }
        results.append(result)
    }
    return results
}

private func quoted(_ columns: [String], prefix: String = "") -> String {
    columns.map { "\(prefix)\"\($0)\"" }.joined(separator: ", ")
}

private func deleteRows(
    table: String, keys: [String], keysJSON: String, on sql: any SQLDatabase
) async throws {
    try await sql.raw(
        """
        DELETE FROM public.\(ident: table) WHERE (\(unsafeRaw: quoted(keys))) IN (
            SELECT \(unsafeRaw: quoted(keys)) FROM jsonb_populate_recordset(NULL::public.\(ident: table), \(bind: keysJSON)::jsonb)
        )
        """
    ).run()
}

private func upsertRows(
    table: String, keys: [String], columns: [String], rowsJSON: String, on sql: any SQLDatabase
) async throws {
    let updates = columns.filter { !keys.contains($0) }
        .map { "\"\($0)\" = EXCLUDED.\"\($0)\"" }.joined(separator: ", ")
    let conflict = updates.isEmpty ? "DO NOTHING" : "DO UPDATE SET \(updates)"
    try await sql.raw(
        """
        INSERT INTO public.\(ident: table) (\(unsafeRaw: quoted(columns)))
        SELECT \(unsafeRaw: quoted(columns)) FROM jsonb_populate_recordset(NULL::public.\(ident: table), \(bind: rowsJSON)::jsonb)
        ON CONFLICT (\(unsafeRaw: quoted(keys))) \(unsafeRaw: conflict)
        """
    ).run()
}

/// 件数と行の要約値が正本と公開用で違う表を返す。公開用が返すのは表ごとに 1 行だけ。
func differingPublishTables(source: any Database, target: any Database) async throws -> [String] {
    var differing: [String] = []
    for table in publishTables {
        let local = try await tableDigest(table, on: source)
        let published = try await tableDigest(table, on: target)
        if local != published { differing.append(table) }
    }
    return differing
}

private func tableDigest(_ table: String, on db: any Database) async throws -> String {
    try await db.transaction { tx in
        let sql = try sqlDatabase(tx)
        // timestamptz の文字列表現はセッションのタイムゾーンで変わる。
        try await sql.raw("SET LOCAL TIME ZONE 'UTC'").run()
        let row = try await sql.raw(
            """
            SELECT COUNT(*)::text || ':' || COALESCE(SUM(hashtextextended(to_jsonb(t)::text, 0)::numeric), 0)::text AS digest
            FROM public.\(ident: table) AS t
            """
        ).first()
        return try row?.decode(column: "digest", as: String.self) ?? ""
    }
}
