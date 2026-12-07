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
        #expect(history.map(\.bps) == [1.0, 2.0, 10244.37, 9025.41, 8742.59])
    }

    @Test func noSummaryTagsGivesNil() {
        #expect(PerShareExtractor.history(tagElements: [:]) == nil)
    }

    /// IFRS は本表タグ（当期・前期の2期分）と Summary タグ（5期分）があり、期ごとに値のあるタグを使う。
    /// ソニーグループ 6758（S100YE2C）の実 XBRL の値。
    @Test func ifrsFallsBackToSummaryTagForOlderYears() throws {
        let ifrs: XbrlTagElements = [
            "BasicEarningsLossPerShareIFRS": ["CurrentYearDuration": -54.70, "Prior1YearDuration": 188.71],
            "BasicEarningsLossPerShareIFRSSummaryOfBusinessResults": [
                "CurrentYearDuration": -54.70, "Prior1YearDuration": 188.71, "Prior2YearDuration": 157.66,
                "Prior3YearDuration": 162.71, "Prior4YearDuration": 142.37,
            ],
            "DilutedEarningsLossPerShareIFRSSummaryOfBusinessResults": [
                "CurrentYearDuration": -54.36, "Prior1YearDuration": 187.92, "Prior2YearDuration": 157.14,
                "Prior3YearDuration": 161.97, "Prior4YearDuration": 141.03,
            ],
        ]
        let history = try #require(PerShareExtractor.history(tagElements: ifrs))
        #expect(history.map(\.eps) == [-54.70, 188.71, 157.66, 162.71, 142.37])
        #expect(history.map(\.dilutedEps) == [-54.36, 187.92, 157.14, 161.97, 141.03])
    }

    /// 連結を作らない会社は全期が提出会社の文脈。連結を作り始めた会社は古い期だけ提出会社の文脈。
    /// 東邦レマック 7422（S100XRD8）・AZプランニング 3490（S100VU4O）の実 XBRL の値。
    @Test func nonConsolidatedContextFillsPeriodsWithoutConsolidatedValue() throws {
        let el: XbrlTagElements = [
            "BasicEarningsLossPerShareSummaryOfBusinessResults": [
                "CurrentYearDuration": 383.89, "Prior1YearDuration": 567.37,
                "CurrentYearDuration_NonConsolidatedMember": 389.24, "Prior1YearDuration_NonConsolidatedMember": 542.25,
                "Prior2YearDuration_NonConsolidatedMember": 515.35, "Prior3YearDuration_NonConsolidatedMember": -553.41,
                "Prior4YearDuration_NonConsolidatedMember": 10.92,
            ]
        ]
        let history = try #require(PerShareExtractor.history(tagElements: el))
        // 連結があればそちらを優先し、無い期だけ提出会社の値
        #expect(history.map(\.eps) == [383.89, 567.37, 515.35, -553.41, 10.92])
        let single: XbrlTagElements = [
            "BasicEarningsLossPerShareSummaryOfBusinessResults": [
                "CurrentYearDuration_NonConsolidatedMember": 3.44, "Prior1YearDuration_NonConsolidatedMember": 24.44,
            ]
        ]
        let singleHistory = try #require(PerShareExtractor.history(tagElements: single))
        #expect(singleHistory.map(\.yearsAgo) == [0, 1])
        #expect(singleHistory.map(\.eps) == [3.44, 24.44])
    }

    /// IFRS の誤称タグは新しい期だけ（IFRS 移行前の期は日本基準の純資産額）。スズキ 7269（S100W4MT）。
    @Test func bpsFallsBackToJapaneseGaapForOlderPeriods() throws {
        let el: XbrlTagElements = [
            "NetAssetsPerShareSummaryOfBusinessResults": ["Prior3YearInstant": 1000.0, "Prior4YearInstant": 900.0],
            "BasicEarningsLossPerShareSummaryOfBusinessResults": ["CurrentYearDuration": 1.0],
        ]
        let history = try #require(PerShareExtractor.history(tagElements: el, ifrsBps: [0: 1539.78, 1: 1409.83, 2: 1180.06]))
        #expect(history.map(\.bps) == [1539.78, 1409.83, 1180.06, 1000.0, 900.0])
    }
}
