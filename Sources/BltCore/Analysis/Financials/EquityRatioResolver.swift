// financials の `equity_ratio`（自己資本比率、％）。主要な経営指標等の推移の当期の開示値をそのまま読む。
// 計算し直さない（純資産 ÷ 総資産ではない）。定義は会社の開示どおり
// （日本基準＝（純資産 − 新株予約権 − 非支配株主持分）÷ 総資産、IFRS＝親会社所有者帰属持分比率。銀行は純資産ベース）。

import Foundation

enum EquityRatioResolver {
    /// 優先順。IFRS の `EquityToAssetRatioIFRSSummaryOfBusinessResults` は名前に反して 1 株当たり純資産なので入れない。
    static let tags = [
        "RatioOfOwnersEquityToGrossAssetsIFRSSummaryOfBusinessResults",
        "RatioOfOwnersEquityToGrossAssetsJMISSummaryOfBusinessResults",
        "EquityToAssetRatioUSGAAPSummaryOfBusinessResults",
        "EquityToAssetRatioSummaryOfBusinessResults",
    ]

    /// 連結（接尾辞なしの文脈）を先に、無い会社だけ提出会社（`_NonConsolidatedMember`）。
    static let contexts = ["CurrentYearInstant", "CurrentYearInstant_NonConsolidatedMember"]

    static func resolve(xbrlDir: URL) -> Double? {
        resolve(facts: XBRLUtils.collectAllNumericFacts(in: xbrlDir, nilAsZero: false))
    }

    static func resolve(facts: XbrlFactIndex) -> Double? {
        for context in contexts {
            for tag in tags {
                guard let fact = facts[tag]?[context], fact.unitRef == "pure" else { continue }
                // 比率（0.0515）→ ％（5.15）。浮動小数の誤差（5.1499999…）を丸める。
                return (fact.value * 100 * 1_000_000).rounded() / 1_000_000
            }
        }
        return nil
    }
}
