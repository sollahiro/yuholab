// 報告セグメント（segment 軸）の年次推移の応答を組む。事業ごとの `series[]` が本体で、
// 年度ごとの書類番号と区分の切り方は `years[]` に 1 回だけ載せる。年のつなぎはしない
// （`segment_key` が同じ行だけを 1 系列にする）。

import Foundation

public enum SegmentYears {
    /// `years` は新しい順。`full` は、年ごとの書類の行（`get-breakdown?axis=segment` と同じ形）も返す。
    public static func jsonObject(
        code: String,
        currency: String,
        years: [(fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)],
        full: Bool = false
    ) -> [String: Any] {
        var yearObjects: [[String: Any]] = []
        var order: [String] = []
        var labels: [String: String] = [:]
        // segment_key → years の添字 → その年の行
        var rowsByKey: [String: [Int: BreakdownRowPayload]] = [:]
        for (index, year) in years.enumerated() {
            var entry: [String: Any] = ["fy_end": year.fyEnd, "doc_id": year.docID]
            if let fy = GeographyWaterfall.fiscalYear(fyEnd: year.fyEnd) { entry["fiscal_year"] = fy }
            if let value = year.payload.salesBasis { entry[segmentSalesBasisKey] = value }
            if let value = year.payload.segmentStructure { entry[segmentStructureKey] = value }
            if full {
                let object = year.payload.jsonObject()
                entry["rows"] =
                    (object["rows"] as? [[String: Any]])
                    ?? (object["rows"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            }
            yearObjects.append(entry)
            for row in year.payload.rows where row.rowKind == "segment" {
                guard let key = row.segmentKey else { continue }
                if rowsByKey[key] == nil {
                    order.append(key)
                    // 新しい年から読むので、最初に出たラベルが最新。
                    labels[key] = row.label
                }
                rowsByKey[key, default: [:]][index] = row
            }
        }

        func amount(_ cell: BreakdownMetricCellPayload?) -> Any {
            guard let value = cell?.value else { return NSNull() }
            return breakdownJSONAmount(value)
        }
        let series = order.map { key -> [String: Any] in
            let points = yearObjects.indices.map { index -> [String: Any] in
                let row = rowsByKey[key]?[index]
                var point: [String: Any] = [
                    "fy_end": years[index].fyEnd,
                    segmentCellExternalSales: amount(row?.externalSales),
                    segmentCellPriorYearExternalSales: amount(row?.priorYearExternalSales),
                    segmentWaterfallMetricProfit: amount(row?.profitCell),
                ]
                if let fy = yearObjects[index]["fiscal_year"] { point["fiscal_year"] = fy }
                return point
            }
            return ["segment_key": key, "label": labels[key] ?? key, "points": points]
        }
        return [
            "code": code,
            "axis": breakdownAxisSegment,
            "currency": currency,
            "unit": breakdownAmountUnit(axis: breakdownAxisSegment).rawValue,
            "years": yearObjects,
            "series": series,
        ]
    }
}
