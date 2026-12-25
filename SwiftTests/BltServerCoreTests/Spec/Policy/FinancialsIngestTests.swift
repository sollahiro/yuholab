// 財務取り込みの DB ロジック（企業選定・重複排除・staleness 判定・upsert・limit）と
// read 経路（loadStoredFinancials のバージョン・年数ゲートと trim）を検証する。
// 計算（computeFinancials）は EDINET 依存のため、フェイク計算器を注入してネットワーク非依存で見る。

import BlueTickerCore
import Fluent
import FluentSQLiteDriver
import Foundation
import Logging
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
        // AddHighWaterToCompanyFinancials は両テーブルを触るため、half 側も作っておく。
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

/// secCode 付きの書類を 1 件投入する（財務取り込み は secCode から企業を導出する）。
/// docTypeCode / submitDateTime は high-water 判定のテストで可変にできるよう引数化する。
private func seedDocument(
    _ docID: String, secCode: String?, docTypeCode: String = "120",
    submitDateTime: String = "2025-06-20 09:00",
    ordinanceCode: String? = Api.ordinanceCompanyDisclosure,
    formCode: String? = "030000",
    edinetCode: String = "E00001",
    periodEnd: String? = nil,
    db: Database
) async throws {
    let model = EdinetDocument()
    model.periodEnd = periodEnd
    model.id = docID
    model.edinetCode = edinetCode
    model.secCode = secCode
    model.filerName = "テスト株式会社"
    model.docTypeCode = docTypeCode
    model.ordinanceCode = ordinanceCode
    model.formCode = formCode
    model.submitDateTime = submitDateTime
    try await model.create(on: db)
}

/// 公開契約 FinancialsResponse を JSON 経由で構築する（内部 MetricsResult を介さない）。
/// years 件の年度エントリ（fy_end のみ）を新しい順（契約どおり）に持たせる。最新は `newestYear`。
/// 年数だけ違う応答は最新 FY が同じ（年数減は縮小ガードの対象外）。
private func makeResponse(code: String, years: Int, newestYear: Int = 2025) throws -> FinancialsResponse {
    let yrs = (0..<years).map { ["fy_end": "\(newestYear - $0)-03-31"] }
    let dict: [String: Any] = [
        "schema_version": 2, "code": code, "name": "テスト",
        "sector": "", "market": "", "currency": "JPY", "unit": "百万円",
        "years": yrs,
    ]
    let data = try JSONSerialization.data(withJSONObject: dict)
    return try JSONDecoder().decode(FinancialsResponse.self, from: data)
}

/// 前年依存フィールド（事業利益の増減）を全年に入れた応答を新しい順で構築する。
/// trim 後の最古年でこれらが null 化されることを検証するために使う。
private let priorDependentKeys = [
    "business_profit_change", "sales_change_impact", "gross_margin_change_impact",
    "sga_change_impact",
]
/// フェイク計算器のヘルパー: makeResponse の結果を FinancialsComputeResult でラップする。
private func fakeSuccess(code: String, years: Int, newestYear: Int = 2025) -> FinancialsComputeResult {
    guard let response = try? makeResponse(code: code, years: years, newestYear: newestYear) else { return .failed }
    return .success(response)
}

private func makeResponseWithChanges(code: String, years: Int) throws -> FinancialsResponse {
    let yrs = (0..<years).map { i -> [String: Any] in
        var y: [String: Any] = ["fy_end": "20\(25 - i)-03-31", "sales": 1000.0 + Double(i)]
        for key in priorDependentKeys { y[key] = 1.0 }
        return y
    }
    let dict: [String: Any] = [
        "schema_version": 2, "code": code, "name": "テスト",
        "sector": "", "market": "", "currency": "JPY", "unit": "百万円", "years": yrs,
    ]
    let data = try JSONSerialization.data(withJSONObject: dict)
    return try JSONDecoder().decode(FinancialsResponse.self, from: data)
}

/// 公開契約 JSON から最新年の sales を読む（FinancialsResponse のメンバーはモジュール内部）。
private func newestYearSales(_ response: FinancialsResponse) throws -> Double? {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any]
    let years = object?["years"] as? [[String: Any]]
    return years?.first?["sales"] as? Double
}

/// 構造化ログ（level / message / metadata）を捕まえる。
private final class LogCapture: LogHandler, @unchecked Sendable {
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace
    var events: [(level: Logger.Level, message: String, metadata: Logger.Metadata)] = []

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        events.append((event.level, event.message.description, event.metadata ?? [:]))
    }
}

@Suite struct FinancialsIngestTests {
    // MARK: - 縮小ガード（ローカル EDINET インデックスが最新有報を欠くとき書かない）

