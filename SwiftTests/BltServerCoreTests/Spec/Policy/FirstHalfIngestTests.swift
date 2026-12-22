// 上期（H1）取り込み（`--stages financials-h1`）: まだ読んでいない半期・第2四半期の書類だけを読み、
// 格納行の上期だけを足す（通期・high_water・cache_version は変えない）。通期の組み直しは上期を引き継ぐ。
// 書類の読み取りはフェイクを注入する（EDINET 非依存）。

@testable import BlueTickerCore
import Fluent
import FluentSQLiteDriver
import Foundation
import Testing
import Vapor

@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore

private func withMigratedApp(_ body: (Application) async throws -> Void) async throws {
    let app = try await Application.make(.testing)
    do {
        app.databases.use(.sqlite(.testMemory), as: .sqlite)
        app.migrations.add(CreateEdinetDocument())
        app.migrations.add(AddParentDocIDToEdinetDocuments())
        app.migrations.add(CreateCompanyFinancials())
        app.migrations.add(CreateCompanyHalfFinancials())
        app.migrations.add(AddHighWaterToCompanyFinancials())
        app.migrations.add(AddAssemblyFingerprintToCompanyFinancials())
        app.migrations.add(AddLlmAuditToCompanyFinancials())
        try await app.autoMigrate()
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

private func seedDocument(
    _ docID: String, docTypeCode: String, periodStart: String?, periodEnd: String?,
    description: String = "", submit: String = "2025-01-01 09:00", secCode: String = "72010",
    db: Database
) async throws {
    let model = EdinetDocument()
    model.id = docID
    model.edinetCode = "E02142"
    model.secCode = secCode
    model.filerName = "テスト自動車株式会社"
    model.docTypeCode = docTypeCode
    model.ordinanceCode = Api.ordinanceCompanyDisclosure
    model.periodStart = periodStart
    model.periodEnd = periodEnd
    model.submitDateTime = submit
    model.docDescription = description
    try await model.create(on: db)
}

private func makeResponse(code: String, years: [(fyEnd: String, sales: Double)]) throws -> FinancialsResponse {
    let dict: [String: Any] = [
        "schema_version": 5, "code": code, "name": "テスト", "sector": "", "market": "",
        "currency": "JPY", "unit": "百万円",
        "years": years.map {
            ["fy_end": $0.fyEnd, "sales": $0.sales, "operating_profit": 500.0, "net_profit": 100.0]
        },
    ]
    return try JSONDecoder().decode(
        FinancialsResponse.self, from: JSONSerialization.data(withJSONObject: dict))
}

/// 通期の組み立ての呼び出し回数（@Sendable クロージャから数える）。
private final class FirstHalfIngestCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _full = 0
    private var _append = 0
    var full: Int { lock.withLock { _full } }
    var append: Int { lock.withLock { _append } }
    func addFull() { lock.withLock { _full += 1 } }
    func addAppend() { lock.withLock { _append += 1 } }
}

/// 読んだ書類を記録するフェイク。
private final class FakeFirstHalfReader: @unchecked Sendable {
    private let lock = NSLock()
    private var _reads: [String] = []
    let values: [String: FirstHalfIncomeReadResult]

    init(_ values: [String: FirstHalfIncomeReadResult]) { self.values = values }

    var reads: [String] { lock.withLock { _reads } }

    func read(_ filing: FirstHalfFiling) -> FirstHalfIncomeReadResult {
        lock.withLock { _reads.append(filing.docID) }
        return values[filing.docID] ?? .failed
    }
}

/// 有報 2 期（2025-03・2024-03）と、上期の書類（2026-03 期の半期、2025-03 期の半期、2024-03 期の第2四半期）。
private func seedNissanLikeDocuments(db: Database) async throws {
    try await seedDocument(
        "A25", docTypeCode: "120", periodStart: "2024-04-01", periodEnd: "2025-03-31",
        submit: "2025-06-24 15:00", db: db)
    try await seedDocument(
        "A24", docTypeCode: "120", periodStart: "2023-04-01", periodEnd: "2024-03-31",
        submit: "2024-06-25 15:00", db: db)
    try await seedDocument(
        "H26", docTypeCode: "160", periodStart: "2025-04-01", periodEnd: "2026-03-31",
        description: "半期報告書－第127期(2025/04/01－2026/03/31)", submit: "2025-11-12 15:00", db: db)
    try await seedDocument(
        "H25", docTypeCode: "160", periodStart: "2024-04-01", periodEnd: "2024-09-30",
        description: "半期報告書－第126期(2024/04/01－2025/03/31)", submit: "2024-11-13 15:00", db: db)
    try await seedDocument(
        "Q24", docTypeCode: "140", periodStart: "2023-04-01", periodEnd: "2023-09-30",
        description: "四半期報告書－第125期第2四半期(2023/07/01－2023/09/30)", submit: "2023-11-10 15:00",
        db: db)
    try await seedDocument(
        "Q24Q1", docTypeCode: "140", periodStart: "2023-04-01", periodEnd: "2023-06-30",
        description: "四半期報告書－第125期第1四半期(2023/04/01－2023/06/30)", submit: "2023-08-10 15:00",
        db: db)
}

private func seedFinancialsRow(db: Database) async throws {
    let response = try makeResponse(
        code: "7201", years: [("2025-03-31", 12_633), ("2024-03-31", 12_685)])
    try await storeCompanyFinancials(
        existing: nil, code: "7201", years: 6, response: response, highWater: "2025-06-24 15:00", db: db)
}

private let nissanValues: [String: FirstHalfIncomeReadResult] = [
    "H26": .values(sales: 5_578_000_000, operatingProfit: -27_700_000_000, netProfit: -2_219_000_000),
    "H25": .values(sales: 5_982_000_000, operatingProfit: 32_900_000_000, netProfit: 19_000_000),
    "Q24": .values(sales: 6_177_000_000, netProfit: 286_000_000),
]

@Suite struct FirstHalfIngestTests {
    @Test func addsUnreadFirstHalvesWithoutTouchingAnnualRow() async throws {
        try await withMigratedApp { app in
            try await seedNissanLikeDocuments(db: app.db)
            try await seedFinancialsRow(db: app.db)
            let reader = FakeFirstHalfReader(nissanValues)

            let first = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            #expect(first == FirstHalfIngestSummary(attempted: 1, stored: 1, failed: 0, skipped: 0))
            #expect(Set(reader.reads) == ["H25", "Q24", "H26"])

            let row = try #require(try await CompanyFinancials.find("7201", on: app.db))
            #expect(row.highWater == "2025-06-24 15:00")
            #expect(row.cacheVersion == companyFinancialsCacheVersion)
            #expect(row.response.years[0].h1Sales == 5_982)
            #expect(row.response.years[0].h1NetProfit == 19)
            #expect(row.response.years[0].h1OperatingProfit == 32_900)
            #expect(row.response.years[0].h1DocId == "H25")
            #expect(row.response.years[0].sales == 12_633)
            #expect(row.response.years[1].h1OperatingProfit == nil)
            #expect(row.response.years[1].h1DocId == "Q24")
            #expect(row.response.years[1].h1NetProfit == 286)
            #expect(row.response.latestFirstHalf?.docID == "H26")
            #expect(row.response.latestFirstHalf?.netProfit == -2_219)
            #expect(row.response.latestFirstHalf?.operatingProfit == -27_700)

            // 2 回目は読み済みなので何も読まない。
            let second = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            #expect(second == FirstHalfIngestSummary(attempted: 0, stored: 0, failed: 0, skipped: 1))
            #expect(reader.reads.count == 3)

            // `--codes` で外した社は数えない。
            let other = try await runFirstHalfIngest(
                db: app.db, limit: nil, explicitCodes: ["9999"]) { reader.read($0) }
            #expect(other == FirstHalfIngestSummary(attempted: 0, stored: 0, failed: 0, skipped: 0))
        }
    }

    @Test func downloadFailureIsRetriedNextRun() async throws {
        try await withMigratedApp { app in
            try await seedNissanLikeDocuments(db: app.db)
            try await seedFinancialsRow(db: app.db)
            let failing = FakeFirstHalfReader([:])
            let first = try await runFirstHalfIngest(db: app.db, limit: nil) { failing.read($0) }
            #expect(first == FirstHalfIngestSummary(attempted: 1, stored: 0, failed: 1, skipped: 0))
            let row = try #require(try await CompanyFinancials.find("7201", on: app.db))
            #expect(row.response.years[0].h1DocId == nil)

            let reader = FakeFirstHalfReader(nissanValues)
            let second = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            #expect(second.stored == 1)
            #expect(Set(reader.reads) == ["H25", "Q24", "H26"])
        }
    }

    /// EDINET から取れない既知の半期報告書は、読みに行かない。
    @Test func unavailableDocumentsAreNeverRead() async throws {
        try await withMigratedApp { app in
            try await seedNissanLikeDocuments(db: app.db)
            try await seedDocument(
                "S100R2Z9", docTypeCode: "160", periodStart: "2022-10-01", periodEnd: "2023-09-30",
                description: "半期報告書－第123期(2022/10/01－2023/09/30)", submit: "2023-06-27 10:11",
                db: app.db)
            try await seedFinancialsRow(db: app.db)
            let reader = FakeFirstHalfReader(nissanValues)
            _ = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            #expect(!reader.reads.contains("S100R2Z9"))
        }
    }

    /// 書類は読めたが値が取れなかった年度も書類を記録し、次回また読まない。
    @Test func emptyReadingIsRecordedSoItIsNotReadAgain() async throws {
        try await withMigratedApp { app in
            try await seedNissanLikeDocuments(db: app.db)
            try await seedFinancialsRow(db: app.db)
            var values = nissanValues
            values["H26"] = .values(sales: nil, netProfit: nil)
            let reader = FakeFirstHalfReader(values)
            _ = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            let row = try #require(try await CompanyFinancials.find("7201", on: app.db))
            #expect(row.response.latestFirstHalf?.docID == "H26")
            #expect(row.response.jsonObject()["latest_h1"] is NSNull)

            let again = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            #expect(again.attempted == 0)
        }
    }

    /// 通期の組み直し（financials ステージ）は上期の書類を読まず、格納行の上期を引き継ぐ。
    @Test func annualRebuildCarriesOverFirstHalf() async throws {
        try await withMigratedApp { app in
            try await seedNissanLikeDocuments(db: app.db)
            try await seedFinancialsRow(db: app.db)
            let reader = FakeFirstHalfReader(nissanValues)
            _ = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }

            let rebuilt = try await runFinancialsIngest(
                db: app.db, years: 6, limit: nil, forceCodes: ["7201"]
            ) { code in
                guard let response = try? makeResponse(
                    code: code, years: [("2025-03-31", 12_633), ("2024-03-31", 12_685)])
                else { return .failed }
                return .success(response)
            }
            #expect(rebuilt.stored == 1)
            let row = try #require(try await CompanyFinancials.find("7201", on: app.db))
            #expect(row.response.years[0].h1DocId == "H25")
            #expect(row.response.years[1].h1DocId == "Q24")
            #expect(row.response.latestFirstHalf?.docID == "H26")

            let again = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            #expect(again.attempted == 0)
        }
    }

    /// 新しい有報で新しい年度だけを足す取り込みでも、格納行の上期は消えない。
    /// latest_h1 の年度が通期になったら、その年度の上期へ移り、書類は読み直さない。
    @Test func newYearOnlyAppendKeepsFirstHalf() async throws {
        try await withMigratedApp { app in
            try await seedNissanLikeDocuments(db: app.db)
            try await seedFinancialsRow(db: app.db)
            let reader = FakeFirstHalfReader(nissanValues)
            _ = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            try await seedDocument(
                "A26", docTypeCode: "120", periodStart: "2025-04-01", periodEnd: "2026-03-31",
                submit: "2026-06-23 15:00", db: app.db)

            let calls = FirstHalfIngestCallCounter()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 6, limit: nil,
                appendNewYears: { code, stored, _ in
                    calls.addAppend()
                    // 差分組立は格納行を土台に新しい年度を前へ足す（上期も latest_h1 も持ったまま）。
                    var response = stored
                    guard let newYear = try? makeResponse(code: code, years: [("2026-03-31", 12_000)]).years.first
                    else { return .needsFullRebuild(reason: "test") }
                    response.years.insert(newYear, at: 0)
                    return .appended(response)
                }
            ) { _ in
                calls.addFull()
                return .failed
            }

            #expect(calls.append == 1)
            #expect(calls.full == 0)
            #expect(summary.appendedNewYears == 1)
            let row = try #require(try await CompanyFinancials.find("7201", on: app.db))
            #expect(row.highWater == "2026-06-23 15:00")
            #expect(row.response.years.map(\.h1DocId) == ["H26", "H25", "Q24"])
            #expect(row.response.years[0].h1Sales == 5_578)
            #expect(row.response.years[0].h1NetProfit == -2_219)
            #expect(row.response.years[1].h1Sales == 5_982)
            #expect(row.response.years[2].h1NetProfit == 286)
            #expect(row.response.latestFirstHalf == nil)

            let again = try await runFirstHalfIngest(db: app.db, limit: nil) { reader.read($0) }
            #expect(again.attempted == 0)
        }
    }

    @Test func sqlProjectionPartsRoundTrip() {
        #expect(
            parseStoredFirstHalfYears("2025-03-31|H25,2024-03-31|")
                == [.init(fyEnd: "2025-03-31", h1DocID: "H25"), .init(fyEnd: "2024-03-31", h1DocID: nil)])
        #expect(parseStoredFirstHalfYears(nil).isEmpty)
        #expect(parseStoredFirstHalfYears("").isEmpty)
    }
}
