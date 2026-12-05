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

    @Test func failClosedWhenRequiredCapitalDoesNotMatchBasis() {
        // 総所要自己資本額 ÷ RWA が基準の 8% からずれる（読み違い）は nil。
        let html = """
            <p>連結自己資本比率（国際統一基準） （単位：億円、％） ７．リスク・アセットの額 77,808 ８．連結総所要自己資本額 9,999</p>
            """
        #expect(rwa(html) == nil)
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