    @Test func ingestRefusesRowThatLosesStoredNewestFiscalYear() async throws {
        // 回帰: ローカル年次インデックスが 2026-09-18 提出の有報を欠いたまま --codes ingest が走り、
        // 最新 FY の無い短い行で全体上書き＋high_water 更新され、FY2026 が skip され続けた。
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "21540", submitDateTime: "2025-06-20 09:00", db: app.db)
            let first = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)  // fy_end 2025..2021
            }
            #expect(first.stored == 1)

            // 新しい提出で high_water が動くが、計算結果は最新 FY（2024）を欠く
            try await seedDocument("S2", secCode: "21540", submitDateTime: "2026-09-18 15:00", db: app.db)
            let second = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5, newestYear: 2024)  // FY2025 を欠く
            }

            #expect(second.attempted == 1)
            #expect(second.stored == 0)
            #expect(second.refused == 1)
            #expect(second.failed == 0)
            let row = try #require(try await CompanyFinancials.find("2154", on: app.db))
            #expect(row.response.yearCount == 5)
            #expect(row.response.newestFiscalYearEnd?.fyEnd == "2025-03-31")
            // high_water を据え置くので次回も stale として再試行される
            #expect(row.highWater == "2025-06-20 09:00")

            let third = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }
            #expect(third.attempted == 1)
            #expect(third.stored == 1)
            #expect(try await CompanyFinancials.find("2154", on: app.db)?.highWater == "2026-09-18 15:00")
        }
    }

    @Test func ingestRefusesWhenDatabaseHasNewerAnnualReport() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "21540", periodEnd: "2025-03-31", db: app.db)
            try await seedDocument(
                "S2", secCode: "21540", submitDateTime: "2026-09-18 15:00", periodEnd: "2026-06-30",
                db: app.db)

            let capture = LogCapture()
            let logger = Logger(label: "test") { _ in capture }

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil, logger: logger) { code in
                fakeSuccess(code: code, years: 5)  // 最新 2025-03-31 < DB の最新有報 2026-06-30
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 0)
            #expect(summary.refused == 1)
            #expect(summary.failed == 0)
            #expect(try await CompanyFinancials.find("2154", on: app.db) == nil)
            // 恒久的な保留も追えるよう、code / doc_id を構造化して出す
            let refusal = try #require(
                capture.events.first { $0.metadata["event"] == .string("financials_store_refused") })
            #expect(refusal.level == .warning)
            #expect(refusal.message.contains("local EDINET index lacks S2"))
            #expect(refusal.metadata["code"] == .string("2154"))
            #expect(refusal.metadata["doc_id"] == .string("S2"))
            #expect(refusal.metadata["reason"] == .string("older_than_db_annual"))
            #expect(refusal.metadata["computed_newest_fy_end"] == .string("2025-03-31"))
            #expect(refusal.metadata["db_newest_period_end"] == .string("2026-06-30"))
        }
    }

    @Test func ingestRefusesNotApplicablePlaceholderOverStoredYears() async throws {
        // 603A 型: 遅れたローカルインデックスで notApplicable になり、years のある行が空
        // プレースホルダで置き換わって REST 404 になった。格納行に years があり、DB に格納最新 FY
        // 以上の会社開示 120 があるなら保留する（行と high_water 据え置き・refused）。
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "603A0", submitDateTime: "2025-09-20 15:00", periodEnd: "2025-06-30",
                db: app.db)
            try await seedDocument(
                "S2", secCode: "603A0", submitDateTime: "2026-09-18 15:00", periodEnd: "2026-06-30",
                db: app.db)
            let pre = CompanyFinancials()
            pre.id = "603A"
            pre.response = try makeResponse(code: "603A", years: 1, newestYear: 2025)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-09-20 15:00"
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }

            #expect(summary.refused == 1)
            #expect(summary.notApplicable == 0)
            #expect(summary.failed == 0)
            let row = try #require(try await CompanyFinancials.find("603A", on: app.db))
            #expect(row.response.yearCount == 1)
            #expect(row.highWater == "2025-09-20 15:00")
        }
    }

    @Test func ingestStoresNotApplicablePlaceholderWhenStoredYearsAreNewerThanDatabaseAnnual() async throws {
        // 格納行に years があっても、DB に格納最新 FY 以上の会社開示 120 が無ければ（インデックス遅れの
        // 根拠が無い）従来どおりプレースホルダを書く。
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2026-09-18 15:00", periodEnd: "2024-03-31",
                db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 2)  // 最新 2025-03-31 > DB 2024-03-31
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-01 09:00"
            try await pre.create(on: app.db)

            // 縮小ガードの対象外でも、全年度が空白になる書き込みは `--allow-blank all` のときだけ通る。
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, blankGuard: BlankGuardPolicy(allowAll: true)
            ) { _ in .notApplicable }

            #expect(summary.notApplicable == 1)
            #expect(summary.refused == 0)
            #expect(try await CompanyFinancials.find("7203", on: app.db)?.response.yearCount == 0)
        }
    }

    @Test func ingestHoldsPlaceholderThatWouldBlankStoredYearsByDefault() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2026-09-18 15:00", periodEnd: "2024-03-31",
                db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 2)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-01 09:00"
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }

            #expect(summary.refused == 1)
            #expect(summary.notApplicable == 0)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.response.yearCount == 2)
            #expect(row.highWater == "2025-06-01 09:00")
        }
    }

    @Test func ingestStoresNotApplicablePlaceholderEvenWhenDatabaseHasAnnualReport() async throws {
        // 格納 years の無い正当な対象外社は、会社開示の 120 が DB にあっても従来どおり
        // プレースホルダを書いて high_water を進め、次回は skip（毎回保留して再計算し続ける
        // ループにしない）。
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2026-09-18 15:00", periodEnd: "2026-06-30",
                db: app.db)

            let first = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }
            #expect(first.notApplicable == 1)
            #expect(first.refused == 0)
            #expect(first.failed == 0)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.response.yearCount == 0)
            #expect(row.highWater == "2026-09-18 15:00")

            let second = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }
            #expect(second.attempted == 0)
            #expect(second.skipped == 1)
        }
    }

    @Test func ingestStoresFewerYearsWhenNewestFiscalYearIsKept() async throws {
        // 年数が減っても最新 FY が同じなら縮小ガードの対象外（従来どおり格納する）。
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", periodEnd: "2025-03-31", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 6)
            pre.cacheVersion = "0.0.0"
            pre.requestedYears = 6
            pre.highWater = "2025-06-20 09:00"
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 3)
            }

            #expect(summary.stored == 1)
            #expect(summary.failed == 0)
            #expect(try await CompanyFinancials.find("7203", on: app.db)?.response.yearCount == 3)
        }
    }

    @Test func ingestRefusesForcedCodeThatWouldShrinkExistingRow() async throws {
        // force 指定（--codes 等）は行があっても missing 扱いになるが、ガードは既存行と比較する。
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 5)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-01 09:00"
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, forceCodes: ["7203"]
            ) { code in
                fakeSuccess(code: code, years: 5, newestYear: 2024)
            }

            #expect(summary.refused == 1)
            #expect(summary.failed == 0)
            #expect(summary.stored == 0)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.response.newestFiscalYearEnd?.fyEnd == "2025-03-31")
            #expect(row.highWater == "2025-06-01 09:00")
        }
    }

    /// 現行行（cache_version・high_water・assembly_fingerprint・年数すべて一致）を持つ企業を投入する。
    private func seedCurrentRow(
        code: String, response: FinancialsResponse, highWater: String = "2025-06-20 09:00", db: Database
    ) async throws {
        let pre = CompanyFinancials()
        pre.id = code
        pre.response = response
        pre.cacheVersion = companyFinancialsCacheVersion
        pre.requestedYears = 5
        pre.highWater = highWater
        pre.assemblyFingerprint = financialsAssemblyFingerprint()
        try await pre.create(on: db)
    }

    @Test func ingestRecomputesForcedCodeEvenWhenStoredRowIsCurrent() async throws {
        // 回帰: --doc-ids で force された企業が、格納行の cache_version・high_water・assembly_fingerprint が
        // 現行と一致するだけで skip され、再計算されなかった。force は常に再計算・格納する。
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", edinetCode: "E00001", db: app.db)
            try await seedDocument("S2", secCode: "67580", edinetCode: "E00002", db: app.db)
            try await seedCurrentRow(code: "7203", response: try makeResponse(code: "7203", years: 5), db: app.db)
            try await seedCurrentRow(code: "6758", response: try makeResponse(code: "6758", years: 5), db: app.db)

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, forceCodes: ["7203"]
            ) { code in
                if code != "7203" { Issue.record("non-forced current row must stay skipped: \(code)") }
                guard let response = try? makeResponseWithChanges(code: code, years: 5) else { return .failed }
                return .success(response)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(summary.skipped == 1)  // 6758（force なし）は従来どおり skip
            #expect(summary.refused == 0)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(try newestYearSales(row.response) == 1000.0)
            #expect(row.highWater == "2025-06-20 09:00")
            #expect(row.assemblyFingerprint == financialsAssemblyFingerprint())
            let untouched = try #require(try await CompanyFinancials.find("6758", on: app.db))
            #expect(try newestYearSales(untouched.response) == nil)
        }
    }

    @Test func ingestRefusalGuardStillAppliesToForcedCodeWithCurrentRow() async throws {
        // force で skip しなくなっても、縮小ガード（最新 FY 喪失・years 行へのプレースホルダ上書き）は効く。
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", edinetCode: "E00001", periodEnd: "2025-03-31", db: app.db)
            try await seedDocument("S2", secCode: "67580", edinetCode: "E00002", periodEnd: "2025-03-31", db: app.db)
            try await seedCurrentRow(code: "7203", response: try makeResponse(code: "7203", years: 5), db: app.db)
            try await seedCurrentRow(code: "6758", response: try makeResponse(code: "6758", years: 5), db: app.db)

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, forceCodes: ["7203", "6758"]
            ) { code in
                code == "7203"
                    ? fakeSuccess(code: code, years: 5, newestYear: 2024)  // FY2025 を欠く（shrink）
                    : .notApplicable  // years のある行を空プレースホルダで置き換えようとする
            }

            #expect(summary.attempted == 2)
            #expect(summary.refused == 2)
            #expect(summary.stored == 0)
            #expect(summary.notApplicable == 0)
            #expect(summary.skipped == 0)
            for code in ["7203", "6758"] {
                let row = try #require(try await CompanyFinancials.find(code, on: app.db))
                #expect(row.response.yearCount == 5)
                #expect(row.response.newestFiscalYearEnd?.fyEnd == "2025-03-31")
            }
        }
    }

    @Test func ingestIgnoresNonCompanyAnnualReportsForShrinkGuard() async throws {
        // 府令 030（信託受益証券等）の 120 や period_end 無しの書類はガードの比較対象にしない。
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", periodEnd: "2025-03-31", db: app.db)
            try await seedDocument(
                "S2", secCode: "72030", ordinanceCode: "030", periodEnd: "2026-06-30", db: app.db)
            try await seedDocument(
                "S3", secCode: "72030", docTypeCode: "160", periodEnd: "2026-09-30", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)  // 最新 2025-03-31 = 会社開示の最新有報
            }

            #expect(summary.stored == 1)
            #expect(summary.failed == 0)
        }
    }

    @Test func storeRefusalNamesMissingDocument() throws {
        let computed = try makeResponse(code: "2154", years: 5, newestYear: 2024)
        let stored = try makeResponse(code: "2154", years: 5)  // 最新 2025-03-31
        let newerAnnual = NewestAnnualFiling(periodEnd: "2026-06-30", docID: "S100WXYZ")
        let sameAnnual = NewestAnnualFiling(periodEnd: "2025-03-31", docID: "S100SAME")

        let db = try #require(financialsStoreRefusal(computedYears: computed, stored: nil, newestAnnual: newerAnnual))
        #expect(db.reason == .olderThanDatabaseAnnual)
        #expect(db.lacking == "S100WXYZ")
        let row = try #require(financialsStoreRefusal(computedYears: computed, stored: stored, newestAnnual: nil))
        #expect(row.reason == .olderThanStoredRow)
        #expect(row.lacking == "fy_end=2025-03-31")  // makeResponse の年に doc_id は無い
        #expect(financialsStoreRefusal(computedYears: stored, stored: computed, newestAnnual: nil) == nil)
        #expect(financialsStoreRefusal(computedYears: stored, stored: stored, newestAnnual: sameAnnual) == nil)

        // notApplicable（computedYears == nil）
        let placeholder = try #require(
            financialsStoreRefusal(computedYears: nil, stored: stored, newestAnnual: sameAnnual))
        #expect(placeholder.reason == .placeholderOverStoredYears)
        #expect(placeholder.lacking == "S100SAME")
        #expect(financialsStoreRefusal(computedYears: nil, stored: nil, newestAnnual: newerAnnual) == nil)
        #expect(
            financialsStoreRefusal(
                computedYears: nil, stored: .notApplicablePlaceholder(code: "2154"), newestAnnual: newerAnnual)
                == nil)
        #expect(financialsStoreRefusal(computedYears: nil, stored: stored, newestAnnual: nil) == nil)
        #expect(
            financialsStoreRefusal(
                computedYears: nil, stored: stored,
                newestAnnual: NewestAnnualFiling(periodEnd: "2024-03-31", docID: "S100OLD"))
                == nil)
    }

    @Test func ingestStoresFinancialsForEachDistinctCompany() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            try await seedDocument("S2", secCode: "67580", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 2)
            #expect(summary.stored == 2)
            #expect(summary.skipped == 0)
            #expect(summary.failed == 0)
            #expect(try await CompanyFinancials.query(on: app.db).count() == 2)
            let toyota = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(toyota.assemblyFingerprint == financialsAssemblyFingerprint())
            #expect(try await CompanyFinancials.find("6758", on: app.db) != nil)
        }
    }

    @Test func ingestIncludesNilSecCodeWhenEdinetMapsToListed() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S100Y5S8", secCode: nil, edinetCode: "E41361", db: app.db)

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, listedCodes: ["542A"]
            ) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let row = try #require(try await CompanyFinancials.find("542A", on: app.db))
            #expect(row.highWater == "2025-06-20 09:00")
        }
    }

    // MARK: - listedCodes 絞り込み（上場廃止・外国法人の除外）

    @Test func ingestSkipsCompaniesNotInListedCodes() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)  // listedCodes に含む
            try await seedDocument("S2", secCode: "67580", db: app.db)  // 上場廃止想定・含まない

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, listedCodes: ["7203"]
            ) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(try await CompanyFinancials.find("7203", on: app.db) != nil)
            #expect(try await CompanyFinancials.find("6758", on: app.db) == nil)
        }
    }

    @Test func ingestProcessesAllCompaniesWhenListedCodesIsNil() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            try await seedDocument("S2", secCode: "67580", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 2)
            #expect(try await CompanyFinancials.query(on: app.db).count() == 2)
        }
    }

    // MARK: - explicitCodes 絞り込み（--codes 手動指定）

    @Test func ingestSkipsCompaniesNotInExplicitCodes() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)  // explicitCodes に含む
            try await seedDocument("S2", secCode: "67580", db: app.db)  // 含まない

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, explicitCodes: ["7203"]
            ) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(try await CompanyFinancials.find("7203", on: app.db) != nil)
            #expect(try await CompanyFinancials.find("6758", on: app.db) == nil)
        }
    }

    @Test func ingestCombinesListedAndExplicitCodesFilters() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)  // 両方に含む
            try await seedDocument("S2", secCode: "67580", db: app.db)  // listedCodes に含まない
            try await seedDocument("S3", secCode: "99840", db: app.db)  // explicitCodes に含まない

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, listedCodes: ["7203", "9984"],
                explicitCodes: ["7203"]
            ) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(try await CompanyFinancials.find("7203", on: app.db) != nil)
            #expect(try await CompanyFinancials.find("6758", on: app.db) == nil)
            #expect(try await CompanyFinancials.find("9984", on: app.db) == nil)
        }
    }

    @Test func ingestDedupesMultipleDocumentsOfSameCompany() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            try await seedDocument("S2", secCode: "72030", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(try await CompanyFinancials.query(on: app.db).count() == 1)
        }
    }

    @Test func ingestSkipsDocumentsWithoutValidSecCode() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: nil, db: app.db)
            try await seedDocument("S2", secCode: "1234", db: app.db)  // 5 桁でない
            try await seedDocument("S3", secCode: "12345", db: app.db)  // 末尾 0 でない

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 0)
            #expect(try await CompanyFinancials.query(on: app.db).count() == 0)
        }
    }

    @Test func ingestSkipsCompanyAlreadyComputedAtCurrentVersionAndYears() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 6)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 6
            pre.highWater = "2025-06-20 09:00"  // seedDocument のデフォルト submitDateTime と一致
            pre.assemblyFingerprint = financialsAssemblyFingerprint()
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in
                Issue.record("computer must not run for a fresh company")
                return fakeSuccess(code: "x", years: 5)
            }

            #expect(summary.skipped == 1)
            #expect(summary.attempted == 0)
            #expect(summary.stored == 0)
        }
    }

    // MARK: - high-water 鮮度トリガー（issue #26）

    @Test func skipsWhenHighWaterMatches() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", docTypeCode: "120",
                submitDateTime: "2025-06-20 09:00", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 5)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-20 09:00"
            pre.assemblyFingerprint = financialsAssemblyFingerprint()
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in
                Issue.record("computer must not run when high-water matches")
                return fakeSuccess(code: "x", years: 5)
            }

            #expect(summary.skipped == 1)
            #expect(summary.attempted == 0)
        }
    }

    @Test func recomputesWhenNewerAnnualFilingArrives() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", docTypeCode: "120",
                submitDateTime: "2025-06-20 09:00", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 5)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-20 09:00"  // 旧提出時点の high-water
            try await pre.create(on: app.db)

            // 同一企業に、より新しい有報（訂正含む消費種別）が追加提出された。
            try await seedDocument(
                "S2", secCode: "72030", docTypeCode: "130",
                submitDateTime: "2026-01-15 09:00", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.highWater == "2026-01-15 09:00")
        }
    }

    @Test func doesNotRecomputeWhenOnlyNonConsumedDocTypeArrives() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", docTypeCode: "120",
                submitDateTime: "2025-06-01 09:00", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 5)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-01 09:00"
            pre.assemblyFingerprint = financialsAssemblyFingerprint()
            try await pre.create(on: app.db)

            // 四半期報告書(140)は 財務取り込み の消費種別（120/130）に含まれないため、
            // より新しい提出があっても通期の high-water は前進しない。
            try await seedDocument(
                "S2", secCode: "72030", docTypeCode: "140",
                submitDateTime: "2025-08-01 09:00", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in
                Issue.record("computer must not run when only a non-consumed doc type arrives")
                return fakeSuccess(code: "x", years: 5)
            }

            #expect(summary.skipped == 1)
            #expect(summary.attempted == 0)
        }
    }

    @Test func doesNotRecomputeWhenOnlyTrustBeneficiaryOrdinance030Arrives() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "82530", docTypeCode: "120",
                submitDateTime: "2026-06-16 11:38", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "8253"
            pre.response = try makeResponse(code: "8253", years: 5)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2026-06-16 11:38"
            pre.assemblyFingerprint = financialsAssemblyFingerprint()
            try await pre.create(on: app.db)

            // docType 120 でも特定有価証券府令(030)は会社有報の high-water に入れない
            try await seedDocument(
                "S-trust", secCode: "82530", docTypeCode: "120",
                submitDateTime: "2026-08-28 16:00",
                ordinanceCode: "030", formCode: "09A000", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in
                Issue.record("computer must not run for trust beneficiary 120")
                return fakeSuccess(code: "x", years: 5)
            }

            #expect(summary.skipped == 1)
            #expect(summary.attempted == 0)
            let row = try #require(try await CompanyFinancials.find("8253", on: app.db))
            #expect(row.highWater == "2026-06-16 11:38")
        }
    }

    @Test func keepsHighWaterOnComputeFailure() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", docTypeCode: "120",
                submitDateTime: "2025-06-20 09:00", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 5)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-01-01 09:00"  // 現在の max より古い → 再計算対象
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .failed }

            #expect(summary.attempted == 1)
            #expect(summary.failed == 1)
            #expect(summary.stored == 0)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.highWater == "2025-01-01 09:00")  // 失敗時は更新されず据え置き
        }
    }

    @Test func ingestRecomputesWhenStoredYearsInsufficient() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 3)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 3
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.requestedYears == 5)
        }
    }

    @Test func ingestRecomputesWhenVersionMismatches() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            let stale = CompanyFinancials()
            stale.id = "7203"
            stale.response = try makeResponse(code: "7203", years: 6)
            stale.cacheVersion = "0.0.0"
            stale.requestedYears = 6
            try await stale.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.cacheVersion == companyFinancialsCacheVersion)
            #expect(row.assemblyFingerprint == financialsAssemblyFingerprint())
            #expect(try await CompanyFinancials.query(on: app.db).count() == 1)
        }
    }

    // MARK: - 正本組立指紋（タスク #11）

    @Test func ingestRecomputesWhenAssemblyFingerprintMismatches() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            let stale = CompanyFinancials()
            stale.id = "7203"
            stale.response = try makeResponse(code: "7203", years: 6)
            stale.cacheVersion = companyFinancialsCacheVersion
            stale.requestedYears = 6
            stale.highWater = "2025-06-20 09:00"
            stale.assemblyFingerprint = "statement-v0|stale-canonical"
            try await stale.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.assemblyFingerprint == financialsAssemblyFingerprint())
        }
    }

    @Test func ingestRecomputesWhenAssemblyFingerprintIsMissing() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            let stale = CompanyFinancials()
            stale.id = "7203"
            stale.response = try makeResponse(code: "7203", years: 6)
            stale.cacheVersion = companyFinancialsCacheVersion
            stale.requestedYears = 6
            stale.highWater = "2025-06-20 09:00"
            try await stale.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.assemblyFingerprint == financialsAssemblyFingerprint())
        }
    }

    @Test func ingestSkipsWhenAssemblyFingerprintMatches() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 5)
            pre.cacheVersion = companyFinancialsCacheVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-20 09:00"
            pre.assemblyFingerprint = financialsAssemblyFingerprint()
            try await pre.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in
                Issue.record("computer must not run when assembly fingerprint matches")
                return fakeSuccess(code: "x", years: 5)
            }

            #expect(summary.skipped == 1)
            #expect(summary.attempted == 0)
        }
    }

    /// 正本指紋のずれは ingest 再組立対象だが、read 床は fin-vN のまま（再計算待ちでも 200）。
    @Test func loadStoredFinancialsAcceptsStaleAssemblyFingerprint() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 6)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 6
            row.assemblyFingerprint = "statement-v0|stale-canonical"
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredFinancials(code: "7203", years: 3, db: app.db))
            #expect(json["code"] as? String == "7203")
        }
    }

    @Test func ingestCountsComputeFailuresWithoutStoring() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .failed }

            #expect(summary.attempted == 1)
            #expect(summary.failed == 1)
            #expect(summary.stored == 0)
            #expect(try await CompanyFinancials.query(on: app.db).count() == 0)
        }
    }

    // MARK: - notApplicable（有価証券報告書未提出、issue #86）

    /// notApplicable（新規上場等で初回本決算前）は failed に混入せず、専用カウンタに計上される。
    @Test func ingestCountsNotApplicableSeparatelyFromFailed() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }

            #expect(summary.attempted == 1)
            #expect(summary.notApplicable == 1)
            #expect(summary.failed == 0)
            #expect(summary.stored == 0)
        }
    }

    /// notApplicable はプレースホルダ行（years 空）を保存する。次回 ingest で highWater が
    /// 変わらない限り、無駄な再計算（missing 扱いでの再試行）を防ぐのが目的。
    @Test func ingestStoresPlaceholderRowOnNotApplicable() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", docTypeCode: "120",
                submitDateTime: "2025-06-20 09:00", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }

            #expect(summary.notApplicable == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.cacheVersion == companyFinancialsCacheVersion)
            #expect(row.requestedYears == 5)
            #expect(row.highWater == "2025-06-20 09:00")
            #expect(row.assemblyFingerprint == financialsAssemblyFingerprint())
            #expect(row.response.yearCount == 0)
        }
    }

    /// プレースホルダ行が既にあり highWater が一致するなら、次回 ingest は missing として
    /// 再試行しない（skip される）。issue #86 の症状（毎回無条件リトライ）の再発防止。
    @Test func ingestSkipsNotApplicablePlaceholderWhenHighWaterMatches() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", docTypeCode: "120",
                submitDateTime: "2025-06-20 09:00", db: app.db)

            let first = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }
            #expect(first.notApplicable == 1)

            let second = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in
                Issue.record("computer must not run again when high-water is unchanged")
                return .notApplicable
            }

            #expect(second.skipped == 1)
            #expect(second.attempted == 0)
            #expect(second.notApplicable == 0)
        }
    }

    /// notApplicable プレースホルダ行は REST read で 200（空 years）を返さず 404 のまま
    /// （公開インターフェースの挙動は変えない。issue #86）。
    @Test func loadStoredFinancialsReturnsNilForNotApplicablePlaceholder() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", docTypeCode: "120",
                submitDateTime: "2025-06-20 09:00", db: app.db)
            _ = try await runFinancialsIngest(db: app.db, years: 5, limit: nil) { _ in .notApplicable }

            #expect(try await loadStoredFinancials(code: "7203", years: 5, db: app.db) == nil)
            #expect(try await loadStoredAnalysis(code: "7203", years: 5, db: app.db) == nil)
        }
    }

    @Test func ingestLimitsNewlyAttemptedCompanies() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            try await seedDocument("S2", secCode: "67580", db: app.db)
            try await seedDocument("S3", secCode: "99840", db: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: 2) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 2)
            #expect(summary.stored == 2)
            #expect(try await CompanyFinancials.query(on: app.db).count() == 2)
        }
    }

    @Test func ingestPrioritizesMissingBeforeStaleWhenLimited() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)  // stale existing
            try await seedDocument("S2", secCode: "67580", db: app.db)  // missing

            let stale = CompanyFinancials()
            stale.id = "7203"
            stale.response = try makeResponse(code: "7203", years: 6)
            stale.cacheVersion = "0.0.0"
            stale.requestedYears = 6
            try await stale.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: 1) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(try await CompanyFinancials.find("6758", on: app.db) != nil)
            let staleAfter = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(staleAfter.cacheVersion == "0.0.0")  // stale より先に空白を埋める
        }
    }

    /// 新規有報(high-water 不一致)は cache_version 不一致より優先して処理される
    /// （225 等の priorityCodes 以外の一般企業の優先順位: missing > high-water > years > version）。
    @Test func ingestPrioritizesNewFilingOverStaleVersionWhenLimited() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)  // high-water 変化なし
            try await seedDocument("S2", secCode: "67580", submitDateTime: "2026-01-15 09:00", db: app.db)  // 新規有報

            let staleVersion = CompanyFinancials()
            staleVersion.id = "7203"
            staleVersion.response = try makeResponse(code: "7203", years: 6)
            staleVersion.cacheVersion = "0.0.0"
            staleVersion.requestedYears = 6
            staleVersion.highWater = "2025-06-20 09:00"  // seedDocument のデフォルトと一致 → high-water は非stale
            try await staleVersion.create(on: app.db)

            let staleHighWater = CompanyFinancials()
            staleHighWater.id = "6758"
            staleHighWater.response = try makeResponse(code: "6758", years: 6)
            staleHighWater.cacheVersion = companyFinancialsCacheVersion
            staleHighWater.requestedYears = 6
            staleHighWater.highWater = "2025-06-01 09:00"  // 現在の提出日時より古い → 新規有報あり
            try await staleHighWater.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: 1) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let processed = try #require(try await CompanyFinancials.find("6758", on: app.db))
            #expect(processed.cacheVersion == companyFinancialsCacheVersion)
            let untouched = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(untouched.cacheVersion == "0.0.0")  // version stale は後回しのまま未処理
        }
    }

    /// staleHighWater が limit を超える件数存在しても、単純連結
    /// (`missing + staleHighWater + staleYears + staleVersion`) だと staleVersion は理論上
    /// 永久に処理されない（starvation）。ラウンドロビン（`interleaved`）で全バケツに毎サイクル
    /// 一定の進捗を保証していることを確認する（issue 由来: 20日間・6,400枠処理されても
    /// staleVersion 47社が一切収束しなかった実データ観測から追加）。
    @Test func ingestDoesNotStarveStaleVersionWhenManyHighWaterCandidatesExist() async throws {
        try await withMigratedApp { app in
            let highWaterCodes = ["1000", "2000", "3000", "4000", "5000"]
            for (i, code) in highWaterCodes.enumerated() {
                try await seedDocument(
                    "H\(i)", secCode: "\(code)0", submitDateTime: "2026-01-15 09:00", db: app.db)
                let pre = CompanyFinancials()
                pre.id = code
                pre.response = try makeResponse(code: code, years: 6)
                pre.cacheVersion = companyFinancialsCacheVersion
                pre.requestedYears = 6
                pre.highWater = "2025-06-01 09:00"  // 新規有報あり
                try await pre.create(on: app.db)
            }

            try await seedDocument("V0", secCode: "60000", db: app.db)  // high-water 変化なし
            let staleVersion = CompanyFinancials()
            staleVersion.id = "6000"
            staleVersion.response = try makeResponse(code: "6000", years: 6)
            staleVersion.cacheVersion = "0.0.0"
            staleVersion.requestedYears = 6
            staleVersion.highWater = "2025-06-20 09:00"  // seedDocument のデフォルトと一致
            try await staleVersion.create(on: app.db)

            let summary = try await runFinancialsIngest(db: app.db, years: 5, limit: 2) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 2)
            let processedVersion = try #require(try await CompanyFinancials.find("6000", on: app.db))
            #expect(processedVersion.cacheVersion == companyFinancialsCacheVersion)  // 飢餓状態にならず処理される
        }
    }

    @Test func ingestProcessesPriorityCodesFirstWhenLimited() async throws {
        try await withMigratedApp { app in
            try await seedDocument("S1", secCode: "72030", db: app.db)
            try await seedDocument("S2", secCode: "67580", db: app.db)
            try await seedDocument("S3", secCode: "99840", db: app.db)  // 優先指定・投入順は最後

            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: 1, priorityCodes: ["9984"]
            ) { code in
                fakeSuccess(code: code, years: 5)
            }

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(try await CompanyFinancials.find("9984", on: app.db) != nil)
            #expect(try await CompanyFinancials.find("7203", on: app.db) == nil)
            #expect(try await CompanyFinancials.find("6758", on: app.db) == nil)
        }
    }

    // MARK: - servable/unservable 集計

    @Test func countServableCompanyFinancialsSplitsByReadFloor() async throws {
        try await withMigratedApp { app in
            // fin-v3: 床(4)未満 → unservable。fin-v4/fin-v6: 床以上 → servable。
            for (code, version) in [("7203", "fin-v3"), ("6758", "fin-v4"), ("9984", "fin-v5")] {
                let row = CompanyFinancials()
                row.id = code
                row.response = try makeResponse(code: code, years: 1)
                row.cacheVersion = version
                row.requestedYears = 1
                try await row.create(on: app.db)
            }

            let coverage = try await countServableCompanyFinancials(db: app.db)
            #expect(coverage.servable == 2)
            #expect(coverage.unservable == 1)
        }
    }

    // MARK: - read 経路

    @Test func loadStoredFinancialsTrimsToRequestedYears() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 6)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 6
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredFinancials(code: "7203", years: 3, db: app.db))
            let years = try #require(json["years"] as? [[String: Any]])
            #expect(years.count == 3)
            #expect(json["code"] as? String == "7203")
        }
    }

    @Test func loadStoredFinancialsReturnsNilWhenVersionMismatch() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 6)
            row.cacheVersion = "0.0.0"
            row.requestedYears = 6
            try await row.create(on: app.db)

            let json = try await loadStoredFinancials(code: "7203", years: 3, db: app.db)
            #expect(json == nil)
        }
    }

    /// 床未満（fin-v1）は 404。床は明示定数で、現行版との完全一致ではない。
    @Test func loadStoredFinancialsReturnsNilWhenBelowMinServable() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 6)
            row.cacheVersion = "fin-v1"
            row.requestedYears = 6
            try await row.create(on: app.db)

            let json = try await loadStoredFinancials(code: "7203", years: 3, db: app.db)
            #expect(json == nil)
        }
    }

    /// 床ちょうど（fin-v4）は 200。
    @Test func loadStoredFinancialsAcceptsMinServableVersion() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 6)
            row.cacheVersion = "fin-v4"
            row.requestedYears = 6
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredFinancials(code: "7203", years: 3, db: app.db))
            #expect(json["code"] as? String == "7203")
        }
    }

    /// 床判定は現行版との完全一致ではなく数値比較（n >= 床）。将来のバージョン（fin-v10）も 200。
    @Test func loadStoredFinancialsAcceptsVersionAboveCurrent() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 6)
            row.cacheVersion = "fin-v10"
            row.requestedYears = 6
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredFinancials(code: "7203", years: 3, db: app.db))
            #expect(json["code"] as? String == "7203")
        }
    }

    @Test func loadStoredFinancialsReturnsNilWhenYearsInsufficient() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 3)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 3
            try await row.create(on: app.db)

            let json = try await loadStoredFinancials(code: "7203", years: 5, db: app.db)
            #expect(json == nil)
        }
    }

    @Test func loadStoredFinancialsReturnsNilForUnknownCompany() async throws {
        try await withMigratedApp { app in
            let json = try await loadStoredFinancials(code: "0000", years: 5, db: app.db)
            #expect(json == nil)
        }
    }

    /// years <= 0 は DB で空 200 を返さず nil（ライブ計算＝notFound へ委ねる）。
    @Test func loadStoredFinancialsReturnsNilForNonPositiveYears() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponse(code: "7203", years: 6)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 6
            try await row.create(on: app.db)

            #expect(try await loadStoredFinancials(code: "7203", years: 0, db: app.db) == nil)
        }
    }

    /// financials（Summary）は増減分解フィールド（Waterfall 専用、`docs/financials-summary-separation.md`）を
    /// trim の有無に関わらず一切含まない。
    @Test func loadStoredFinancialsExcludesAnalysisOnlyFields() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponseWithChanges(code: "7203", years: 6)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 6
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredFinancials(code: "7203", years: 3, db: app.db))
            let years = try #require(json["years"] as? [[String: Any]])
            #expect(years.count == 3)
            for year in years {
                for key in priorDependentKeys {
                    #expect(year.keys.contains(key) == false, "\(key) は Summary に含めない")
                }
            }
            // 前年非依存の項目は保持。
            #expect(years[2]["sales"] as? Double != nil)
        }
    }

    /// trim で最古になった年は前年依存フィールドが null 化され、ライブ経路（最古年は前年なし）と一致する。
    /// 前年非依存の項目（sales 等）と、最古でない年の前年依存値は保持される。Waterfall 専用フィールドは
    /// `loadStoredAnalysis` からのみ確認できる（`loadStoredFinancials` は含めない）。
    @Test func loadStoredAnalysisClearsPriorDependentMetricsOnTrimmedOldestYear() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponseWithChanges(code: "7203", years: 6)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 6
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredAnalysis(code: "7203", years: 3, db: app.db))
            let years = try #require(json["years"] as? [[String: Any]])
            #expect(years.count == 3)
            // 最新2年（前年あり）は前年依存値を保持。
            #expect(years[0]["business_profit_change"] as? Double != nil)
            #expect(years[1]["sales_change_impact"] as? Double != nil)
            // 縮めて最古になった年は前年依存値が全て null。
            for key in priorDependentKeys {
                #expect(years[2][key] is NSNull, "\(key) should be null on trimmed oldest year")
            }
            // 前年非依存の項目は最古年でも保持。
            #expect(years[2]["sales"] as? Double != nil)
        }
    }

    /// trim が起きない（要求年数 >= 格納年数）ときは最古年の前年依存値をそのまま返す。
    @Test func loadStoredAnalysisKeepsMetricsWhenNotTrimmed() async throws {
        try await withMigratedApp { app in
            let row = CompanyFinancials()
            row.id = "7203"
            row.response = try makeResponseWithChanges(code: "7203", years: 3)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 3
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredAnalysis(code: "7203", years: 3, db: app.db))
            let years = try #require(json["years"] as? [[String: Any]])
            #expect(years.count == 3)
            #expect(years[2]["business_profit_change"] as? Double != nil)
        }
    }

    @Test func loadStoredFinancialsDropsDuplicateFyEndYears() async throws {
        try await withMigratedApp { app in
            let dict: [String: Any] = [
                "schema_version": 2, "code": "4376", "name": "くふう",
                "sector": "", "market": "上場", "currency": "JPY", "unit": "百万円",
                "years": [
                    ["fy_end": "2025-09-30", "doc_id": "S100XC6R", "sales": 14110.0],
                    ["fy_end": "2022-09-30", "doc_id": "S100PUYZ", "sales": 18625.0],
                    ["fy_end": "2022-09-30", "doc_id": "S100PYLV", "sales": 18625.0],
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: dict)
            let row = CompanyFinancials()
            row.id = "4376"
            row.response = try JSONDecoder().decode(FinancialsResponse.self, from: data)
            row.cacheVersion = companyFinancialsCacheVersion
            row.requestedYears = 5
            try await row.create(on: app.db)

            let json = try #require(
                try await loadStoredFinancials(code: "4376", years: 5, db: app.db))
            let years = try #require(json["years"] as? [[String: Any]])
            #expect(years.count == 2)
            #expect(years.map { $0["doc_id"] as? String } == ["S100XC6R", "S100PUYZ"])
        }
    }
}

