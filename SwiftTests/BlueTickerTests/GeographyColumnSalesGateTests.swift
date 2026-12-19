// 地域別の列選択の前に、全社列の表合計が連結売上と食い違う列を外すゲート
// （`GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales`）。
// 本田技研 S100OBEJ / S100R1U9 / S100LLW5: 外部顧客の売上表と、セグメント間を含む所在地別セグメント表が並び、
// Jev が割れて jev_column_sample_disagreement になっていた。

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct GeographyColumnSalesGateTests {
    private typealias Candidates = RevenueRecognitionCandidates

    /// 地域の行 1 つ + 「計」行 1 つの小さな表。`total` が nil なら合計行を持たない。
    private static func table(
        index: Int, total: String?, itemLabel: String = "日本"
    ) -> Candidates.ParsedTable {
        var grid = [["区分", "計"], [itemLabel, "1,000"]]
        var totals: [Candidates.Total] = []
        if let total {
            grid.append(["計", total])
            totals = [Candidates.Total(label: "計", row: 2)]
        }
        return Candidates.ParsedTable(
            tableIndex: index, grid: grid, headerRowCount: 1, columnHeaders: [1: "計"],
            precedingCaption: nil, unitCaption: nil, period: "当期",
            items: [Candidates.Item(group: "", label: itemLabel, row: 1, isPartial: false)],
            totals: totals, groups: [])
    }

    private static func column(_ key: String, table: Int) -> Candidates.AmountColumn {
        Candidates.AmountColumn(key: key, tableIndex: table, column: 1, header: "計")
    }

    private static let sales: Double = 14_000 * 1_000_000  // 百万円表の 14,000 = 連結売上

    @Test func dropsColumnsWhoseTotalContradictsSalesWhenAnotherColumnMatches() {
        let tables = [
            Self.table(index: 1, total: nil),  // 合計が読めない（外部顧客の売上表）
            Self.table(index: 2, total: "17,000"),  // 連結売上と合わない
            Self.table(index: 3, total: "14,000"),  // 連結売上と一致
        ]
        let offered = [Self.column("t1", table: 1), Self.column("t2", table: 2), Self.column("t3", table: 3)]
        let kept = GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales(
            offered, tables: tables, consolidatedSales: Self.sales)
        #expect(kept.map(\.key) == ["t1", "t3"])
    }

    @Test func keepsEverythingWhenNoColumnMatchesSales() {
        let tables = [Self.table(index: 1, total: "17,000"), Self.table(index: 2, total: "9,000")]
        let offered = [Self.column("t1", table: 1), Self.column("t2", table: 2)]
        let kept = GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales(
            offered, tables: tables, consolidatedSales: Self.sales)
        #expect(kept == offered)
    }

    @Test func keepsUnreadableTotalsAndAMatchingColumnAlone() {
        let tables = [Self.table(index: 1, total: nil), Self.table(index: 2, total: "14,000")]
        let offered = [Self.column("t1", table: 1), Self.column("t2", table: 2)]
        let kept = GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales(
            offered, tables: tables, consolidatedSales: Self.sales)
        #expect(kept == offered)  // 食い違う列が無い
    }

    @Test func dropsInterSegmentTablesOnlyWhenSomethingWasContradictedAndAnotherTableRemains() {
        let tables = [
            Self.table(index: 1, total: nil),
            Self.table(index: 2, total: "17,000", itemLabel: "(2) セグメント間"),
            Self.table(index: 3, total: "14,000", itemLabel: "(2) セグメント間"),
        ]
        let offered = [Self.column("t1", table: 1), Self.column("t2", table: 2), Self.column("t3", table: 3)]
        let kept = GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales(
            offered, tables: tables, consolidatedSales: Self.sales)
        #expect(kept.map(\.key) == ["t1"])

        // セグメント間の表しか残らないときは、その表を残す（候補を空にしない）。
        let onlyInter = GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales(
            [Self.column("t2", table: 2), Self.column("t3", table: 3)],
            tables: tables, consolidatedSales: Self.sales)
        #expect(onlyInter.map(\.key) == ["t3"])
    }

    @Test func singleOrZeroSalesOfferIsReturnedAsIs() {
        let tables = [Self.table(index: 1, total: "17,000")]
        let offered = [Self.column("t1", table: 1)]
        #expect(GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales(
            offered, tables: tables, consolidatedSales: Self.sales) == offered)
        #expect(GeographyBreakdownLLMNormalizer.dropColumnsContradictingConsolidatedSales(
            offered + offered, tables: tables, consolidatedSales: 0) == offered + offered)
    }
}
