// 自己資本比率（主要な経営指標等の推移の当期の開示値）の L0。実書類の値は Spec/Oracle/RealXbrlEquityRatioTests。

import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct EquityRatioResolverTests {
    private func fact(_ tag: String, _ context: String, _ value: Double, unit: String = "pure") -> (String, [String: XbrlFact]) {
        (tag, [context: XbrlFact(tag: tag, contextRef: context, value: value, consolidation: "", unitRef: unit)])
    }

    private func index(_ facts: [(String, [String: XbrlFact])]) -> XbrlFactIndex {
        var out: XbrlFactIndex = [:]
        for (tag, byContext) in facts { out[tag, default: [:]].merge(byContext) { $1 } }
        return out
    }

    @Test func japaneseGaapConsolidatedIsPercent() {
        let facts = index([fact("EquityToAssetRatioSummaryOfBusinessResults", "CurrentYearInstant", 0.0515)])
        #expect(EquityRatioResolver.resolve(facts: facts) == 5.15)
    }

    @Test func ifrsUsesOwnersEquityRatioNotTheMislabeledPerShareTag() {
        // トヨタ S100Y8NY: IFRS の `EquityToAssetRatioIFRS…` は 1 株当たり純資産（3,062.82 円）。
        let facts = index([
            fact("EquityToAssetRatioIFRSSummaryOfBusinessResults", "CurrentYearInstant", 3062.82, unit: "JPYPerShares"),
            fact("RatioOfOwnersEquityToGrossAssetsIFRSSummaryOfBusinessResults", "CurrentYearInstant", 0.378),
            fact("EquityToAssetRatioSummaryOfBusinessResults", "CurrentYearInstant_NonConsolidatedMember", 0.748),
        ])
        #expect(EquityRatioResolver.resolve(facts: facts) == 37.8)
    }

    @Test func consolidatedBeatsNonConsolidatedAcrossTags() {
        let facts = index([
            fact("EquityToAssetRatioSummaryOfBusinessResults", "CurrentYearInstant_NonConsolidatedMember", 0.8761),
            fact("EquityToAssetRatioUSGAAPSummaryOfBusinessResults", "CurrentYearInstant", 0.521),
        ])
        #expect(EquityRatioResolver.resolve(facts: facts) == 52.1)
    }

    @Test func nonConsolidatedIsUsedOnlyWhenThereIsNoConsolidatedValue() {
        let facts = index([fact("EquityToAssetRatioSummaryOfBusinessResults", "CurrentYearInstant_NonConsolidatedMember", 0.4324)])
        #expect(EquityRatioResolver.resolve(facts: facts) == 43.24)
    }

    @Test func nonPureUnitAndPriorYearsAreIgnored() {
        let facts = index([
            fact("EquityToAssetRatioSummaryOfBusinessResults", "CurrentYearInstant", 1904.88, unit: "JPYPerShares"),
            fact("EquityToAssetRatioSummaryOfBusinessResults", "Prior1YearInstant", 0.4),
        ])
        #expect(EquityRatioResolver.resolve(facts: facts) == nil)
    }
}
