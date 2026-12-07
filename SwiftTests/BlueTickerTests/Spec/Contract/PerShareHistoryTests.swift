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
        "NetAssetsPerShareSummaryOfBusinessResults": [
            "CurrentYearInstant": 12153.85, "Prior1YearInstant": 10458.15, "Prior2YearInstant": 10244.37,
            "Prior3YearInstant": 9025.41, "Prior4YearInstant": 8742.59,
            "CurrentYearInstant_NonConsolidatedMember": 4927.34,
        ],
        "ContinuingOperationsBasicEarningsLossPerShareIFRS": [
            "CurrentYearDuration": 100.0, "Prior1YearDuration": 90.0,
        ],
        "DiscontinuedOperationsBasicEarningsLossPerShareIFRS": ["CurrentYearDuration": -5.0],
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
        #expect(history.map(\.bps) == [12153.85, 10458.15, 10244.37, 9025.41, 8742.59])
    }

    @Test func continuingAndDiscontinuedOnlyForCurrentAndPriorYear() throws {
        let history = try #require(PerShareExtractor.history(tagElements: el))
        #expect(history.map(\.continuingEps) == [100.0, 90.0, nil, nil, nil])
        #expect(history.map(\.discontinuedEps) == [-5.0, nil, nil, nil, nil])
        #expect(history.map(\.continuingDilutedEps) == [nil, nil, nil, nil, nil])
    }

    @Test func ifrsBpsOverridesWhenGiven() throws {
        let history = try #require(PerShareExtractor.history(tagElements: el, ifrsBps: [0: 1.0, 1: 2.0]))
        #expect(history.map(\.bps) == [1.0, 2.0, nil, nil, nil])
    }

    @Test func noSummaryTagsGivesNil() {
        #expect(PerShareExtractor.history(tagElements: [:]) == nil)
    }
}
