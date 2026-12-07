// 主要な経営指標等の推移（直近5期）の EPS・潜在株式調整後EPS・発行済株式総数の抽出。
// 東京きらぼしFG（7173）S100YBHI の実 XBRL（2026-12-07 取得）の値で期待値を固定する。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct PerShareHistoryTests {
    private let el: XbrlTagElements = [
        "BasicEarningsLossPerShareSummaryOfBusinessResults": [
            "CurrentYearDuration": 1379.11, "Prior1YearDuration": 1027.69, "Prior2YearDuration": 839.60,
            "Prior3YearDuration": 693.00, "Prior4YearDuration": 591.20,
            // 提出会社の推移表（連結ではない）
            "CurrentYearDuration_NonConsolidatedMember": 175.17,
        ],
        "DilutedEarningsPerShareSummaryOfBusinessResults": [
            "CurrentYearDuration": 1025.98, "Prior1YearDuration": 692.41, "Prior2YearDuration": 579.38,
            "Prior3YearDuration": 390.08, "Prior4YearDuration": 296.72,
        ],
        "TotalNumberOfIssuedSharesSummaryOfBusinessResults": [
            "CurrentYearInstant_NonConsolidatedMember": 30_650_000, "Prior1YearInstant_NonConsolidatedMember": 30_650_000,
            "Prior2YearInstant_NonConsolidatedMember": 30_650_000, "Prior3YearInstant_NonConsolidatedMember": 30_650_000,
            "Prior4YearInstant_NonConsolidatedMember": 30_650_000,
            // 優先株式など他クラスの文脈は使わない
            "CurrentYearInstant_FirstSeriesClassIPreferredSharesMember": 750_000,
        ],
    ]

    @Test func fiveYearsOfEpsDilutedEpsAndIssuedShares() throws {
        let history = try #require(PerShareExtractor.history(tagElements: el))
        #expect(history.map(\.yearsAgo) == [0, 1, 2, 3, 4])
        #expect(history.map(\.eps) == [1379.11, 1027.69, 839.60, 693.00, 591.20])
        #expect(history.map(\.dilutedEps) == [1025.98, 692.41, 579.38, 390.08, 296.72])
        #expect(history.map(\.issuedShares) == Array(repeating: 30_650_000, count: 5))
    }

    @Test func noSummaryTagsGivesNil() {
        #expect(PerShareExtractor.history(tagElements: [:]) == nil)
    }
}
