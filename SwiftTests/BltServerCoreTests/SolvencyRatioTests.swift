// 保険会社の連結規制ESR（手入力）の検証: TSV の入力検査、取り込み・差し替え・読み出し（インメモリ SQLite）。
// 本番は Postgres。ここでは migration の実走と、有効行だけが esr として重なることを確かめる。

import Fluent
import FluentSQLiteDriver
import Foundation
import Testing
import Vapor

@testable import BltIngestCore
@testable import BltServerCore
@testable import BltStoreCore

private func withSolvencyApp(_ body: (Application) async throws -> Void) async throws {
    let app = try await Application.make(.testing)
    do {
        app.databases.use(.sqlite(.testMemory), as: .sqlite)
        app.migrations.add(CreateCompanySolvencyRatios())
        try await app.autoMigrate()
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

@Suite struct SolvencyRatioInputTests {
    @Test func parsesHeaderAndRows() throws {
        let text = "code\tperiod_end\tratio_percent\n8766\t2026-03-31\t207.8\n\n7181\t2026-03-31\t180.8\n"
        let rows = try parseSolvencyRatioInput(text)
        #expect(rows.count == 2)
        #expect(rows[0] == SolvencyRatioInput(code: "8766", periodEnd: "2026-03-31", ratio: 207.8))
        #expect(rows[1].code == "7181")
    }

    @Test func rejectsBadRows() {
        let bad = [
            "8766\t2026-03-31",  // 列が足りない
            "87\t2026-03-31\t207.8",  // code が 4 桁でない
            "8766\t2026/03/31\t207.8",  // 日付の形式
            "8766\t2026-03-31\t0",  // 0 以下
            "8766\t2026-03-31\t2500",  // 大きすぎる
            "8766\t2026-03-31\tabc",  // 数値でない
            "8766\t2026-03-31\t207.8\n8766\t2026-03-31\t208.0",  // 重複
        ]
        for text in bad {
            #expect(throws: (any Error).self) { try parseSolvencyRatioInput(text) }
        }
    }
}

@Suite struct SolvencyRatioStoreTests {
    @Test func importThenReadReturnsRatioByPeriodEnd() async throws {
        try await withSolvencyApp { app in
            let input = SolvencyRatioInput(code: "8766", periodEnd: "2026-03-31", ratio: 207.8)
            try await importSolvencyRatio(input, createdBy: "test", replace: false, on: app.db)
            let ratios = await loadSolvencyRatios(code: "8766", db: app.db)
            #expect(ratios == ["2026-03-31": 207.8])
            #expect(await loadSolvencyRatios(code: "7203", db: app.db).isEmpty)
        }
    }

    @Test func activeValueNeedsReplaceAndKeepsOnlyNewActive() async throws {
        try await withSolvencyApp { app in
            let first = SolvencyRatioInput(code: "7181", periodEnd: "2026-03-31", ratio: 181)
            try await importSolvencyRatio(first, createdBy: "test", replace: false, on: app.db)
            let second = SolvencyRatioInput(code: "7181", periodEnd: "2026-03-31", ratio: 180.8)
            await #expect(throws: (any Error).self) {
                try await importSolvencyRatio(second, createdBy: "test", replace: false, on: app.db)
            }
            let previous = try await importSolvencyRatio(second, createdBy: "test", replace: true, on: app.db)
            #expect(previous == 181)
            #expect(await loadSolvencyRatios(code: "7181", db: app.db) == ["2026-03-31": 180.8])
            let all = try await CompanySolvencyRatioRow.query(on: app.db).count()
            #expect(all == 2)  // 差し替え前は取り消しとして残る
        }
    }

    @Test func revokedValueIsNotRead() async throws {
        try await withSolvencyApp { app in
            let input = SolvencyRatioInput(code: "8630", periodEnd: "2026-03-31", ratio: 224.9)
            try await importSolvencyRatio(input, createdBy: "test", replace: false, on: app.db)
            let row = try #require(try await activeSolvencyRow(code: "8630", periodEnd: "2026-03-31", on: app.db))
            row.revokedAt = Date()
            try await row.update(on: app.db)
            #expect(await loadSolvencyRatios(code: "8630", db: app.db).isEmpty)
        }
    }

    @Test func missingTableReadsAsEmpty() async throws {
        let app = try await Application.make(.testing)
        app.databases.use(.sqlite(.testMemory), as: .sqlite)
        #expect(await loadSolvencyRatios(code: "8766", db: app.db).isEmpty)
        try await app.asyncShutdown()
    }
}