// MARK: - 新しい有報の年度だけを足す組立

/// フェイク計算器の呼び出し回数（@Sendable クロージャから数える）。
private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _full = 0
    private var _append = 0
    var full: Int { lock.withLock { _full } }
    var append: Int { lock.withLock { _append } }
    func addFull() { lock.withLock { _full += 1 } }
    func addAppend() { lock.withLock { _append += 1 } }
}

/// 5 年度（2025..2021）・現行版の格納行を作る。
private func seedCurrentRow(code: String, highWater: String, db: Database) async throws {
    let pre = CompanyFinancials()
    pre.id = code
    pre.response = try makeResponse(code: code, years: 5)
    pre.cacheVersion = companyFinancialsCacheVersion
    pre.requestedYears = 5
    pre.highWater = highWater
    pre.assemblyFingerprint = financialsAssemblyFingerprint()
    try await pre.create(on: db)
}

@Suite struct FinancialsIngestNewYearsTests {
    @Test func newAnnualReportAppendsOnlyTheNewYear() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedCurrentRow(code: "7203", highWater: "2025-06-20 09:00", db: app.db)
            try await seedDocument(
                "S2", secCode: "72030", submitDateTime: "2026-06-19 15:00", periodEnd: "2026-03-31",
                db: app.db)

            let calls = CallCounter()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                appendNewYears: { code, stored, _ in
                    calls.addAppend()
                    // 格納行が渡ること（最新は 2025）
                    #expect(stored.newestFiscalYearEnd?.fyEnd == "2025-03-31")
                    return (try? makeResponse(code: code, years: 5, newestYear: 2026))
                        .map(FinancialsNewYearsResult.appended)
                        ?? .needsFullRebuild(reason: "test")
                }
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5, newestYear: 2026)
            }

            #expect(calls.append == 1)
            #expect(calls.full == 0)
            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(summary.appendedNewYears == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.highWater == "2026-06-19 15:00")
            #expect(row.response.newestFiscalYearEnd?.fyEnd == "2026-03-31")
        }
    }

    @Test func correctionAfterStoredHighWaterRebuildsAllYears() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedCurrentRow(code: "7203", highWater: "2025-06-20 09:00", db: app.db)
            // 過去年度の訂正有報と、新しい有報の両方が出た
            try await seedDocument(
                "C1", secCode: "72030", docTypeCode: "130", submitDateTime: "2025-09-18 15:00",
                db: app.db)
            try await seedDocument(
                "S2", secCode: "72030", submitDateTime: "2026-06-19 15:00", periodEnd: "2026-03-31",
                db: app.db)

            let calls = CallCounter()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                appendNewYears: { _, _, _ in
                    calls.addAppend()
                    return .needsFullRebuild(reason: "test")
                }
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5, newestYear: 2026)
            }

            #expect(calls.append == 0)
            #expect(calls.full == 1)
            #expect(summary.appendedNewYears == 0)
            #expect(summary.stored == 1)
        }
    }

    @Test func correctionAlreadyCoveredByStoredHighWaterStillAppends() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedDocument(
                "C1", secCode: "72030", docTypeCode: "130", submitDateTime: "2025-09-18 15:00",
                db: app.db)
            // 訂正有報は前回の全組立で読み済み（high-water に入っている）
            try await seedCurrentRow(code: "7203", highWater: "2025-09-18 15:00", db: app.db)
            try await seedDocument(
                "S2", secCode: "72030", submitDateTime: "2026-06-19 15:00", periodEnd: "2026-03-31",
                db: app.db)

            let calls = CallCounter()
            _ = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                appendNewYears: { code, _, _ in
                    calls.addAppend()
                    return (try? makeResponse(code: code, years: 5, newestYear: 2026))
                        .map(FinancialsNewYearsResult.appended)
                        ?? .needsFullRebuild(reason: "test")
                }
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5, newestYear: 2026)
            }

            #expect(calls.append == 1)
            #expect(calls.full == 0)
        }
    }

    @Test func fallsBackToFullRebuildWhenAppendDeclines() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedCurrentRow(code: "7203", highWater: "2025-06-20 09:00", db: app.db)
            try await seedDocument(
                "S2", secCode: "72030", submitDateTime: "2026-06-19 15:00", periodEnd: "2026-03-31",
                db: app.db)

            let calls = CallCounter()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                appendNewYears: { _, _, _ in
                    calls.addAppend()
                    return .needsFullRebuild(reason: "unstored_document_not_newest")
                }
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5, newestYear: 2026)
            }

            #expect(calls.append == 1)
            #expect(calls.full == 1)
            #expect(summary.appendedNewYears == 0)
            #expect(summary.stored == 1)
        }
    }

    @Test func staleVersionRebuildsAllYearsEvenWithNewAnnualReport() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            pre.response = try makeResponse(code: "7203", years: 5)
            pre.cacheVersion = "fin-v1"
            pre.requestedYears = 5
            pre.highWater = "2025-06-20 09:00"
            pre.assemblyFingerprint = financialsAssemblyFingerprint()
            try await pre.create(on: app.db)
            try await seedDocument(
                "S2", secCode: "72030", submitDateTime: "2026-06-19 15:00", periodEnd: "2026-03-31",
                db: app.db)

            let calls = CallCounter()
            _ = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                appendNewYears: { _, _, _ in
                    calls.addAppend()
                    return .needsFullRebuild(reason: "test")
                }
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5, newestYear: 2026)
            }

            #expect(calls.append == 0)
            #expect(calls.full == 1)
        }
    }

    @Test func appendedResponseStillPassesShrinkGuard() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "S1", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedCurrentRow(code: "7203", highWater: "2025-06-20 09:00", db: app.db)
            try await seedDocument(
                "S2", secCode: "72030", submitDateTime: "2026-06-19 15:00", periodEnd: "2026-03-31",
                db: app.db)

            // 差分組立が DB の最新有報（2026）を欠いた応答を返したら書かない
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                appendNewYears: { code, _, _ in
                    (try? makeResponse(code: code, years: 5, newestYear: 2025))
                        .map(FinancialsNewYearsResult.appended)
                        ?? .needsFullRebuild(reason: "test")
                }
            ) { code in
                fakeSuccess(code: code, years: 5, newestYear: 2026)
            }

            #expect(summary.refused == 1)
            #expect(summary.stored == 0)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.highWater == "2025-06-20 09:00")
        }
    }

    @Test func newAnnualOnlyCandidateRules() {
        let fp = financialsAssemblyFingerprint()
        let v = companyFinancialsCacheVersion
        func check(
            stored: String? = "2025-06-20 09:00", current: String? = "2026-06-19 15:00",
            amendment: String? = nil, requested: Int = 6, version: String? = nil,
            fingerprint: String? = nil
        ) -> Bool {
            isNewAnnualOnlyCandidate(
                storedHighWater: stored, currentHighWater: current, amendmentHighWater: amendment,
                storedRequestedYears: requested, years: 6, storedCacheVersion: version ?? v,
                storedAssemblyFingerprint: fingerprint ?? fp)
        }
        #expect(check())
        #expect(check(amendment: "2025-06-20 09:00"))
        #expect(!check(amendment: "2025-09-18 15:00"))
        #expect(!check(stored: nil))
        #expect(!check(current: nil))
        #expect(!check(current: "2025-06-20 09:00"))
        #expect(!check(requested: 5))
        #expect(!check(version: "fin-v1"))
        #expect(!check(fingerprint: "stale"))
    }
}

