import Foundation
import Testing

@testable import BlueTickerCore

/// US-GAAP で本表に純資産・親会社持分が取れない会社（ROIC・ROE が欠測していた）の補完。
@Suite struct USGAAPEquityFallbackTests {
    private func line(_ label: String, _ value: Double) -> StatementLineItem {
        StatementLineItem(tag: "", label: label, value: value, unit: "JPY", order: nil)
    }

    /// 野村 8604 型: 主要な経営指標等に親会社持分の金額タグが無く、BS の「当社株主資本合計」で補う。
    @Test func parentEquityFallsBackToBalanceSheetParentRow() {
        let year = StatementYear(
            fyEnd: "2026-03-31", financialPeriod: "FY", docId: "S100YC5C",
            balanceSheet: [
                line("当社株主資本合計", 3_707_868),
                line("非支配持分", 147_047),
                line("資本合計", 3_854_915),
            ],
            incomeStatement: [], cashFlow: [])
        let values = StatementFinancialsResolver.resolveFromUSGAAPStatement(year, tagElements: [:])
        #expect(values.parentEquity == 3_707_868)
        #expect(values.netAssets == 3_854_915)
    }

    /// 主要な経営指標等の親会社持分があれば、BS の行より優先する。
    @Test func summaryParentEquityWins() {
        let year = StatementYear(
            fyEnd: "2026-03-31", financialPeriod: "FY", docId: "X",
            balanceSheet: [line("当社株主資本合計", 1), line("資本合計", 5)],
            incomeStatement: [], cashFlow: [])
        let tags: XbrlTagElements = [
            "EquityAttributableToOwnersOfParentUSGAAPSummaryOfBusinessResults": ["CurrentYearInstant": 4]
        ]
        let values = StatementFinancialsResolver.resolveFromUSGAAPStatement(year, tagElements: tags)
        #expect(values.parentEquity == 4)
    }

    /// 村田 6981 型: 連結 BS が XBRL に無く、主要な経営指標等の親会社持分だけ。純資産をそれで補う。
    @Test func netAssetsFallsBackToSummaryEquity() {
        let year = StatementYear(
            fyEnd: "2023-03-31", financialPeriod: "FY", docId: "S100R773",
            balanceSheet: [], incomeStatement: [], cashFlow: [])
        let tags: XbrlTagElements = [
            "EquityAttributableToOwnersOfParentUSGAAPSummaryOfBusinessResults": ["CurrentYearInstant": 2_402_511]
        ]
        let values = StatementFinancialsResolver.resolveFromUSGAAPStatement(year, tagElements: tags)
        #expect(values.netAssets == 2_402_511)
        #expect(values.parentEquity == 2_402_511)

        let withTotal: XbrlTagElements = tags.merging([
            Xbrl.usgaapSummaryTotalEquityTag: ["CurrentYearInstant": 2_500_000]
        ]) { a, _ in a }
        #expect(
            StatementFinancialsResolver.resolveFromUSGAAPStatement(year, tagElements: withTotal).netAssets
                == 2_500_000)
    }
}
