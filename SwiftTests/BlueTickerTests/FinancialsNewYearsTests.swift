import Foundation
import Testing

@testable import BlueTickerCore

// 新しい有報の年度だけを足す組立（`planNewFinancialsYears` / `mergeNewFinancialsYears` /
// `appendedFinancialsResponse`）。差分で足した窓が、同じ書類を全部組み立てた結果と同じ値になることを固定する。

@Suite struct FinancialsNewYearsTests {
    /// 1 年度分の内部モデル（processDocument の出力相当）。年ごとに値を少しずつ変える。
    private func entry(year: Int) -> YearEntry {
        let k = Double(year - 2018)
        var raw = RawData()
        raw.sales = 1000 + 100 * k
        raw.op = 100 + 12 * k
        raw.np = 60 + 7 * k
        raw.parentEquity = 800 + 30 * k
        raw.salesLabel = "売上高"
        var calc = CalculatedData()
        calc.docID = "D\(year)"
        calc.grossProfit = 300 + 25 * k
        calc.sellingGeneralAdministrativeExpenses = 200 + 13 * k
        calc.opLabel = "営業利益"
        calc.totalAssets = 2000 + 50 * k
        calc.netAssets = 900 + 30 * k
        calc.accountsReceivable = 150 + 5 * k
        calc.inventory = 120 + 4 * k
        calc.accountsPayable = 90 + 3 * k
        return YearEntry(
            fyEnd: "\(year)-03-31", financialPeriod: "\(year)年03月期", rawData: raw,
            calculatedData: calc)
    }

    /// 全組立（`fetchAndBuild` と同じ並べ替えと年をまたぐ計算）。
    private func fullBuild(_ years: ClosedRange<Int>) -> [FinancialsYear] {
        var entries = years.map(entry(year:))
        entries.sort { ($0.fyEnd ?? "") > ($1.fyEnd ?? "") }
        applyOperatingProfitChangeToYears(&entries)
        applyRoeDuPontToYears(&entries)
        applyWorkingCapitalAndCCCToYears(&entries)
        return uniquedYearsByFyEnd(entries.map { FinancialsYear($0) })
    }

    private func document(year: Int) -> [String: Any] {
        ["docID": "D\(year)", "edinet_fy_end": "\(year)-03-31", "period_type": "FY"]
    }

