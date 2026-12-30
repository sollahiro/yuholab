// financials の `loans`（貸出金）と `deposits`（預金と譲渡性預金の合計）。銀行だけ。連結貸借対照表の期末の値を読む。

import Foundation

enum BankLoanDepositResolver {
    static let loansTag = "LoansAndBillsDiscountedAssetsBNK"
    /// 預金。ゆうちょ銀行は貯金を `DepositsLiabilities`（BNK なし）で載せる。
    static let depositTags = ["DepositsLiabilitiesBNK", "DepositsLiabilities"]
    static let certificatesTag = "NegotiableCertificatesOfDepositLiabilitiesBNK"

    /// 連結（接尾辞なしの文脈）を先に、無い会社だけ提出会社（`_NonConsolidatedMember`）。
    static let contexts = ["CurrentYearInstant", "CurrentYearInstant_NonConsolidatedMember"]

    /// 円。読めない項目は nil。
    static func resolve(xbrlDir: URL) -> (loans: Double?, deposits: Double?) {
        resolve(facts: XBRLUtils.collectAllNumericFacts(in: xbrlDir, nilAsZero: false))
    }

    static func resolve(facts: XbrlFactIndex) -> (loans: Double?, deposits: Double?) {
        // 貸出金と預金は同じ文脈（連結か単体か）から読み、混ぜない。
        for context in contexts {
            let loans = facts[loansTag]?[context]?.value
            let deposits = depositTags.lazy.compactMap { facts[$0]?[context]?.value }.first
            guard loans != nil || deposits != nil else { continue }
            let certificates = facts[certificatesTag]?[context]?.value ?? 0
            return (loans, deposits.map { $0 + certificates })
        }
        return (nil, nil)
    }
}