// MARK: - 項目だけの組み直し

/// フェイク組み直しの呼び出し（@Sendable クロージャから記録する）。
private final class PatchCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var _fields: [String: Set<FinancialsPatchField>] = [:]
    private var _full = 0
    var fields: [String: Set<FinancialsPatchField>] { lock.withLock { _fields } }
    var full: Int { lock.withLock { _full } }
    func patched(_ code: String, _ fields: Set<FinancialsPatchField>) { lock.withLock { _fields[code] = fields } }
    func addFull() { lock.withLock { _full += 1 } }
}

/// 年度に capex を入れた応答（新しい順、2025..）。
private func makeResponseWithCapex(code: String, years: Int, capex: Double) throws -> FinancialsResponse {
    let yrs = (0..<years).map { i -> [String: Any] in
        ["fy_end": "\(2025 - i)-03-31", "doc_id": "D\(2025 - i)", "sales": 1000.0, "capex": capex]
    }
    let dict: [String: Any] = [
        "schema_version": 5, "code": code, "name": "テスト",
        "sector": "", "market": "", "currency": "JPY", "unit": "百万円", "years": yrs,
    ]
    let data = try JSONSerialization.data(withJSONObject: dict)
    return try JSONDecoder().decode(FinancialsResponse.self, from: data)
}

