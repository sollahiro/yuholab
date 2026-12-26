// 報告セグメントの年次推移の応答の形。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct SegmentYearsTests {
    private func payload(_ rows: [(key: String, label: String, sales: Double)]) -> BreakdownSnapshotPayload {
        let converted = rows.map { row -> BreakdownRowPayload in
            var payload = BreakdownRowPayload(
                labelRaw: row.label, label: row.label, amount: row.sales, profit: nil,
                rowKind: "segment")
            payload.segmentKey = row.key
            payload.externalSales = BreakdownMetricCellPayload(
                value: row.sales, basis: "xbrl_facts", source: "test")
            return payload
        }
        return BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 0, denominatorTag: "", rows: converted,
            sourceKind: "xbrl_facts", needsReview: false, warnings: [])
    }

    @Test func seriesHasOnePointPerYearWithNullForMissing() throws {
        let object = SegmentYears.jsonObject(
            code: "0000", currency: "JPY",
            years: [
                (fyEnd: "2026-03-31", docID: "B", payload: payload([("a", "A", 20)])),
                (fyEnd: "2025-03-31", docID: "A", payload: payload([("a", "旧A", 10), ("b", "B", 5)])),
            ])
        let series = try #require(object["series"] as? [[String: Any]])
        #expect(series.map { $0["label"] as? String } == ["A", "B"])
        let points = try #require(series[1]["points"] as? [[String: Any]])
        #expect(points.count == 2)
        #expect(points[0]["external_sales"] is NSNull)
        #expect((points[1]["external_sales"] as? NSNumber)?.intValue == 5)
        #expect(points[1]["profit"] is NSNull)
        #expect(points[1]["doc_id"] == nil)
        let years = try #require(object["years"] as? [[String: Any]])
        #expect(years[0]["doc_id"] as? String == "B")
        #expect(years[0]["rows"] == nil)
    }
}
