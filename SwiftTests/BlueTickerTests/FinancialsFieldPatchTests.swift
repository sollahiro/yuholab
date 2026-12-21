import Foundation
import Testing

@testable import BlueTickerCore

// financials の項目だけの組み直し（`FinancialsPatchField`）。版のずれから組み直す項目を決める規則、
// 年度の窓が格納行と同じときだけ組み直す判定、組み直した応答が格納行の他の値を変えないことを固定する。

@Suite struct FinancialsFieldPatchTests {
    // MARK: - 版のずれと項目

    @Test func fieldsFromOneVersionBehind() {
        let changes: [Int: Set<FinancialsPatchField>] = [26: [.capex, .depreciation]]
        #expect(
            financialsPatchFields(
                fromCacheVersion: "fin-v25", toCacheVersion: "fin-v26", changes: changes)
                == [.capex, .depreciation])
    }

    @Test func fieldsAcrossSeveralDeclaredVersionsAreUnited() {
        let changes: [Int: Set<FinancialsPatchField>] = [26: [.capex], 27: [.depreciation]]
        #expect(
            financialsPatchFields(
                fromCacheVersion: "fin-v25", toCacheVersion: "fin-v27", changes: changes)
                == [.capex, .depreciation])
    }

    @Test func undeclaredVersionInBetweenNeedsFullRebuild() {
        let changes: [Int: Set<FinancialsPatchField>] = [26: [.capex, .depreciation]]
        #expect(
            financialsPatchFields(
                fromCacheVersion: "fin-v24", toCacheVersion: "fin-v26", changes: changes) == nil)
        #expect(
            financialsPatchFields(
                fromCacheVersion: "fin-v25", toCacheVersion: "fin-v27", changes: changes) == nil)
    }

    @Test func currentNewerOrUnparsableVersionHasNoFields() {
        let changes: [Int: Set<FinancialsPatchField>] = [26: [.capex]]
        #expect(
            financialsPatchFields(
                fromCacheVersion: "fin-v26", toCacheVersion: "fin-v26", changes: changes) == nil)
        #expect(
            financialsPatchFields(
                fromCacheVersion: "fin-v27", toCacheVersion: "fin-v26", changes: changes) == nil)
        #expect(
            financialsPatchFields(
                fromCacheVersion: "legacy", toCacheVersion: "fin-v26", changes: changes) == nil)
    }

    /// fin-v26 は設備投資と減価償却費だけを変えた版。fin-v25 の行は 2 項目だけ組み直せば現行になる。
    @Test func currentVersionDeclaresCapexAndDepreciation() {
        #expect(companyFinancialsCacheVersion == "fin-v26")
        #expect(financialsPatchFields(fromCacheVersion: "fin-v25") == [.capex, .depreciation])
        #expect(financialsPatchFields(fromCacheVersion: "fin-v24") == nil)
    }

    /// 版の表に書く番号は現行以下（未来の版を先に書かない）。
    @Test func declaredVersionsAreNotNewerThanCurrent() throws {
        let current = try #require(companyFinancialsCacheVersionNumber(companyFinancialsCacheVersion))
        #expect(financialsFieldChangesByVersion.keys.allSatisfy { $0 <= current })
    }

    /// 項目名は financials の公開キー（`--fields` に書く名前と応答のキーを揃える）。
    @Test func fieldNamesArePublicFinancialsKeys() {
        let keys = Set(FinancialsYear.CodingKeys.allCases.map(\.rawValue))
        for field in FinancialsPatchField.allCases {
            #expect(keys.contains(field.rawValue))
        }
    }

    @Test func parsesFieldList() {
        #expect(parseFinancialsPatchFields("capex,depreciation") == [.capex, .depreciation])
        #expect(parseFinancialsPatchFields(" capex , ") == [.capex])
        #expect(parseFinancialsPatchFields("capex,sga") == nil)
        #expect(parseFinancialsPatchFields("") == nil)
        #expect(parseFinancialsPatchFields(nil) == nil)
    }

    // MARK: - 年度の窓

    private func year(_ fy: Int, capex: Double? = nil, docID: String? = nil) -> FinancialsYear {
        var y = FinancialsYear()
        y.fyEnd = "\(fy)-03-31"
        y.docId = docID ?? "D\(fy)"
        y.sales = 1000 + Double(fy - 2020)
        y.sga = 200
        y.capex = capex
        y.cfo = 90
        y.cfi = -40
        y.cff = 50
        return y
    }

    private func document(_ fy: Int) -> [String: Any] {
        ["docID": "D\(fy)", "edinet_fy_end": "\(fy)-03-31", "period_type": "FY"]
    }

    @Test func patchesWhenWindowMatchesStoredDocuments() {
        let stored = (2021...2025).reversed().map { year($0) }
        let plan = planFinancialsFieldPatch(
            targetDocuments: (2021...2025).reversed().map(document), stored: stored)
        guard case .patch(let documents) = plan else {
            Issue.record("expected patch, got \(plan)")
            return
        }
        #expect(Set(documents.keys) == Set((2021...2025).map { "D\($0)" }))
    }

    @Test func newAnnualReportInWindowNeedsFullRebuild() {
        let stored = (2021...2025).reversed().map { year($0) }
        let plan = planFinancialsFieldPatch(
            targetDocuments: (2022...2026).reversed().map(document), stored: stored)
        guard case .fullRebuild(let reason) = plan else {
            Issue.record("expected full rebuild")
            return
        }
        #expect(reason == "document_window_changed")
    }

    @Test func storedYearMissingFromWindowNeedsFullRebuild() {
        let stored = (2021...2025).reversed().map { year($0) }
        let plan = planFinancialsFieldPatch(
            targetDocuments: (2022...2025).reversed().map(document), stored: stored)
        guard case .fullRebuild(let reason) = plan else {
            Issue.record("expected full rebuild")
            return
        }
        #expect(reason == "document_window_changed")
    }

    @Test func storedYearWithoutDocNeedsFullRebuild() {
        var stored = (2021...2025).reversed().map { year($0) }
        stored[2].docId = nil
        guard case .fullRebuild(let reason) = planFinancialsFieldPatch(
            targetDocuments: (2021...2025).reversed().map(document), stored: stored)
        else {
            Issue.record("expected full rebuild")
            return
        }
        #expect(reason == "stored_year_without_doc")
        guard case .fullRebuild = planFinancialsFieldPatch(targetDocuments: [], stored: []) else {
            Issue.record("expected full rebuild")
            return
        }
    }

    // MARK: - 書き換え

    @Test func assignWritesOnlyTheField() throws {
        var patched = year(2025, capex: 999)
        FinancialsPatchField.capex.assign(120, to: &patched)
        FinancialsPatchField.depreciation.assign(nil, to: &patched)
        #expect(patched.capex == 120)
        #expect(patched.depreciation == nil)

        var expected = year(2025, capex: 120)
        expected.depreciation = nil
        #expect(try json([patched]) == json([expected]))
    }

    @Test func assignWritesEmployeesAsPeople() {
        var patched = year(2023)
        FinancialsPatchField.employees.assign(355, to: &patched)
        #expect(patched.employees == 355)
        FinancialsPatchField.employees.assign(nil, to: &patched)
        #expect(patched.employees == nil)
        #expect(parseFinancialsPatchFields("employees") == [.employees])
    }

    @Test func assignWritesShareholderReturnFields() {
        var patched = year(2025)
        FinancialsPatchField.buybackSS.assign(12, to: &patched)
        FinancialsPatchField.buybackCF.assign(11, to: &patched)
        FinancialsPatchField.dividendPaidCF.assign(30, to: &patched)
        #expect(patched.buybackSS == 12)
        #expect(patched.buybackCF == 11)
        #expect(patched.dividendPaidCf == 30)
        FinancialsPatchField.buybackSS.assign(nil, to: &patched)
        #expect(patched.buybackSS == nil)
        #expect(parseFinancialsPatchFields("buyback_ss,buyback_cf,dividend_paid_cf")
            == [.buybackSS, .buybackCF, .dividendPaidCF])
    }

    @Test func capexAndDepreciationHaveNoDependents() throws {
        let stored = (2021...2025).reversed().map { year($0, capex: 10) }
        var years = stored
        FinancialsPatchField.recomputeDependents(of: [.capex, .depreciation], in: &years)
        #expect(try json(years) == json(stored))
    }

    @Test func patchedResponseKeepsEnvelopeAndFirstHalf() throws {
        var storedYears = (2021...2025).reversed().map { year($0, capex: 10) }
        storedYears[0].h1Sales = 480
        storedYears[0].h1NetProfit = 30
        storedYears[0].h1DocId = "H2025"
        var stored = FinancialsResponse(
            schemaVersion: 5, code: "7203", name: "トヨタ自動車", sector: "輸送用機器",
            market: "プライム", currency: "JPY", unit: "百万円", years: storedYears)
        stored.latestFirstHalf = FirstHalfIncome(
            fyEnd: "2026-03-31", docID: "H2026", sales: 500, netProfit: 31)

        var years = storedYears
        for index in years.indices {
            FinancialsPatchField.capex.assign(77, to: &years[index])
        }
        let response = patchedFinancialsResponse(stored: stored, years: years)

        #expect(response.schemaVersion == Api.financialsSchemaVersion)
        #expect(response.name == "トヨタ自動車")
        #expect(response.latestFirstHalf?.docID == "H2026")
        #expect(response.years.map(\.capex) == Array(repeating: 77, count: 5))
        #expect(response.years[0].h1DocId == "H2025")
        #expect(response.years.map(\.sales) == storedYears.map(\.sales))
        #expect(response.years.map(\.cff) == storedYears.map(\.cff))
    }

    private func json(_ years: [FinancialsYear]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(years), as: UTF8.self)
    }
}