private func yearValues(_ response: FinancialsResponse, key: String) throws -> [Double?] {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any]
    let years = object?["years"] as? [[String: Any]] ?? []
    return years.map { $0[key] as? Double }
}

private func schemaVersion(_ response: FinancialsResponse) throws -> Int? {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any]
    return object?["schema_version"] as? Int
}

private let sampleAudit = FinancialsLlmAuditPayload(
    sgaJev: [
        SegmentNoteJevAuditPayload(
            code: "7203", docID: "D2025", axis: "sga", model: "m", threshold: 0.8, applied: true,
            needsReview: false, sentences: [], calls: [])
    ])

/// 格納行（5 年度・capex=10）を作る。
private func seedPatchRow(
    code: String, version: String, highWater: String, fingerprint: String? = nil,
    requestedYears: Int = 5, db: Database
) async throws {
    let pre = CompanyFinancials()
    pre.id = code
    pre.response = try makeResponseWithCapex(code: code, years: 5, capex: 10)
    pre.cacheVersion = version
    pre.requestedYears = requestedYears
    pre.highWater = highWater
    pre.assemblyFingerprint = fingerprint ?? financialsAssemblyFingerprint()
    pre.llmAudit = sampleAudit
    try await pre.create(on: db)
}

/// 前の版（現行 N の N-1）。
private var previousFinancialsVersion: String {
    "fin-v\((companyFinancialsCacheVersionNumber(companyFinancialsCacheVersion) ?? 1) - 1)"
}

