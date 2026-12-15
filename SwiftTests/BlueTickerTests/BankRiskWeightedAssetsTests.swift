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

    // MARK: - 規制比率（CET1 / 国内基準の連結自己資本比率）

    private func capital(_ html: String) -> BankRiskWeightedAssets.Capital? {
        BankRiskWeightedAssets.capital(plainText: BankRiskWeightedAssets.normalizedText(fromHTML: html))
    }

    @Test func cet1SingleColumnInternationalStandard() {
        // 三菱UFJ S100YJQO（国際統一基準・1 列）。
        let html = """
            <p>自己資本比率(国際統一基準) (単位：億円、％) 2026年3月31日 1． 連結総自己資本比率(4／7) 16.85 \
            2． 連結Tier1比率(5／7) 14.95 3． 連結普通株式等Tier1比率(6／7) 12.47 \
            4． 連結における総自己資本の額 202,736 5． 連結におけるTier1資本の額 179,840 \
            6． 連結における普通株式等Tier1資本の額 150,022 7． リスク・アセットの額 1,202,817 8． 連結総所要自己資本額 96,225</p>
            """
        let result = capital(html)
        #expect(result?.cet1Ratio == 12.47)
        #expect(result?.domesticCapitalRatio == nil)
        #expect(result?.riskWeightedAssets == Double(1_202_817 * 100_000_000))
    }

    @Test func cet1TakesCurrentYearOfTwoColumns() {
        // 三井住友FG S100YERK（前期・当期の 2 列。全角）。
        let html = """
            <p>自己資本比率（国際統一基準） (単位：億円、％) 2025年３月31日 2026年３月31日 １．連結総自己資本比率（４／７） 15.18 15.69 \
            ２．連結Tier1比率（５／７） 14.23 14.49 ３．連結普通株式等Tier1比率（６／７） 12.44 12.41 \
            ４．連結における総自己資本の額 141,441 158,659 ５．連結におけるTier1資本の額 132,588 146,559 \
            ６．連結における普通株式等Tier1資本の額 115,851 125,440 ７．リスク・アセットの額 931,171 1,010,782 \
            ８．連結総所要自己資本額 74,494 80,863</p>
            """
        #expect(capital(html)?.cet1Ratio == 12.41)
    }

    @Test func cet1WithFullWidthLatinLettersAndSameRatios() {
        // 千葉銀行 S100YDSE（「Ｔｉｅｒ１」が全角）。
        let html = """
            <p>自己資本比率（国際統一基準） （単位：億円、％） 2026年３月31日 １．連結総自己資本比率（４/７） 15.02 \
            ２．連結Ｔｉｅｒ１比率（５/７） 15.02 ３．連結普通株式等Ｔｉｅｒ１比率（６/７） 15.02 \
            ６．連結における普通株式等Ｔｉｅｒ１資本の額 11,687 ７．リスク・アセットの額 77,808 ８．連結総所要自己資本額 6,224</p>
            """
        #expect(capital(html)?.cet1Ratio == 15.02)
    }

    @Test func cet1WithDifferenceColumnAndPercentCells() {
        // みずほFG S100YF8Y（丸数字・％が別セル・右端が比較）。
        let html = """
            <p>自己資本比率(国際統一基準) 前連結会計年度 ( 2025年３月31日 ) 当連結会計年度 ( 2026年３月31日 ) 比較 金額(億円) 金額(億円) 金額(億円) \
            普通株式等Tier１資本の額 ① 95,062 106,505 11,442 リスク・アセットの額 ⑥ 791,656 809,253 17,596 \
            連結総自己資本比率(③／⑥) ⑦ 17.75 ％ 17.61 ％ △0.14 ％ 連結Tier１比率(③／⑥) ⑧ 15.65 ％ 15.73 ％ 0.08 ％ \
            連結普通株式等Tier１比率(①／⑥) ⑨ 13.23 ％ 13.16 ％ △0.07 ％ 連結総所要自己資本額 63,332 64,740 1,408</p>
            """
        #expect(capital(html)?.cet1Ratio == 13.16)
    }

    @Test func cet1IsNilWhenCapitalAmountContradictsRatio() {
        // 普通株式等 Tier1 資本の額 ÷ RWA と比率が合わない（読み違い）は nil。RWA は読める。
        let html = """
            <p>自己資本比率(国際統一基準) (単位：億円、％) 3． 連結普通株式等Tier1比率(6／7) 20.00 \
            6． 連結における普通株式等Tier1資本の額 150,022 7． リスク・アセットの額 1,202,817 8． 連結総所要自己資本額 96,225</p>
            """
        let result = capital(html)
        #expect(result?.cet1Ratio == nil)
        #expect(result?.riskWeightedAssets == Double(1_202_817 * 100_000_000))
    }

    @Test func domesticStandardTableGivesDomesticRatioAndNoCet1() {
        // めぶきFG S100YAVM（国内基準）。
        let html = """
            <p>自己資本比率(国内基準) （単位：億円、％） ２０２６年３月31日 １．連結自己資本比率 （２／３） 12.30 \
            ２．連結における自己資本の額 8,724 ３．リスク・アセットの額 70,889 ４．連結総所要自己資本額 2,835</p>
            """
        let result = capital(html)
        #expect(result?.domesticCapitalRatio == 12.30)
        #expect(result?.cet1Ratio == nil)
    }

    @Test func domesticRatioTakesConsolidatedNotStandalone() {
        // 楽天銀行 S100YGME。連結が先、単体が後。
        let html = """
            <p>自己資本比率(国内基準) (単位：百万円、％) 2026年３月31日 １．連結自己資本比率(２／３) 10.74 \
            ２．連結における自己資本の額 376,273 ３．リスク・アセットの額 3,503,366 ４．連結総所要自己資本額 140,134</p>
            <p>単体自己資本比率(国内基準) (単位：百万円、％) １．自己資本比率(２／３) 11.01 \
            ３．リスク・アセットの額 3,344,101 ４．単体総所要自己資本額 133,764</p>
            """
        #expect(capital(html)?.domesticCapitalRatio == 10.74)
    }

    @Test func domesticRatioWithUnitCellAndDifferenceColumn() {
        // 8381 S100YBU8（％が単位の列、右端が増減）。
        let html = """
            <p>自己資本比率(国内基準) 2025年3月31日 2026年3月31日 増減 １ 連結自己資本比率 (２／３) ％ 11.54 11.85 0.31 \
            ２ 連結における自己資本の額 百万円 371,304 378,651 7,347 ３ リスク・アセット等の額 百万円 3,217,084 3,192,816 △24,268 \
            ４ 連結総所要自己資本額 百万円 128,683 127,712 △971</p>
            """
        #expect(capital(html)?.domesticCapitalRatio == 11.85)
    }

    @Test func domesticRatioOfStandaloneOnlyBank() {
        // 豊和銀行 S100YF85（連結なし・2 列）。
        let html = """
            <p>自己資本比率(国内基準) (単位：億円、％) 2025年３月31日 2026年３月31日 １．自己資本比率(２／３) 10.67 8.36 \
            ２．単体における自己資本の額 354 288 ３．リスク・アセットの額 3,320 3,446 ４．単体総所要自己資本額 132 137</p>
            """
        #expect(capital(html)?.domesticCapitalRatio == 8.36)
    }

    @Test func domesticRatioWithPercentUnitInParentheses() {
        // 福島銀行 S100YCO6（「（２／３）（％）」と括弧が 2 つ）。
        let html = """
            <p>自己資本比率(国内基準) 2026年３月31日 金額（億円） １ 連結自己資本比率 （２／３）（％） 9.18 \
            ２ 連結における自己資本の額 318 ３ リスク・アセットの額 3,471 ４ 連結総所要自己資本額 138</p>
            <p>単体自己資本比率(国内基準) １ 自己資本比率 （２／３）（％） 8.77 ３ リスク・アセットの額 3,437 ４ 単体総所要自己資本額 137</p>
            """
        #expect(capital(html)?.domesticCapitalRatio == 9.18)
    }

    @Test func domesticRatioWithNestedParenthesesAndPercentCells() {
        // SBI新生銀行 S100YDBB（「(A) 連結自己資本比率 ((B)/(C))」、％が数値の後ろ、右端が増減）。
        let html = """
            <p>自己資本比率（国内基準） （単位：億円） 2025年３月31日 2026年３月31日 増減 \
            (A) 連結自己資本比率 ((B)/(C)) 9.33％ 9.68％ 0.35％ (B) 連結における自己資本の額 8,831 10,353 1,521 \
            (C) リスク・アセットの額 94,620 106,935 12,314 (D) 連結総所要自己資本額（注） 3,784 4,277 492</p>
            """
        #expect(capital(html)?.domesticCapitalRatio == 9.68)
    }
}
