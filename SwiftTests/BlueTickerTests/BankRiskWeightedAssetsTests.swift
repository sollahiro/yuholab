// 銀行 RWA（MD&A 自己資本比率表）の L0: 実有報の平文を縮めた入力で、単位・基準・連結優先・検算を固定する。
// 実書類は Spec/Oracle/RealXbrlBankRiskWeightedAssetsTests。

import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct BankRiskWeightedAssetsTests {
    private func rwa(_ html: String) -> Double? {
        BankRiskWeightedAssets.resolve(plainText: BankRiskWeightedAssets.normalizedText(fromHTML: html))
    }

    @Test func internationalStandardConsolidatedInOkuYen() {
        // 千葉銀行 S100YDSE（全角数字・単位は億円）。連結が先、単体が後。
        let html = """
            <p>連結自己資本比率（国際統一基準） （単位：億円、％） 2026年３月31日 １．連結総自己資本比率（４/７） 15.02 \
            ４．連結における総自己資本の額 11,687 ７．リスク・アセットの額 77,808 ８．連結総所要自己資本額 6,224</p>
            <p>単体自己資本比率（国際統一基準） （単位：億円、％） 2026年３月31日 ７．リスク・アセットの額 76,395 ８．単体総所要自己資本額 6,111</p>
            """
        #expect(rwa(html) == Double(77_808 * 100_000_000))
    }

    @Test func domesticStandardInMillionYenTakesConsolidated() {
        // 楽天銀行 S100YGME。国内基準は 4%、単位は百万円。
        let html = """
            <p>連結自己資本比率(国内基準) (単位：百万円、％) 2026年３月31日 １．連結自己資本比率(２／３) 10.74 \
            ２．連結における自己資本の額 376,273 ３．リスク・アセットの額 3,503,366 ４．連結総所要自己資本額 140,134</p>
            <p>単体自己資本比率(国内基準) (単位：百万円、％) ３．リスク・アセットの額 3,400,000 ４．単体総所要自己資本額 136,000</p>
            """
        #expect(rwa(html) == Double(3_503_366 * 1_000_000))
    }

    @Test func nonConsolidatedOnlyTwoColumnsTakesCurrentYear() {
        // 豊和銀行 S100YF85。連結なし、前期・当期の 2 列。右端が当期。
        let html = """
            <p>単体自己資本比率(国内基準) (単位：億円、％) 2025年３月31日 2026年３月31日 １．自己資本比率(２／３) 10.67 8.36 \
            ２．単体における自己資本の額 354 288 ３．リスク・アセットの額 3,320 3,446 ４．単体総所要自己資本額 132 137</p>
            """
        #expect(rwa(html) == Double(3_446 * 100_000_000))
    }

    @Test func labelWithTrailingEtc() {
        // ゆうちょ銀行 S100Y9G1 は「リスク・アセット等の額」。
        let html = """
            <p>連結自己資本比率(国内基準) (単位：億円、％) １．連結自己資本比率(２／３) 20.00 \
            ３．リスク・アセット等の額 50,000 ４．連結総所要自己資本額 2,000</p>
            """
        #expect(rwa(html) == Double(50_000 * 100_000_000))
    }

    @Test func failClosedWhenRequiredCapitalDoesNotMatchEightOrFourPercent() {
        // 総所要自己資本額 ÷ RWA が 8% でも 4% でもない（読み違い）は nil。
        let html = """
            <p>連結自己資本比率（国際統一基準） （単位：億円、％） ７．リスク・アセットの額 77,808 ８．連結総所要自己資本額 9,999</p>
            """
        #expect(rwa(html) == nil)
    }

    @Test func domesticStandardBanksThatShowEightPercentAreAccepted() {
        // りそな S100YDP3 / FFG S100YFNB: 国内基準でも総所要自己資本額は RWA × 8%。
        let html = """
            <p>連結自己資本比率(国内基準) (単位：億円、％) ３．リスク・アセットの額 187,569 ４．連結総所要自己資本額 15,005</p>
            """
        #expect(rwa(html) == Double(187_569 * 100_000_000))
    }

    @Test func nilWhenNoCapitalAdequacyTable() {
        #expect(rwa("<p>自己資本比率は健全です。</p>") == nil)
    }

    @Test func roraFormulaUsesMillionYenNetProfitOverRwaInYen() {
        let value = IndividualAnalyzer.rora(
            netProfitMillion: 1_000_000, riskWeightedAssetsYen: 100_000_000_000_000)
        #expect(value == 1.0)
        #expect(IndividualAnalyzer.rora(netProfitMillion: nil, riskWeightedAssetsYen: 1e12) == nil)
        #expect(IndividualAnalyzer.rora(netProfitMillion: 1, riskWeightedAssetsYen: nil) == nil)
        #expect(IndividualAnalyzer.rora(netProfitMillion: 1, riskWeightedAssetsYen: 0) == nil)
    }
}

