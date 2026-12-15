// `blt-ingest solvency`。保険会社の連結規制ESRの手入力（import / list / revoke）。
// 書き込みは WRITE URL 必須。--dry-run は検証と差分の表示だけ。出典 URL は入力ファイルのデータとして持つ（コードに書かない）。
//
// 入力はタブ区切り（1 行目は見出し）: code / period_end / ratio_percent / source_title / source_url

import BltStoreCore
import BlueTickerCore
import FluentKit
import Foundation
import SQLKit

public struct SolvencyRatioInput: Equatable, Sendable {
    public var code: String
    public var periodEnd: String
    public var ratio: Double
    public var sourceTitle: String
    public var sourceURL: String
}

enum SolvencyRatioCommandError: Error, CustomStringConvertible {
    case invalidUsage(String)
    case invalidInput(line: Int, reason: String)
    case writeDatabaseURLMissing
    case databaseUnavailable
    case activeExists(code: String, periodEnd: String)
    case notFound

    var description: String {
        switch self {
        case .invalidUsage(let message): return message
        case .invalidInput(let line, let reason): return "入力の \(line) 行目: \(reason)"
        case .writeDatabaseURLMissing:
            return "\(manualXbrlOverrideWriteDatabaseURLEnv) が未設定です。solvency import / revoke の書き込みには本番 WRITE URL の明示が必要です。"
        case .databaseUnavailable: return "DATABASE_URL が未設定です。solvency list / --dry-run には DB 接続が必要です。"
        case .activeExists(let code, let periodEnd):
            return "有効な値が既にあります（\(code) \(periodEnd)）。差し替えるなら --replace を付けます。"
        case .notFound: return "対象の値が見つかりません。"
        }
    }
}