    private func json(_ years: [FinancialsYear]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(years), as: UTF8.self)
    }

    // MARK: - 判定

    @Test func plansOnlyTheNewerAnnualReport() throws {
        let stored = fullBuild(2020...2025)
        let plan = planNewFinancialsYears(
            targetDocuments: (2021...2026).reversed().map(document(year:)), stored: stored)
        guard case .append(let newDocuments, let retained) = plan else {
            Issue.record("expected append, got \(plan)")
            return
        }
        #expect(newDocuments.map { $0["docID"] as? String } == ["D2026"])
        #expect(retained == Set((2021...2025).map { "D\($0)" }))
    }

    @Test func rebuildsWhenAnUnstoredReportIsNotTheNewest() {
        // 格納行に無い 2019 年度の書類が窓に入る（索引の抜け・解けなかった年など）
        let stored = fullBuild(2020...2025).filter { $0.docId != "D2022" }
        let plan = planNewFinancialsYears(
            targetDocuments: (2021...2026).reversed().map(document(year:)), stored: stored)
        guard case .fullRebuild(let reason) = plan else {
            Issue.record("expected fullRebuild")
            return
        }
        #expect(reason == "unstored_document_not_newest")
    }

    @Test func rebuildsWhenNothingNewIsInTheWindow() {
        let plan = planNewFinancialsYears(
            targetDocuments: (2020...2025).reversed().map(document(year:)),
            stored: fullBuild(2020...2025))
        guard case .fullRebuild(let reason) = plan else {
            Issue.record("expected fullRebuild")
            return
        }
        #expect(reason == "no_new_annual_document")
    }

    @Test func rebuildsWithoutStoredYearsOrDocIDs() {
        let target = (2021...2026).reversed().map(document(year:))
        if case .append = planNewFinancialsYears(targetDocuments: target, stored: []) {
            Issue.record("empty stored row must rebuild")
        }
        var stored = fullBuild(2020...2025)
        stored[2].docId = nil
        if case .append = planNewFinancialsYears(targetDocuments: target, stored: stored) {
            Issue.record("stored year without doc_id must rebuild")
        }
    }

    // MARK: - 全組立と同じ値

    @Test func appendedWindowMatchesFullBuildOfTheSameSixReports() throws {
        // 前回: 2020..2025 の 6 本を全組立。今回: 2026 の有報が出て窓は 2021..2026。
        let stored = fullBuild(2020...2025)
        let merged = mergeNewFinancialsYears(
            newEntries: [entry(year: 2026)], stored: stored,
            retainedDocIDs: Set((2021...2025).map { "D\($0)" }))
        let expected = fullBuild(2021...2026)
        #expect(try json(merged) == json(expected))
        // 新しい年度の前年差は前の年（格納行）から計算される
        #expect(merged.first?.fyEnd == "2026-03-31")
        #expect(merged.first?.businessProfitChange != nil)
        // 窓の最古年（2021）は全組立と同じく前年差なし
        #expect(merged.last?.fyEnd == "2021-03-31")
        #expect(merged.last?.businessProfitChange == nil)
    }

    @Test func appendedWindowMatchesFullBuildForShortHistory() throws {
        // 有報がまだ 3 本しかない会社に 4 本目が出た（古い年度は落ちない）
        let stored = fullBuild(2023...2025)
        let merged = mergeNewFinancialsYears(
            newEntries: [entry(year: 2026)], stored: stored,
            retainedDocIDs: Set((2023...2025).map { "D\($0)" }))
        #expect(try json(merged) == json(fullBuild(2023...2026)))
    }

    @Test func twoNewReportsAtOnceMatchFullBuild() throws {
        let stored = fullBuild(2019...2024)
        let merged = mergeNewFinancialsYears(
            newEntries: [entry(year: 2026), entry(year: 2025)], stored: stored,
            retainedDocIDs: Set((2021...2024).map { "D\($0)" }))
        #expect(try json(merged) == json(fullBuild(2021...2026)))
    }

    // MARK: - 封筒と Jev 監査

    @Test func auditsDropOnlyYearsThatLeftTheWindow() {
        func audit(_ docID: String) -> SegmentNoteJevAuditPayload {
            SegmentNoteJevAuditPayload(
                code: "", docID: docID, axis: "sga", model: "m", threshold: 0.8, applied: true,
                needsReview: false, sentences: [], calls: [])
        }
        let storedYears = fullBuild(2020...2025)
        let stored = FinancialsResponse(
            schemaVersion: Api.financialsSchemaVersion, code: "7203", name: "旧名", sector: "",
            market: "", currency: "JPY", unit: "百万円", years: storedYears)
        let storedAudit = FinancialsLlmAuditPayload(
            sgaJev: [audit("D2020"), audit("D2023")], cashAllocationJev: [audit("D2020")])
        var fresh = entry(year: 2026)
        fresh.calculatedData.sgaJevAudit = audit("D2026")
        let merged = mergeNewFinancialsYears(
            newEntries: [fresh], stored: storedYears,
            retainedDocIDs: Set((2021...2025).map { "D\($0)" }))

        let response = appendedFinancialsResponse(
            code: "7203", name: "トヨタ自動車", sector: "輸送用機器", market: "プライム",
            years: merged, newEntries: [fresh], stored: stored, storedAudit: storedAudit)

        #expect(response.sgaJevAudits.map(\.docID) == ["D2026", "D2023"])
        #expect(response.sgaJevAudits.first?.code == "7203")
        #expect(response.cashAllocationJevAudits.isEmpty)
        #expect(response.sgaJevLlmAudit?.cashAllocationJev == nil)
        #expect(response.name == "トヨタ自動車")
        #expect(response.schemaVersion == Api.financialsSchemaVersion)
        #expect(
            response.years.map(\.fyEnd)
                == (2021...2026).reversed().map { Optional("\($0)-03-31") })
    }
}
