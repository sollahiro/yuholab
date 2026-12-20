import Foundation
import Testing

@testable import BlueTickerCore

/// 報告セグメントが地域別の書類を、地域別の年次推移（`waterfall/geography`）に読み替える。
@Suite struct GeographicSegmentWaterfallTests {
    private func segmentRow(
        _ label: String, sales: Double?, basis: String? = breakdownSegmentBasisGeographic
    ) -> BreakdownRowPayload {
        var row = BreakdownRowPayload(
            labelRaw: label, label: label, amount: sales ?? 0, profit: nil, rowKind: "segment")
        row.segmentBasis = basis
        row.segmentKey = "E1:ext:\(label)"
        if let sales {
            row.externalSales = BreakdownMetricCellPayload(
                value: sales, basis: breakdownSourceXbrlFacts, source: "Sales", decimals: -6)
        }
        return row
    }

    private func payload(_ rows: [BreakdownRowPayload]) -> BreakdownSnapshotPayload {
        BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 0, denominatorTag: "Sales", rows: rows,
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
    }

    @Test func geographicSegmentsBecomeGeographyRowsOfExternalSales() throws {
        let converted = try #require(
            GeographyWaterfall.geographyPayload(
                fromGeographicSegments: payload([
                    segmentRow("日本", sales: 700), segmentRow("米国", sales: 200),
                    segmentRow("欧州", sales: 100),
                ])))
        #expect(converted.axis == breakdownAxisGeography)
        #expect(converted.rows.map(\.label) == ["日本", "米国", "欧州"])
        #expect(converted.rows.map(\.amount) == [700, 200, 100])
        #expect(converted.denominator == 1000)
    }

    @Test func businessSegmentsAndSingleRowsAreNotConverted() {
        #expect(
            GeographyWaterfall.geographyPayload(
                fromGeographicSegments: payload([
                    segmentRow("日本", sales: 700), segmentRow("自動車", sales: 300, basis: "business"),
                ])) == nil)
        #expect(
            GeographyWaterfall.geographyPayload(
                fromGeographicSegments: payload([segmentRow("日本", sales: 700)])) == nil)
        #expect(
            GeographyWaterfall.geographyPayload(
                fromGeographicSegments: payload([
                    segmentRow("日本", sales: 700), segmentRow("米国", sales: nil),
                ])) == nil)
    }

    @Test func convertedYearsJoinTheGeographyWaterfall() throws {
        func year(_ fy: String, _ doc: String, jp: Double, us: Double)
            -> (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)
        {
            let converted = GeographyWaterfall.geographyPayload(
                fromGeographicSegments: payload([segmentRow("日本", sales: jp), segmentRow("米国", sales: us)]))!
            return (fy, doc, converted)
        }
        let object = GeographyWaterfall.jsonObject(
            code: "9999",
            years: [year("2026-03-31", "D2", jp: 80, us: 20), year("2025-03-31", "D1", jp: 70, us: 30)])
        let years = try #require(object["years"] as? [[String: Any]])
        #expect(years.map { $0["fiscal_year"] as? Int } == [2026, 2025])
        // 同じ切り方の隣り合う年は1つの塊で、線を切らない。
        #expect(years.allSatisfy { $0["comparable_group"] as? Int == 0 })
        #expect(years[0][segmentWaterfallLineCutKey] as? Bool == false)
    }

    @Test func adjacentYearsAreLinkedByGeoTagCountriesNotNames() throws {
        let newer = try #require(
            GeographicSegmentYears.rows(
                fromGeographicSegments: payload([
                    segmentRow("日本", sales: 500), segmentRow("米国", sales: 300), segmentRow("欧州", sales: 200),
                ])))
        let older = try #require(
            GeographicSegmentYears.rows(
                fromGeographicSegments: payload([
                    segmentRow("日本", sales: 450), segmentRow("北米", sales: 350), segmentRow("欧州", sales: 200),
                ])))
        let links = GeographicSegmentYears.links(older: older, newer: newer)
        func kind(_ from: String, _ to: String) -> String? {
            links.first { $0["from"] as? String == from && $0["to"] as? String == to }?["kind"] as? String
        }
        #expect(kind("日本", "日本") == "same")
        #expect(kind("欧州", "欧州") == "same")
        // 北米（米国・カナダ・メキシコ）と米国は国の集合が重なるので、名前が違ってもつなぐ（枝分かれ）。
        #expect(kind("北米", "米国") == "overlap")
        #expect(kind("日本", "米国") == nil)
    }
}