@Suite struct FinancialsRegulatoryRatioPatchTests {
    @Test func newFieldsAreParsedAndNamedByPublicKey() {
        #expect(
            parseFinancialsPatchFields("equity_ratio, cet1_ratio,domestic_capital_ratio")
                == [.equityRatio, .cet1Ratio, .domesticCapitalRatio])
        #expect(FinancialsPatchField.equityRatio.rawValue == "equity_ratio")
    }

    @Test func assignWritesOnlyTheRatioAndNilClearsIt() throws {
        var year = FinancialsYear(YearEntry(fyEnd: "2026-03-31", financialPeriod: "2026年03月期", rawData: RawData(), calculatedData: CalculatedData()))
        FinancialsPatchField.cet1Ratio.assign(12.47, to: &year)
        #expect(year.cet1Ratio == 12.47)
        #expect(year.equityRatio == nil)
        #expect(year.domesticCapitalRatio == nil)
        FinancialsPatchField.cet1Ratio.assign(nil, to: &year)
        #expect(year.cet1Ratio == nil)
    }

    @Test func ratiosRoundTripThroughRawData() {
        var raw = RawData()
        raw.equityRatio = 5.15
        raw.domesticCapitalRatio = 12.3
        let year = FinancialsYear(YearEntry(fyEnd: "2026-03-31", financialPeriod: "2026年03月期", rawData: raw, calculatedData: CalculatedData()))
        #expect(year.equityRatio == 5.15)
        #expect(year.toYearEntry().rawData.equityRatio == 5.15)
        #expect(year.toYearEntry().rawData.domesticCapitalRatio == 12.3)
        #expect(year.jsonObject()["equity_ratio"] as? Double == 5.15)
        #expect(year.jsonObject()["cet1_ratio"] is NSNull)
    }
}