/// タブ区切りの入力を検証して読む。1 行目は見出し（code で始まる）。空行は読み飛ばす。
public func parseSolvencyRatioInput(_ text: String) throws -> [SolvencyRatioInput] {
    var rows: [SolvencyRatioInput] = []
    var seen = Set<String>()
    for (offset, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let line = offset + 1
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || (offset == 0 && trimmed.hasPrefix("code")) { continue }
        let cells = raw.split(separator: "\t", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard cells.count == 5 else {
            throw SolvencyRatioCommandError.invalidInput(line: line, reason: "列は 5 つ（code, period_end, ratio_percent, source_title, source_url）です")
        }
        let (code, periodEnd, ratioText, title, url) = (cells[0], cells[1], cells[2], cells[3], cells[4])
        guard code.range(of: #"^[0-9]{3}[0-9A-Z]$"#, options: .regularExpression) != nil else {
            throw SolvencyRatioCommandError.invalidInput(line: line, reason: "code は 4 桁の銘柄コードです: \(code)")
        }
        guard periodEnd.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else {
            throw SolvencyRatioCommandError.invalidInput(line: line, reason: "period_end は YYYY-MM-DD です: \(periodEnd)")
        }
        guard let ratio = Double(ratioText), ratio > 0, ratio < 2000 else {
            throw SolvencyRatioCommandError.invalidInput(line: line, reason: "ratio_percent は 0 より大きい％の数値です: \(ratioText)")
        }
        guard !title.isEmpty else {
            throw SolvencyRatioCommandError.invalidInput(line: line, reason: "source_title が空です")
        }
        guard url.hasPrefix("https://"), !url.contains(" ") else {
            throw SolvencyRatioCommandError.invalidInput(line: line, reason: "source_url は https の URL です: \(url)")
        }
        guard seen.insert("\(code)|\(periodEnd)").inserted else {
            throw SolvencyRatioCommandError.invalidInput(line: line, reason: "同じ code と period_end が重複しています")
        }
        rows.append(
            SolvencyRatioInput(code: code, periodEnd: periodEnd, ratio: ratio, sourceTitle: title, sourceURL: url))
    }
    return rows
}

public struct SolvencyRatioCLIArgs: Sendable {
    public var subcommand: String
    public var file: String?
    public var createdBy: String?
    public var dryRun: Bool
    public var replace: Bool
    public var code: String?
    public var periodEnd: String?
    public var includeRevoked: Bool

    public init(
        subcommand: String, file: String? = nil, createdBy: String? = nil, dryRun: Bool = false,
        replace: Bool = false, code: String? = nil, periodEnd: String? = nil, includeRevoked: Bool = false
    ) {
        self.subcommand = subcommand
        self.file = file
        self.createdBy = createdBy
        self.dryRun = dryRun
        self.replace = replace
        self.code = code
        self.periodEnd = periodEnd
        self.includeRevoked = includeRevoked
    }
}

public func runSolvencyRatioCommand(_ args: SolvencyRatioCLIArgs) async throws {
    switch args.subcommand {
    case "import": try await runSolvencyImport(args)
    case "list": try await runSolvencyList(args)
    case "revoke": try await runSolvencyRevoke(args)
    default:
        throw SolvencyRatioCommandError.invalidUsage("solvency のサブコマンドは import / list / revoke です")
    }
}

func activeSolvencyRow(code: String, periodEnd: String, on db: Database) async throws -> CompanySolvencyRatioRow? {
    try await CompanySolvencyRatioRow.query(on: db)
        .filter(\.$code == code)
        .filter(\.$periodEnd == periodEnd)
        .filter(.sql(SQLRaw("revoked_at IS NULL")))
        .first()
}

/// 1 件を入れる。有効行があれば `replace` のときだけ取り消して入れ直す。差し替え前の値（あれば）を返す。
@discardableResult
func importSolvencyRatio(
    _ input: SolvencyRatioInput, createdBy: String, replace: Bool, on db: Database, now: Date = Date()
) async throws -> Double? {
    var previous: Double?
    if let existing = try await activeSolvencyRow(code: input.code, periodEnd: input.periodEnd, on: db) {
        guard replace else {
            throw SolvencyRatioCommandError.activeExists(code: input.code, periodEnd: input.periodEnd)
        }
        previous = existing.ratio
        existing.revokedAt = now
        try await existing.update(on: db)
    }
    try await CompanySolvencyRatioRow(
        code: input.code, periodEnd: input.periodEnd, ratio: input.ratio,
        sourceTitle: input.sourceTitle, sourceURL: input.sourceURL, createdBy: createdBy
    ).create(on: db)
    return previous
}

func runSolvencyImport(_ args: SolvencyRatioCLIArgs) async throws {
    guard let path = args.file, !path.isEmpty else {
        throw SolvencyRatioCommandError.invalidUsage("solvency import には --file <path.tsv> が必要です")
    }
    guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else {
        throw SolvencyRatioCommandError.invalidUsage("指定されたファイルが読めません: \(path)")
    }
    let inputs = try parseSolvencyRatioInput(text)
    let createdBy = args.createdBy ?? "cli"
    try await withSolvencyDatabase(write: !args.dryRun) { db in
        var results: [[String: Any]] = []
        for input in inputs {
            let existing = try await activeSolvencyRow(code: input.code, periodEnd: input.periodEnd, on: db)
            var entry: [String: Any] = [
                "code": input.code, "period_end": input.periodEnd, "ratio": input.ratio,
                "current": existing?.ratio as Any? ?? NSNull(),
            ]
            if args.dryRun {
                entry["action"] = existing == nil ? "insert" : (args.replace ? "replace" : "skip_active_exists")
            } else {
                try await importSolvencyRatio(input, createdBy: createdBy, replace: args.replace, on: db)
                entry["action"] = existing == nil ? "inserted" : "replaced"
            }
            results.append(entry)
        }
        print(solvencyPrettyJSON(["dry_run": args.dryRun, "rows": results]))
    }
}

func runSolvencyList(_ args: SolvencyRatioCLIArgs) async throws {
    try await withSolvencyDatabase(write: false) { db in
        var query = CompanySolvencyRatioRow.query(on: db)
        if let code = args.code { query = query.filter(\.$code == code) }
        if !args.includeRevoked { query = query.filter(.sql(SQLRaw("revoked_at IS NULL"))) }
        let rows = try await query.sort(\.$code, .ascending).sort(\.$periodEnd, .ascending).all()
        let listed = rows.map { row -> [String: Any] in
            [
                "id": row.id?.uuidString ?? "", "code": row.code, "period_end": row.periodEnd, "ratio": row.ratio,
                "source_title": row.sourceTitle, "source_url": row.sourceURL, "created_by": row.createdBy,
                "revoked_at": row.revokedAt.map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull(),
            ]
        }
        print(solvencyPrettyJSON(["solvency_ratios": listed]))
    }
}

func runSolvencyRevoke(_ args: SolvencyRatioCLIArgs) async throws {
    guard let code = args.code, !code.isEmpty, let periodEnd = args.periodEnd, !periodEnd.isEmpty else {
        throw SolvencyRatioCommandError.invalidUsage("solvency revoke には --code と --period-end が必要です")
    }
    try await withSolvencyDatabase(write: !args.dryRun) { db in
        guard let row = try await activeSolvencyRow(code: code, periodEnd: periodEnd, on: db) else {
            throw SolvencyRatioCommandError.notFound
        }
        if args.dryRun {
            print(solvencyPrettyJSON(["dry_run": true, "would_revoke": ["code": code, "period_end": periodEnd, "ratio": row.ratio]]))
            return
        }
        row.revokedAt = Date()
        try await row.update(on: db)
        print(solvencyPrettyJSON(["revoked": true, "code": code, "period_end": periodEnd, "ratio": row.ratio]))
    }
}

private func withSolvencyDatabase(write: Bool, _ body: (any Database) async throws -> Void) async throws {
    let urlString: String
    if write {
        guard let writeURL = bltEnvironmentValue(manualXbrlOverrideWriteDatabaseURLEnv) else {
            throw SolvencyRatioCommandError.writeDatabaseURLMissing
        }
        urlString = writeURL
    } else {
        guard let url = bltEnvironmentValue("DATABASE_URL") else { throw SolvencyRatioCommandError.databaseUnavailable }
        urlString = url
    }
    let app = try BltCommandDatabase.connect(urlString: urlString, label: "blt-ingest")
    do {
        if write { try await migrateBltSchema(app) }
        try await body(app.db)
    } catch {
        await app.asyncShutdown()
        throw error
    }
    await app.asyncShutdown()
}

private func solvencyPrettyJSON(_ value: [String: Any]) -> String {
    let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    return String(data: data ?? Data(), encoding: .utf8) ?? "{}"
}
