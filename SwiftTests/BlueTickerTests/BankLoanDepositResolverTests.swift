import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct BankLoanDepositResolverTests {
    private func facts(_ values: [String: [String: Double]]) -> XbrlFactIndex {
        var index: XbrlFactIndex = [:]
        for (tag, contexts) in values {
            for (context, value) in contexts {
                index[tag, default: [:]][context] = XbrlFact(
                    tag: tag, contextRef: context, value: value, consolidation: "", unitRef: "JPY", decimals: nil)
            }
        }
        return index
    }

    @Test func depositsIncludeNegotiableCertificates() {
        let result = BankLoanDepositResolver.resolve(facts: facts([
            "LoansAndBillsDiscountedAssetsBNK": ["CurrentYearInstant": 133],
            "DepositsLiabilitiesBNK": ["CurrentYearInstant": 239],
            "NegotiableCertificatesOfDepositLiabilitiesBNK": ["CurrentYearInstant": 17],
        ]))
        #expect(result.loans == 133)
        #expect(result.deposits == 256)
    }

    @Test func japanPostBankUsesDepositsWithoutBankSuffix() {
        let result = BankLoanDepositResolver.resolve(facts: facts([
            "LoansAndBillsDiscountedAssetsBNK": ["CurrentYearInstant": 4],
            "DepositsLiabilities": ["CurrentYearInstant": 186],
        ]))
        #expect(result.deposits == 186)
    }

    @Test func consolidatedValuesAreNotMixedWithNonConsolidated() {
        let result = BankLoanDepositResolver.resolve(facts: facts([
            "LoansAndBillsDiscountedAssetsBNK": ["CurrentYearInstant": 10],
            "DepositsLiabilitiesBNK": ["CurrentYearInstant": 20],
            "NegotiableCertificatesOfDepositLiabilitiesBNK": ["CurrentYearInstant_NonConsolidatedMember": 5],
        ]))
        #expect(result.deposits == 20)
    }

    @Test func nonBankHasNoValues() {
        let result = BankLoanDepositResolver.resolve(facts: facts([:]))
        #expect(result.loans == nil)
        #expect(result.deposits == nil)
    }
}