@Suite struct FinancialsIngestFieldPatchTests {
    /// フェイク組み直し: 格納行の capex を 77 にした応答（格納行の他の値はそのまま）。
    private func fakePatch(_ calls: PatchCalls) -> FinancialsFieldPatchComputer {
        { code, stored, fields in
            calls.patched(code, fields)
            guard let patched = try? makeResponseWithCapex(code: code, years: stored.yearCount, capex: 77)
            else { return .needsFullRebuild(reason: "test") }
            return .patched(patched)
        }
    }

    @Test func previousVersionRowPatchesOnlyDeclaredFields() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: previousFinancialsVersion, highWater: "2025-06-20 09:00",
                db: app.db)

            let calls = PatchCalls()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, patchFields: fakePatch(calls)
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.full == 0)
            #expect(
                calls.fields["7203"]
                    == financialsPatchFields(fromCacheVersion: previousFinancialsVersion))
            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(summary.patchedFields == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.cacheVersion == companyFinancialsCacheVersion)
            #expect(row.highWater == "2025-06-20 09:00")
            #expect(row.requestedYears == 5)
            #expect(row.assemblyFingerprint == financialsAssemblyFingerprint())
            #expect(row.llmAudit == sampleAudit)
            #expect(try yearValues(row.response, key: "capex") == Array(repeating: 77, count: 5))
            #expect(try yearValues(row.response, key: "sales") == Array(repeating: 1000, count: 5))
        }
    }

    /// 外した正本だけが違う指紋の行も項目だけ組み直し、指紋を現行にする（次の回で全組立しない）。
    @Test func retiredSourceFingerprintRowIsPatchedAndBecomesCurrent() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: previousFinancialsVersion, highWater: "2025-06-20 09:00",
                db: app.db)
            let seeded = try #require(try await CompanyFinancials.find("7203", on: app.db))
            var parts = financialsAssemblyFingerprint().split(separator: "|").map(String.init)
            parts.insert("breakdown-capital-expenditures-overview-v3", at: 3)
            seeded.assemblyFingerprint = parts.joined(separator: "|")
            try await seeded.update(on: app.db)

            let calls = PatchCalls()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, patchFields: fakePatch(calls)
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.full == 0)
            #expect(summary.patchedFields == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.assemblyFingerprint == financialsAssemblyFingerprint())
        }
    }

    @Test func declinedPatchFallsBackToFullRebuild() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: previousFinancialsVersion, highWater: "2025-06-20 09:00",
                db: app.db)

            let calls = PatchCalls()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                patchFields: { code, _, fields in
                    calls.patched(code, fields)
                    return .needsFullRebuild(reason: "document_window_changed")
                }
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.fields.count == 1)
            #expect(calls.full == 1)
            #expect(summary.patchedFields == 0)
            #expect(summary.stored == 1)
        }
    }

    @Test func olderVersionOrStaleFingerprintRebuildsAllYears() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D1", secCode: "72030", submitDateTime: "2025-06-20 09:00",
                edinetCode: "E00001", periodEnd: "2025-03-31",
                db: app.db)
            try await seedDocument(
                "D2", secCode: "67580", submitDateTime: "2025-06-20 09:00",
                edinetCode: "E00002", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: "fin-v1", highWater: "2025-06-20 09:00", db: app.db)
            try await seedPatchRow(
                code: "6758", version: previousFinancialsVersion, highWater: "2025-06-20 09:00",
                fingerprint: "stale", db: app.db)

            let calls = PatchCalls()
            _ = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, patchFields: fakePatch(calls)
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.fields.isEmpty)
            #expect(calls.full == 2)
        }
    }

    @Test func newFilingRebuildsInsteadOfPatching() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: previousFinancialsVersion, highWater: "2025-06-20 09:00",
                db: app.db)
            try await seedDocument(
                "D2026", secCode: "72030", submitDateTime: "2026-06-19 15:00", periodEnd: "2026-03-31",
                db: app.db)

            let calls = PatchCalls()
            _ = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, patchFields: fakePatch(calls)
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5, newestYear: 2026)
            }

            #expect(calls.fields.isEmpty)
            #expect(calls.full == 1)
        }
    }

    @Test func currentRowIsSkippedWithoutFieldsOption() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: companyFinancialsCacheVersion, highWater: "2025-06-20 09:00",
                db: app.db)

            let calls = PatchCalls()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, patchFields: fakePatch(calls)
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.fields.isEmpty)
            #expect(calls.full == 0)
            #expect(summary.skipped == 1)
        }
    }

    /// `--fields`: 現行版の行も指定の項目を組み直す。行が無い・新しい提出がある会社は飛ばし、全組立しない。
    @Test func fieldsOptionPatchesEligibleRowsOnly() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "A1", secCode: "72030", submitDateTime: "2025-06-20 09:00",
                edinetCode: "E00001", periodEnd: "2025-03-31",
                db: app.db)
            try await seedDocument(
                "B1", secCode: "67580", submitDateTime: "2025-06-20 09:00",
                edinetCode: "E00002", periodEnd: "2025-03-31",
                db: app.db)
            try await seedDocument(
                "C1", secCode: "99840", submitDateTime: "2025-06-20 09:00",
                edinetCode: "E00003", periodEnd: "2025-03-31",
                db: app.db)
            try await seedDocument(
                "D1", secCode: "83060", submitDateTime: "2025-06-20 09:00",
                edinetCode: "E00004", periodEnd: "2025-03-31",
                db: app.db)
            // 7203: 現行版。6758: 前の版。9984: 行なし。8306: 新しい提出あり。
            try await seedPatchRow(
                code: "7203", version: companyFinancialsCacheVersion, highWater: "2025-06-20 09:00",
                db: app.db)
            try await seedPatchRow(
                code: "6758", version: previousFinancialsVersion, highWater: "2025-06-20 09:00",
                db: app.db)
            try await seedPatchRow(
                code: "8306", version: companyFinancialsCacheVersion, highWater: "2024-06-20 09:00",
                db: app.db)

            let calls = PatchCalls()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                appendNewYears: { _, _, _ in .needsFullRebuild(reason: "test") },
                patchFields: fakePatch(calls),
                onlyFields: [.capex, .depreciation]
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.full == 0)
            #expect(Set(calls.fields.keys) == ["7203", "6758"])
            #expect(calls.fields["7203"] == [.capex, .depreciation])
            #expect(summary.patchedFields == 2)
            #expect(summary.skipped == 2)
            let current = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(try yearValues(current.response, key: "capex") == Array(repeating: 77, count: 5))
            let previous = try #require(try await CompanyFinancials.find("6758", on: app.db))
            #expect(previous.cacheVersion == companyFinancialsCacheVersion)
            let moved = try #require(try await CompanyFinancials.find("8306", on: app.db))
            #expect(moved.highWater == "2024-06-20 09:00")
            #expect(try await CompanyFinancials.find("9984", on: app.db) == nil)
        }
    }

    /// `--fields` の項目が版のずれの項目を覆わないと、古い版の行は組み直さない（他の項目が古いまま版を上げない）。
    @Test func fieldsOptionNotCoveringVersionChangesSkipsPreviousVersionRow() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: previousFinancialsVersion, highWater: "2025-06-20 09:00",
                db: app.db)

            let calls = PatchCalls()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil, patchFields: fakePatch(calls),
                onlyFields: [.capex]
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.fields.isEmpty)
            #expect(calls.full == 0)
            #expect(summary.skipped == 1)
            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(row.cacheVersion == previousFinancialsVersion)
        }
    }

    /// `--fields` で組み直せなかった会社は全組立に戻さず飛ばす。
    @Test func fieldsOptionDeclinedPatchIsSkipped() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            try await seedPatchRow(
                code: "7203", version: companyFinancialsCacheVersion, highWater: "2025-06-20 09:00",
                db: app.db)

            let calls = PatchCalls()
            let summary = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                patchFields: { code, _, fields in
                    calls.patched(code, fields)
                    return .needsFullRebuild(reason: "xbrl_unavailable")
                },
                onlyFields: [.capex]
            ) { code in
                calls.addFull()
                return fakeSuccess(code: code, years: 5)
            }

            #expect(calls.fields.count == 1)
            #expect(calls.full == 0)
            #expect(summary.attempted == 1)
            #expect(summary.stored == 0)
            #expect(summary.skipped == 1)
        }
    }

    @Test func patchedRowKeepsStoredFirstHalfAndGetsCurrentSchema() async throws {
        try await withMigratedApp { app in
            try await seedDocument(
                "D2025", secCode: "72030", submitDateTime: "2025-06-20 09:00", periodEnd: "2025-03-31",
                db: app.db)
            let pre = CompanyFinancials()
            pre.id = "7203"
            var years = (0..<5).map { i -> [String: Any] in
                ["fy_end": "\(2025 - i)-03-31", "doc_id": "D\(2025 - i)", "capex": 10.0]
            }
            years[0]["h1_sales"] = 480.0
            years[0]["h1_doc_id"] = "H2025"
            let dict: [String: Any] = [
                "schema_version": 5, "code": "7203", "name": "テスト", "sector": "", "market": "",
                "currency": "JPY", "unit": "百万円", "years": years,
                "latest_h1": ["fy_end": "2026-03-31", "doc_id": "H2026", "sales": 500.0],
            ]
            pre.response = try JSONDecoder().decode(
                FinancialsResponse.self, from: JSONSerialization.data(withJSONObject: dict))
            pre.cacheVersion = previousFinancialsVersion
            pre.requestedYears = 5
            pre.highWater = "2025-06-20 09:00"
            pre.assemblyFingerprint = financialsAssemblyFingerprint()
            try await pre.create(on: app.db)

            _ = try await runFinancialsIngest(
                db: app.db, years: 5, limit: nil,
                patchFields: { code, stored, _ in
                    // 実装と同じく格納行を土台に項目だけ変える（ここでは上期を落とした応答を返し、
                    // 書く直前に格納行から引き継がれることを見る）。
                    guard let patched = try? makeResponseWithCapex(
                        code: code, years: stored.yearCount, capex: 77)
                    else { return .needsFullRebuild(reason: "test") }
                    return .patched(patched)
                }
            ) { code in fakeSuccess(code: code, years: 5) }

            let row = try #require(try await CompanyFinancials.find("7203", on: app.db))
            #expect(try yearValues(row.response, key: "h1_sales").first == 480)
            let object = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(row.response)) as? [String: Any]
            let latest = object?["latest_h1"] as? [String: Any]
            #expect(latest?["doc_id"] as? String == "H2026")
            #expect(try yearValues(row.response, key: "capex").first == 77)
        }
    }

    @Test func fieldPatchEligibilityRules() {
        let fp = financialsAssemblyFingerprint()
        let current = companyFinancialsCacheVersion
        let previous = previousFinancialsVersion
        let declared = financialsPatchFields(fromCacheVersion: previous)
        func check(
            stored: String? = "2025-06-20 09:00", now: String? = "2025-06-20 09:00",
            requested years: Int = 6, version: String? = nil, fingerprint: String? = nil,
            fields: Set<FinancialsPatchField>? = nil
        ) -> Set<FinancialsPatchField>? {
            financialsFieldPatchFields(
                storedHighWater: stored, currentHighWater: now, storedRequestedYears: years,
                years: 6, storedCacheVersion: version ?? previous,
                storedAssemblyFingerprint: fingerprint ?? fp, requested: fields)
        }
        #expect(check() == declared)
        #expect(check(version: current) == nil)
        #expect(check(version: current, fields: [.capex]) == [.capex])
        #expect(check(now: "2026-06-19 15:00") == nil)
        #expect(check(requested: 5) == nil)
        #expect(check(fingerprint: "stale") == nil)
        // 設備投資等の概要を正本から外す前の指紋は、capex を読み直す組み直しなら通す。
        var parts = fp.split(separator: "|").map(String.init)
        parts.insert("breakdown-capital-expenditures-overview-v3", at: 3)
        let retired = parts.joined(separator: "|")
        #expect(check(fingerprint: retired) == declared)
        #expect(check(version: current, fingerprint: retired, fields: [.capex]) == [.capex])
        #expect(check(version: current, fingerprint: retired, fields: [.depreciation]) == nil)
        #expect(check(version: current, fingerprint: retired) == nil)
        #expect(check(fingerprint: retired + "|unknown-v1") == nil)
        #expect(check(version: "fin-v1") == nil)
        #expect(check(version: "fin-v1", fields: Set(FinancialsPatchField.allCases)) == nil)
        if let declared {
            #expect(check(fields: declared) == declared)
            #expect(check(fields: Set(FinancialsPatchField.allCases)) == Set(FinancialsPatchField.allCases))
        }
    }
}

