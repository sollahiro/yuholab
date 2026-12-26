import BlueTickerCore
import FluentKit
import Foundation

/// 報告セグメント（segment 軸）の年次推移。格納済みの複数年の書類を新しい順に並べ、
/// 同じ `segment_key`（XBRL の区分コード）の行を年をまたいで `series[]` にまとめる。
/// 年のつなぎ表は持たない。キーが変わった区分（再編・改名）は別の系列になり、系列は途切れる。
/// 区分の対応づけはしない（名前や金額の近さでは結ばない）。値は円そのもので丸めない。
package func loadStoredSegmentYears(
    code: String, years: Int, fiscalYear: String?, db: Database
) async throws -> BreakdownLoadResult {
    let code4 = String(code.prefix(4))
    guard !code4.isEmpty, code4.allSatisfy({ $0.isLetter || $0.isNumber }) else { return .absent }
    if fiscalYear == nil, years <= 0 { return .absent }
    let loaded = try await loadServableBreakdownYears(code: code4, axis: breakdownAxisSegment, db: db)
    var selected = loaded.sorted { $0.fyEnd > $1.fyEnd }
    if let fiscalYear {
        selected = selected.filter { GeographyWaterfall.matchesFiscalYear($0.fyEnd, query: fiscalYear) }
    } else if let newest = selected.first.flatMap({ GeographyWaterfall.fiscalYear(fyEnd: $0.fyEnd) }) {
        // 最新の年から数えて `years` 会計年度の範囲（途中が欠けた会社で古い年を飛び飛びに足さない）。
        let oldest = newest - max(1, years) + 1
        selected = selected.filter { (GeographyWaterfall.fiscalYear(fyEnd: $0.fyEnd) ?? 0) >= oldest }
    }
    guard !selected.isEmpty else { return .absent }

    let currency =
        (try? await loadStoredStatementYear(code: code4, docID: selected[0].docID, db: db))??.currency
        ?? AmountUnit.jpy

    var yearObjects: [[String: Any]] = []
    var seriesOrder: [String] = []
    var seriesLabel: [String: String] = [:]
    var seriesPoints: [String: [[String: Any]]] = [:]
    for year in selected {
        let object = year.payload.jsonObject()
        let rows: [[String: Any]] =
            (object["rows"] as? [[String: Any]])
            ?? (object["rows"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
        var entry: [String: Any] = ["fy_end": year.fyEnd, "doc_id": year.docID, "rows": rows]
        if let fy = GeographyWaterfall.fiscalYear(fyEnd: year.fyEnd) { entry["fiscal_year"] = fy }
        for key in [segmentSalesBasisKey, segmentStructureKey] {
            if let value = object[key] { entry[key] = value }
        }
        yearObjects.append(entry)
        for row in rows where (row["row_kind"] as? String) == "segment" {
            guard let key = row[breakdownRowSegmentKeyKey] as? String else { continue }
            var point: [String: Any] = ["fy_end": year.fyEnd, "doc_id": year.docID]
            if let fy = entry["fiscal_year"] { point["fiscal_year"] = fy }
            if let cell = row[segmentCellExternalSales] { point[segmentCellExternalSales] = cell }
            if let cell = row[segmentWaterfallMetricProfit] { point[segmentWaterfallMetricProfit] = cell }
            if seriesPoints[key] == nil {
                seriesOrder.append(key)
                // 新しい年から読むので、最初に出たラベルが最新。
                seriesLabel[key] = (row["label"] as? String) ?? key
            }
            seriesPoints[key, default: []].append(point)
        }
    }
    let series = seriesOrder.map { key -> [String: Any] in
        [
            "segment_key": key, "label": seriesLabel[key] ?? key,
            "points": seriesPoints[key] ?? [],
        ]
    }
    return .found([
        "code": code4,
        "axis": breakdownAxisSegment,
        "currency": currency,
        "unit": breakdownAmountUnit(axis: breakdownAxisSegment).rawValue,
        "years": yearObjects,
        "series": series,
    ])
}
