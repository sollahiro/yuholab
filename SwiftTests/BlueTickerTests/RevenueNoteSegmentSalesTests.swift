import Foundation
import Testing

@testable import BlueTickerCore

/// SPEC_ORACLE: セグメント情報に収益が無い書類の、収益の分解注記からの区分別売上。
@Suite struct RevenueNoteSegmentSalesTests {
    private let labels = ["AReportableSegmentMember": "甲", "BReportableSegmentMember": "乙"]
    private let other =
        "OperatingSegmentsNotIncludedInReportableSegmentsAndOtherRevenueGeneratingBusinessActivitiesMember"

    private func fact(_ member: String?) -> BreakdownFact {
        BreakdownFact(
            tag: "GrossProfitIFRS", contextRef: "CurrentYearDuration_\(member ?? "")",
            dimensions: member.map { ["OperatingSegmentsAxis": $0] } ?? [:],
            value: 1, label: nil, unitRef: "JPY", decimals: "-6")
    }

    private var facts: [BreakdownFact] {
        [
            fact(nil), fact("AReportableSegmentMember"), fact("BReportableSegmentMember"),
            fact("ReportableSegmentsMember"), fact(other), fact("ReconcilingItemsMember"),
        ]
    }

    private func table(_ header: String, _ total: String, period: String = "当期") -> BreakdownTable {
        BreakdownTable(
            heading: "収益認識関係",
            markdown: "| \(header) |\n|---|\n| 顧客との契約から認識した収益 | 1 |\n| \(total) |",
            period: period, unitCaption: "百万円")
    }

    private func salesFacts(_ tables: [BreakdownTable], sales: Double = 307_000_000)
        -> [BreakdownFact]?
    {
        RevenueNoteSegmentSales.salesFacts(
            tables: tables, facts: facts, labelsByTag: labels, consolidatedSales: sales,
            tag: "NoteTextBlock")
    }

    private let header = " | 甲 | 乙 | 合計 | その他 | 調整・消去 | 連結金額"
    private let total = "合計 | 100 | 200 | 300 | 8 | △1 | 307"

    @Test func readsTotalRowByMember() throws {
        let result = try #require(salesFacts([table(header, total)]))
        let values = Dictionary(
            uniqueKeysWithValues: result.map {
                (XBRLUtils.primaryBreakdownMember($0.dimensions) ?? "", $0.value)
            })
        #expect(values["AReportableSegmentMember"] == 100_000_000)
        #expect(values["BReportableSegmentMember"] == 200_000_000)
        #expect(values["ReportableSegmentsMember"] == 300_000_000)
        #expect(values["ReconcilingItemsMember"] == -1_000_000)
        #expect(values[""] == 307_000_000)
        #expect(result.allSatisfy { $0.tag == "NoteTextBlock" })
    }

    @Test func rejectsMissingSegmentColumn() {
        #expect(salesFacts([table(" | 甲 | 連結金額", "合計 | 100 | 100")], sales: 100_000_000) == nil)
    }

    @Test func rejectsUnknownColumn() {
        #expect(salesFacts([table(" | 甲 | 乙 | 丙 | 連結金額", "合計 | 100 | 200 | 7 | 307")]) == nil)
    }

    @Test func rejectsSumMismatchAndOtherConsolidatedSales() {
        #expect(salesFacts([table(header, "合計 | 100 | 150 | 250 | 8 | △1 | 307")]) == nil)
        #expect(salesFacts([table(header, total)], sales: 400_000_000) == nil)
    }

    @Test func ignoresPriorPeriodTable() {
        #expect(salesFacts([table(header, total, period: "前期")]) == nil)
    }
}