// MARK: - 空白で上書きしない守り

private func blankGuardResponse(_ years: [[String: Any]], code: String = "9999") throws -> FinancialsResponse {
    let dict: [String: Any] = [
        "schema_version": 2, "code": code, "name": "テスト",
        "sector": "", "market": "", "currency": "JPY", "unit": "百万円", "years": years,
    ]
    return try JSONDecoder().decode(
        FinancialsResponse.self, from: JSONSerialization.data(withJSONObject: dict))
}

private func blankGuardYears(_ response: FinancialsResponse) throws -> [[String: Any]] {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any]
    return (object?["years"] as? [[String: Any]]) ?? []
}

@Suite("空白で上書きしない守り")
struct BlankGuardTests {
    @Test("数字が空白になる項目は格納値を残し、別の数字は上書きし、空白から数字は書く")
    func holdsBlanksOnly() throws {
        let stored = try blankGuardResponse([
            ["fy_end": "2025-03-31", "sales": 100.0, "gross_profit": 40.0, "operating_profit": 10.0, "capex": 5.0]
        ])
        let computed = try blankGuardResponse([
            ["fy_end": "2025-03-31", "sales": 110.0, "operating_profit": 12.0, "cfo": 7.0]
        ])
        let result = guardAgainstBlanking(stored: stored, computed: computed, policy: .strict)
        let year = try #require(try blankGuardYears(result.response).first)
        #expect(year["gross_profit"] as? Double == 40.0)
        #expect(year["capex"] as? Double == 5.0)
        #expect(year["sales"] as? Double == 110.0)
        #expect(year["cfo"] as? Double == 7.0)
        #expect(Set(result.held.map(\.key)) == ["gross_profit", "capex"])
        #expect(Set(result.changed.map(\.key)) == ["sales", "operating_profit"])
    }