extension BankRiskWeightedAssetsTests {
    @Test func itemNumbersWithoutPeriodAndNoMiddleDotLabel() {
        // 十六FG S100YA32 型: 項目番号が「３」「４」（ピリオド無し）。2 列。
        let html = """
            <p>連結自己資本比率(国内基準) (単位：億円、％) 2025年３月31日 2026年３月31日 １ 連結自己資本比率 (２/３) 11.23 11.53 \
            ２ 連結における自己資本の額 3,616 3,782 ３ リスク・アセットの額 32,185 32,793 ４ 連結総所要自己資本額 1,287 1,311</p>
            """
        #expect(rwa(html) == Double(32_793 * 100_000_000))
        // 「リスクアセット」（中黒なし）の表記。
        let html2 = """
            <p>連結自己資本比率（国内基準） （単位：億円、％） ３．リスクアセットの額 10,216 ４．連結総所要自己資本額 408</p>
            """
        #expect(rwa(html2) == Double(10_216 * 100_000_000))
    }

    @Test func unitInRowAndDifferenceColumn() {
        // 山陰合同（8381）S100YBU8 型: 単位は行の中の「百万円」、右端は「増減」。当期はその 1 つ手前。
        let html = """
            <p>連結自己資本比率(国内基準) 2025年3月31日 2026年3月31日 増減 １ 連結自己資本比率 (２／３) ％ 11.54 11.85 0.31 \
            ２ 連結における自己資本の額 百万円 371,304 378,651 7,347 ３ リスク・アセット等の額 百万円 3,217,084 3,192,816 △24,268 \
            ４ 連結総所要自己資本額 百万円 128,683 127,712 △971</p>
            """
        #expect(rwa(html) == Double(3_192_816 * 1_000_000))
    }

    @Test func unitInColumnHeaderWithoutParenthesizedUnit() {
        // 「金額（億円）」だけで「(単位：…)」が無い見出し。
        let html = """
            <p>連結自己資本比率(国内基準) 2026年３月31日 金額（億円） １ 連結自己資本比率 （２／３）（％） 9.18 \
            ２ 連結における自己資本の額 318 ３ リスク・アセットの額 3,471 ４ 連結総所要自己資本額 138</p>
            """
        #expect(rwa(html) == Double(3_471 * 100_000_000))
    }

    @Test func circledItemNumberAndCreditRiskSubRow() {
        // みずほ（8411）S100YF8Y 型: ラベルと金額の間に丸数字の項目番号「⑥」、右端は「比較」、
        // 直後に内訳の「信用リスク・アセットの額」。合計の当期を読み、内訳は拾わない。
        let html = """
            <p>連結自己資本比率（国際統一基準） 前連結会計年度 当連結会計年度 比較 金額（億円） \
            連結総自己資本比率（⑤／⑥） ⑦ 17.75% 17.61% △0.14% 連結における総自己資本の額 ⑤ 127,551 142,550 14,999 \
            リスク・アセットの額 ⑥ 718,444 809,253 90,809 信用リスク・アセットの額 641,810 713,664 71,854 \
            マーケット・リスク相当額に係る額 29,988 41,701 11,713 オペレーショナル・リスク相当額に係る額 46,644 53,886 7,241 \
            連結総所要自己資本額 57,475 64,740 7,264</p>
            """
        #expect(rwa(html) == Double(809_253 * 100_000_000))
    }
}
