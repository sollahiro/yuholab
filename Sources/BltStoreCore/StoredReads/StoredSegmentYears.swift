import BlueTickerCore
import FluentKit
import Foundation

/// 報告セグメント（segment 軸）の年次推移。格納済みの複数年の書類を新しい順に読み、`SegmentYears` で
/// 同じ `segment_key`（XBRL の区分コード）の行を年をまたいで `series[]` にまとめる。
/// 年のつなぎ表は持たない。キーが変わった区分（再編・改名）は別の系列になり、系列は途切れる。
/// 区分の対応づけはしない（名前や金額の近さでは結ばない）。値は円そのもので丸めない。
package func loadStoredSegmentYears(
    code: String, years: Int, fiscalYear: String?, full: Bool, db: Database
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

    return .found(
        SegmentYears.jsonObject(code: code4, currency: currency, years: selected, full: full))
}