    @Test("--allow-blank で指定した項目は空白にしてよい")
    func allowedBlank() throws {
        let stored = try blankGuardResponse([["fy_end": "2025-03-31", "gross_profit": 40.0, "capex": 5.0]])
        let computed = try blankGuardResponse([["fy_end": "2025-03-31"]])
        let policy = try #require(parseBlankGuardPolicy("capex"))
        let result = guardAgainstBlanking(stored: stored, computed: computed, policy: policy)
        let year = try #require(try blankGuardYears(result.response).first)
        #expect(year["capex"] is NSNull)
        #expect(year["gross_profit"] as? Double == 40.0)
        #expect(result.allowedBlanks.map(\.key) == ["capex"])
        #expect(result.held.map(\.key) == ["gross_profit"])
    }

    @Test("all は全項目を許し、知らない項目名は拒む")
    func parsePolicy() {
        #expect(parseBlankGuardPolicy("all")?.allowAll == true)
        #expect(parseBlankGuardPolicy("ibd")?.allowedKeys.contains("net_de") == true)
        #expect(parseBlankGuardPolicy("nope") == nil)
        #expect(parseBlankGuardPolicy(nil) == .strict)
    }

    @Test("年度の追加・脱落と上期の項目は比べない")
    func ignoresWindowAndH1() throws {
        let stored = try blankGuardResponse([
            ["fy_end": "2024-03-31", "sales": 90.0], ["fy_end": "2023-03-31", "sales": 80.0, "h1_sales": 40.0],
        ])
        let computed = try blankGuardResponse([["fy_end": "2025-03-31", "sales": 100.0], ["fy_end": "2024-03-31", "sales": 90.0]])
        let result = guardAgainstBlanking(stored: stored, computed: computed, policy: .strict)
        #expect(result.held.isEmpty)
        #expect(try blankGuardYears(result.response).count == 2)
    }

    @Test("格納行が無ければそのまま")
    func noStored() throws {
        let computed = try blankGuardResponse([["fy_end": "2025-03-31", "sales": 100.0]])
        let result = guardAgainstBlanking(stored: nil, computed: computed, policy: .strict)
        #expect(result.held.isEmpty && result.changed.isEmpty)
    }

    @Test("有利子負債が空白で残るときは、計算で出す項目も古い値のまま残す")
    func holdsDerivedTogether() throws {
        let stored = try blankGuardResponse([
            ["fy_end": "2025-03-31", "interest_bearing_debt": 50.0, "cash_equivalents": 20.0,
             "net_cash": -30.0, "net_de": 0.5, "roic": 8.0, "sales": 100.0]
        ])
        let computed = try blankGuardResponse([
            ["fy_end": "2025-03-31", "cash_equivalents": 25.0, "net_cash": 25.0, "net_de": 0.0,
             "roic": 9.0, "sales": 110.0]
        ])
        let result = guardAgainstBlanking(stored: stored, computed: computed, policy: .strict)
        let year = try #require(try blankGuardYears(result.response).first)
        #expect(year["interest_bearing_debt"] as? Double == 50.0)
        #expect(year["net_cash"] as? Double == -30.0)
        #expect(year["net_de"] as? Double == 0.5)
        #expect(year["roic"] as? Double == 8.0)
        // 入力の現金と売上は新しい値のまま。
        #expect(year["cash_equivalents"] as? Double == 25.0)
        #expect(year["sales"] as? Double == 110.0)
    }

    @Test("ibd を許せば有利子負債とその計算項目は一緒に空白にできる")
    func allowIbdGroup() throws {
        let stored = try blankGuardResponse([
            ["fy_end": "2025-03-31", "interest_bearing_debt": 50.0, "net_cash": -30.0, "net_de": 0.5, "roic": 8.0]
        ])
        let computed = try blankGuardResponse([["fy_end": "2025-03-31"]])
        let policy = try #require(parseBlankGuardPolicy("ibd"))
        let result = guardAgainstBlanking(stored: stored, computed: computed, policy: policy)
        #expect(result.held.isEmpty)
        #expect(Set(result.allowedBlanks.map(\.key)) == ["interest_bearing_debt", "net_cash", "net_de", "roic"])
    }
}
