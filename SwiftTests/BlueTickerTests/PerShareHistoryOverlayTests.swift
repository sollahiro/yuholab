import Foundation
import Testing

@testable import BlueTickerCore

// 過年度の EPS・BPS を最新有報の推移表へ揃える（CCIグループ 7381 の 10 分割。25/03 だけ遡及修正された有報）。

@Suite struct PerShareHistoryOverlayTests {
    /// 7381 の S100YAOX（2026-03 期）の推移表。25/03 だけ分割後、24/03 以前は会社が修正していない。
    private let history: [PerShareHistoryPoint] = [
        PerShareHistoryPoint(yearsAgo: 0, eps: 55.98, dilutedEps: 55.96, bps: 1095.51, issuedShares: 229_085_000),
        PerShareHistoryPoint(yearsAgo: 1, eps: 35.5, dilutedEps: 35.48, bps: 933.85, issuedShares: 23_408_000),
        PerShareHistoryPoint(yearsAgo: 2, eps: 378.34, dilutedEps: 378.23, bps: 10533.34, issuedShares: 25_208_000),
        PerShareHistoryPoint(yearsAgo: 3, eps: 336.06, dilutedEps: 336.05, bps: 9149.42, issuedShares: 26_908_000),
        PerShareHistoryPoint(yearsAgo: 4, eps: 340.64, dilutedEps: nil, bps: 9576.53, issuedShares: 27_908_000),
    ]

    private func entry(_ fyEnd: String, eps: Double?, bps: Double?, history: [PerShareHistoryPoint]? = nil)
        -> YearEntry
    {
        var raw = RawData()
        raw.eps = eps
        raw.bps = bps
        raw.shOutFY = 1
        return YearEntry(
            fyEnd: fyEnd, financialPeriod: fyEnd, rawData: raw, calculatedData: CalculatedData(),
            perShareHistory: history)
    }

    @Test func matchesByYearsBeforeTheLatestFiscalYear() {
        #expect(perShareHistoryPoint(history, latestFyEnd: "2026-03-31", fyEnd: "2025-03-31")?.eps == 35.5)
        #expect(perShareHistoryPoint(history, latestFyEnd: "2026-03-31", fyEnd: "2022-03-31")?.eps == 340.64)
        // 最新年度自身・推移表の外・決算月が違う年度は当てない
        #expect(perShareHistoryPoint(history, latestFyEnd: "2026-03-31", fyEnd: "2026-03-31") == nil)
        #expect(perShareHistoryPoint(history, latestFyEnd: "2026-03-31", fyEnd: "2021-03-31") == nil)
        #expect(perShareHistoryPoint(history, latestFyEnd: "2026-03-31", fyEnd: "2025-12-31") == nil)
    }

    @Test func replacesPriorYearsWithTheLatestFilingsHistory() {
        var entries = [
            entry("2026-03-31", eps: 55.98, bps: 1095.51, history: history),
            entry("2025-03-31", eps: 355.05, bps: 9338.59),
            entry("2024-03-31", eps: 378.34, bps: 10533.34),
            entry("2021-03-31", eps: 111, bps: 222),
        ]
        applyPerShareHistory(to: &entries)
        #expect(entries.map(\.rawData.eps) == [55.98, 35.5, 378.34, 111])
        #expect(entries.map(\.rawData.bps) == [1095.51, 933.85, 10533.34, 222])
        // 発行済株式数は各年度の有報の正確な値のまま（推移表は千株単位に丸められている）
        #expect(entries.allSatisfy { $0.rawData.shOutFY == 1 })
    }

    @Test func keepsTheOwnValueWhereTheHistoryHasNone() {
        var entries = [
            entry("2026-03-31", eps: 55.98, bps: 1095.51, history: history),
            entry("2022-03-31", eps: 340.0, bps: nil),
        ]
        var sparse = history
        sparse[4] = PerShareHistoryPoint(yearsAgo: 4, eps: nil, dilutedEps: nil, bps: nil, issuedShares: nil)
        entries[0].perShareHistory = sparse
        applyPerShareHistory(to: &entries)
        #expect(entries[1].rawData.eps == 340.0)
        #expect(entries[1].rawData.bps == nil)
    }

    @Test func doesNothingWithoutAHistory() {
        var entries = [entry("2026-03-31", eps: 1, bps: 2), entry("2025-03-31", eps: 3, bps: 4)]
        applyPerShareHistory(to: &entries)
        #expect(entries.map(\.rawData.eps) == [1, 3])
    }

    @Test func appliesToStoredYearsWhenNewYearsAreAppended() {
        var years = [
            FinancialsYear(entry("2026-03-31", eps: 55.98, bps: 1095.51)),
            FinancialsYear(entry("2025-03-31", eps: 355.05, bps: 9338.59)),
        ]
        applyPerShareHistory(history, latestFyEnd: "2026-03-31", to: &years)
        #expect(years.map(\.eps) == [55.98, 35.5])
        #expect(years.map(\.bps) == [1095.51, 933.85])
    }
}
