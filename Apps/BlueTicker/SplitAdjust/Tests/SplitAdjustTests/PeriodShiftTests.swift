import Testing

@testable import SplitAdjust

private let history: [(yearsAgo: Int, eps: Double?, issuedShares: Double?)] = [
    (0, 61.73, 10_000_000), (1, 50.0, 10_000_000), (2, 40.0, 10_000_000), (3, 30.0, 10_000_000), (4, 20.0, 10_000_000),
]

@Test func shiftOneWhenHistoryIsNewerThanFinancials() {
    // 財務の最新（index 0）は推移表の years_ago 1 に当たる。純利益 = EPS × 1,000万株。
    let net: [Int: Double] = [0: 500_000_000, 1: 400_000_000, 2: 300_000_000, 3: 200_000_000]
    #expect(PeriodMatch.shift(history: history, netProfitByIndex: net) == 1)
}

@Test func noShiftWhenNothingMatches() {
    let net: [Int: Double] = [0: 5_000_000, 1: 4_000_000, 2: 3_000_000, 3: 2_000_000]
    #expect(PeriodMatch.shift(history: history, netProfitByIndex: net) == nil)
}

@Test func tooFewYearsGivesNil() {
    #expect(PeriodMatch.shift(history: history, netProfitByIndex: [0: 500_000_000]) == nil)
}
