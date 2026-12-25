import Testing

@testable import BlueTickerCore

@Suite("単体のみ提出＋IFRS参考値の会社の連結判定")
struct NonConsolidatedIfrsReferenceContextTests {
    @Test("IFRSタグが全部単体コンテキストなら連結ありとみなさず、単体フォールバックを許す")
    func ifrsReferenceOnlyFilerHasNoConsolidatedContexts() {
        let tags: XbrlTagElements = [
            "CashAndCashEquivalentsIFRS": ["CurrentYearInstant_NonConsolidatedMember": 45_778_000_000],
            "ProfitLossIFRS": ["CurrentYearDuration_NonConsolidatedMember": 25_382_000_000],
            "Assets": ["CurrentYearInstant_NonConsolidatedMember": 1],
        ]
        #expect(ContextHelpers.hasNonConsolidatedContexts(tags) == true)
        #expect(
            ContextHelpers.hasNonConsolidatedContexts(tags, ifrsReferenceFilerFallback: true) == false)
        // 既定（notes / breakdown）は従来どおり単体を入れない。
        #expect(fieldSetFromInstant(tags)["CashAndCashEquivalentsIFRS"]?.current ?? nil == nil)
        let fieldSet = fieldSetFromInstant(tags, ifrsReferenceFilerFallback: true)
        #expect(fieldSet["CashAndCashEquivalentsIFRS"]?.current == 45_778_000_000)
    }

    @Test("連結のIFRS数値factがあり単体コンテキストもあるときは従来どおり連結あり")
    func consolidatedIfrsFilerStillHasNonConsolidatedContexts() {
        let tags: XbrlTagElements = [
            "ProfitLossIFRS": ["CurrentYearDuration": 100],
            "Assets": ["CurrentYearInstant_NonConsolidatedMember": 1],
        ]
        #expect(ContextHelpers.hasNonConsolidatedContexts(tags, ifrsReferenceFilerFallback: true) == true)
    }
}
