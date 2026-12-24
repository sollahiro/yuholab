// ローカル正本 → 公開用の反映（PublishSync）。
// 実 Postgres のテストは BLT_TEST_POSTGRES_URL の接続先に専用の DB を 2 つ作って使う。

import FluentKit
import FluentSQLiteDriver
import Foundation
import SQLKit
import Testing
import Vapor

@testable import BltIngestCore
@testable import BltStoreCore

private struct SQLiteName: Decodable, Sendable {
    let name: String
}

@Suite struct PublishTableListTests {
    /// マイグレーションが作る表は、送る表か送らない表のどちらかに入る。
    @Test func everyMigratedTableIsClassified() async throws {
        let app = try await Application.make(.testing)
        do {
            app.databases.use(.sqlite(.testMemory), as: .sqlite)
            registerBltMigrations(app.migrations)
            try await app.autoMigrate()
            let sql = try #require(app.db as? any SQLDatabase)
            let tables = try await sql.raw(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            ).all(decoding: SQLiteName.self).map(\.name)
            let unclassified = tables.filter {
                !publishTables.contains($0) && !publishExcludedTables.contains($0)
            }
            #expect(unclassified == [])
            #expect(publishTables.filter { !tables.contains($0) } == [])
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }

    @Test func neonHostIsRejectedAsSource() {
        #expect(throws: PublishSyncError.self) {
            try requireLocalSource("postgres://u:p@ep-x.ap-southeast-1.aws.neon.tech/neondb?sslmode=require")
        }
        #expect(throws: Never.self) {
            try requireLocalSource("postgres://u:p@localhost:5432/blt?sslmode=disable")
        }
    }
}

@Suite(.serialized) struct PublishSyncPostgresTests {
    private static let postgresURL = ProcessInfo.processInfo.environment["BLT_TEST_POSTGRES_URL"]
    private static let names = ["blt_publish_source", "blt_publish_target"]

