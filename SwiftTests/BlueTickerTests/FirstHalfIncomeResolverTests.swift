import Foundation
import Testing

@testable import BlueTickerCore

/// 上期（H1）の売上高・純利益の抽出と、通期行への付与。
@Suite struct FirstHalfIncomeResolverTests {
    // MARK: - 抽出

    /// 半期報告書(160): 当期の上期累計（InterimDuration）だけを読み、前年同期は読まない。
    @Test func halfYearReportReadsInterimDurationOnly() {
        let tags: XbrlTagElements = [
            "NetSales": ["InterimDuration": 600_000_000, "Prior1InterimDuration": 550_000_000],
            "ProfitLossAttributableToOwnersOfParent": [
                "InterimDuration": 40_000_000, "Prior1InterimDuration": 35_000_000,
            ],
            "Assets": ["InterimInstant": 2_000_000_000],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values.sales == 600_000_000)
        #expect(values.netProfit == 40_000_000)
    }

    /// 第2四半期報告書(140): 6か月累計（CurrentYTDDuration）を読み、第2四半期の3か月は読まない。
    @Test func quarterlyReportReadsYearToDateNotQuarter() {
        let tags: XbrlTagElements = [
            "RevenueIFRS": [
                "CurrentYTDDuration": 18_000_000_000, "CurrentQuarterDuration": 9_500_000_000,
                "Prior1YTDDuration": 17_000_000_000,
            ],
            "ProfitLossAttributableToOwnersOfParentIFRS": [
                "CurrentYTDDuration": 1_200_000_000, "CurrentQuarterDuration": 700_000_000,
            ],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "140")
        #expect(values.sales == 18_000_000_000)
        #expect(values.netProfit == 1_200_000_000)
    }

    /// 当期の値が無いタグは前年同期へ落ちない（前年の値を今期の上期として出さない）。
    @Test func priorPeriodIsNeverUsedAsFallback() {
        let tags: XbrlTagElements = [
            "NetSales": ["Prior1InterimDuration": 550_000_000],
            "ProfitLossAttributableToOwnersOfParent": ["Prior1InterimDuration": 35_000_000],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values == .init(sales: nil, netProfit: nil))
    }

    /// 純損失（マイナス）もそのまま返す。US-GAAP は経営指標等の要約タグ。
    @Test func usGaapSummaryTagsAndNegativeProfit() {
        let tags: XbrlTagElements = [
            "RevenuesUSGAAPSummaryOfBusinessResults": ["CurrentYTDDuration": 5_000_000_000],
            "NetIncomeLossAttributableToOwnersOfParentUSGAAPSummaryOfBusinessResults": [
                "CurrentYTDDuration": -300_000_000,
            ],
        ]
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "140")
        #expect(values.sales == 5_000_000_000)
        #expect(values.netProfit == -300_000_000)
    }

    /// 連結の無い会社は単体（_NonConsolidatedMember）の上期累計を読む。
    @Test func nonConsolidatedOnlyFilerUsesNonConsolidatedMember() {
        let tags: XbrlTagElements = [
            "NetSales": [
                "InterimDuration_NonConsolidatedMember": 300_000_000,
                "Prior1InterimDuration_NonConsolidatedMember": 280_000_000,
            ],
            "ProfitLoss": ["InterimDuration_NonConsolidatedMember": 20_000_000],
        ]
        let elements = FirstHalfIncomeResolver.currentPeriodElements(tags, docTypeCode: "160")
        #expect(elements["NetSales"] == ["CurrentYearDuration_NonConsolidatedMember": 300_000_000])
        let values = FirstHalfIncomeResolver.resolve(tagElements: tags, docTypeCode: "160")
        #expect(values.sales == 300_000_000)
    }

    // MARK: - 通期行への付与

    private func year(_ fyEnd: String, sales: Double?, np: Double?) -> YearEntry {
        var raw = RawData()
        raw.sales = sales
        raw.np = np
        return YearEntry(fyEnd: fyEnd, financialPeriod: "", rawData: raw, calculatedData: CalculatedData())
    }

    @Test func attachesSameFiscalYearAndReturnsNewerFirstHalfOnly() {
        var years = [
            year("2025-03-31", sales: 12_633, np: -6_708),
            year("2024-03-31", sales: 12_685, np: 426),
        ]
        let halves = [
            FirstHalfIncome(fyEnd: "2026-03-31", docID: "D26", sales: 5_578, netProfit: -2_219),
            FirstHalfIncome(fyEnd: "2025-03-31", docID: "D25", sales: 5_982, netProfit: 19),
            FirstHalfIncome(fyEnd: "2024-03-31", docID: "D24", sales: 6_177, netProfit: 286),
        ]
        let latest = applyFirstHalfIncome(
            halves, to: &years, fullYearFyEnds: ["2025-03-31", "2024-03-31"])
        #expect(years[0].rawData.h1Sales == 5_982)
        #expect(years[0].rawData.h1NP == 19)
        #expect(years[0].rawData.h1DocID == "D25")
        #expect(years[1].rawData.h1NP == 286)
        #expect(latest == FirstHalfIncome(fyEnd: "2026-03-31", docID: "D26", sales: 5_578, netProfit: -2_219))
    }

    /// 決算期変更の年（12 か月でない）には付けない。上期売上が通期を超える（定義の食い違い）なら売上だけ外す。
    @Test func skipsIrregularPeriodAndRejectsSalesAboveFullYear() {
        var years = [
            year("2025-12-31", sales: 900, np: 50),
            year("2024-12-31", sales: 700, np: 30),
        ]
        let halves = [
            FirstHalfIncome(fyEnd: "2025-12-31", docID: "A", sales: 1_200, netProfit: 20),
            FirstHalfIncome(fyEnd: "2024-12-31", docID: "B", sales: 300, netProfit: 10),
        ]
        let latest = applyFirstHalfIncome(halves, to: &years, fullYearFyEnds: ["2025-12-31"])
        #expect(years[0].rawData.h1Sales == nil)
        #expect(years[0].rawData.h1NP == 20)
        #expect(years[1].rawData.h1Sales == nil)
        #expect(years[1].rawData.h1NP == nil)
        #expect(years[1].rawData.h1DocID == nil)
        #expect(latest == nil)
    }

    @Test func twelveMonthPeriodAllowsFiftyTwoWeekYears() {
        #expect(isTwelveMonthFiscalPeriod(start: "2024-04-01", end: "2025-03-31"))
        #expect(isTwelveMonthFiscalPeriod(start: "2024-02-25", end: "2025-02-23"))
        #expect(!isTwelveMonthFiscalPeriod(start: "2024-04-01", end: "2024-12-31"))
        #expect(!isTwelveMonthFiscalPeriod(start: nil, end: "2025-03-31"))
        let docs: [[String: Any]] = [
            ["edinet_fy_end": "2025-03-31", "periodStart": "2024-04-01", "periodEnd": "2025-03-31"],
            ["edinet_fy_end": "2024-03-31", "periodStart": "2023-07-01", "periodEnd": "2024-03-31"],
        ]
        #expect(twelveMonthFiscalYearEnds(docs) == ["2025-03-31"])
    }
}