    private func withDatabases(
        _ body: (any Database, any Database) async throws -> Void
    ) async throws {
        let admin = try BltCommandDatabase.connect(urlString: Self.postgresURL!, label: "publish-test")
        var opened: [BltCommandDatabase] = []
        do {
            let adminSQL = try #require(admin.db as? any SQLDatabase)
            for name in Self.names {
                try await adminSQL.raw("DROP DATABASE IF EXISTS \(ident: name) WITH (FORCE)").run()
                try await adminSQL.raw("CREATE DATABASE \(ident: name)").run()
                var url = try #require(URLComponents(string: Self.postgresURL!))
                url.path = "/" + name
                let database = try BltCommandDatabase.connect(
                    urlString: try #require(url.string), label: "publish-test")
                opened.append(database)
                try await migrateBltSchema(database)
            }
            try await body(opened[0].db, opened[1].db)
            for database in opened { await database.asyncShutdown() }
            for name in Self.names {
                try await adminSQL.raw("DROP DATABASE IF EXISTS \(ident: name) WITH (FORCE)").run()
            }
        } catch {
            for database in opened { await database.asyncShutdown() }
            await admin.asyncShutdown()
            throw error
        }
        await admin.asyncShutdown()
    }

    private func run(_ statement: String, on db: any Database) async throws {
        let sql = try #require(db as? any SQLDatabase)
        try await sql.raw("\(unsafeRaw: statement)").run()
    }

    private func insertFinancials(_ code: String, value: String, on db: any Database) async throws {
        try await run(
            """
            INSERT INTO company_financials (code, response, cache_version, requested_years, updated_at)
            VALUES ('\(code)', '{"v": "\(value)", "n": 0.1, "a": [1, null]}', 'fin-test', 5, '2026-01-02T03:04:05.123456+09:00')
            """, on: db)
    }

    private func codes(on db: any Database) async throws -> [String] {
        let sql = try #require(db as? any SQLDatabase)
        let rows = try await sql.raw("SELECT code FROM company_financials ORDER BY code").all()
        return try rows.map { try $0.decode(column: "code", as: String.self) }
    }

    @Test(.enabled(if: postgresURL != nil, "BLT_TEST_POSTGRES_URL not set"))
    func publishSendsInsertsUpdatesAndDeletes() async throws {
        try await withDatabases { source, target in
            try await installPublishTracking(on: source)
            try await installPublishTracking(on: source)  // 何度実行してもよい

            for code in ["1001", "1002", "1003"] {
                try await insertFinancials(code, value: "first", on: source)
            }
            try await run(
                "INSERT INTO manual_xbrl_overrides (id, edinet_code, period_end, item, payload, source_doc_id, source_page, reason, created_by, created_at) VALUES (gen_random_uuid(), 'E00001', '2026-03-31', 'capex', '{}', 'S100TEST', 1, 'r', 'test', now())",
                on: source)
            let first = try await publishChanges(source: source, target: target, batchSize: 2)
            #expect(first.contains(PublishTableResult(table: "company_financials", upserts: 3, deletes: 0)))
            #expect(try await codes(on: target) == ["1001", "1002", "1003"])
            #expect(try await differingPublishTables(source: source, target: target) == [])
            #expect(try await pendingPublishChanges(on: source) == [])

            try await run(
                "UPDATE company_financials SET response = '{\"v\": \"second\"}' WHERE code = '1001'", on: source)
            try await run("DELETE FROM company_financials WHERE code = '1002'", on: source)
            try await run("UPDATE company_financials SET code = '1004' WHERE code = '1003'", on: source)
            #expect(try await differingPublishTables(source: source, target: target) == ["company_financials"])
            let second = try await publishChanges(source: source, target: target)
            #expect(second == [PublishTableResult(table: "company_financials", upserts: 2, deletes: 2)])
            #expect(try await codes(on: target) == ["1001", "1004"])
            #expect(try await differingPublishTables(source: source, target: target) == [])
        }
    }

    /// revoke して入れ直した手入力は、有効行の部分一意索引にぶつからない順で届く。
    @Test(.enabled(if: postgresURL != nil, "BLT_TEST_POSTGRES_URL not set"))
    func publishSendsRevokedRowBeforeItsReplacement() async throws {
        try await withDatabases { source, target in
            try await installPublishTracking(on: source)
            let insert =
                "INSERT INTO company_solvency_ratios (id, code, period_end, ratio, created_by, created_at) VALUES (gen_random_uuid(), '8766', '2026-03-31', 200.1, 'test', now())"
            try await run(insert, on: source)
            _ = try await publishChanges(source: source, target: target)
            try await run("UPDATE company_solvency_ratios SET revoked_at = now()", on: source)
            try await run(insert, on: source)
            // 控えの順を、入れ直した行が先になるようにする。
            try await run(
                "UPDATE company_solvency_ratios SET created_by = 'again' WHERE revoked_at IS NOT NULL",
                on: source)
            _ = try await publishChanges(source: source, target: target)
            #expect(try await differingPublishTables(source: source, target: target) == [])
        }
    }

    @Test(.enabled(if: postgresURL != nil, "BLT_TEST_POSTGRES_URL not set"))
    func publishStopsOnTooManyDeletesAndRejectsTruncate() async throws {
        try await withDatabases { source, target in
            try await installPublishTracking(on: source)
            for code in ["1001", "1002"] {
                try await insertFinancials(code, value: "first", on: source)
            }
            _ = try await publishChanges(source: source, target: target)
            try await run("DELETE FROM company_financials", on: source)
            await #expect(throws: PublishSyncError.self) {
                _ = try await publishChanges(source: source, target: target, maxDeletes: 1)
            }
            #expect(try await codes(on: target) == ["1001", "1002"])
            await #expect(throws: (any Error).self) {
                try await run("TRUNCATE company_financials", on: source)
            }
        }
    }

    @Test(.enabled(if: postgresURL != nil, "BLT_TEST_POSTGRES_URL not set"))
    func publishRequiresSetup() async throws {
        try await withDatabases { source, target in
            let isSource = try await isPublishSource(source)
            #expect(isSource == false)
            await #expect(throws: PublishSyncError.self) {
                _ = try await publishChanges(source: source, target: target)
            }
        }
    }
}
