import BlueTickerCore
import FluentKit
import Foundation

/// 地域別売上（geography 軸）の年次推移。格納済みの複数年を正規化して返す。
/// 地域の行が無い年（same_as / not_applicable）は年に出さない。全年が空なら `.absent`。
package func loadStoredGeographyWaterfall(
    code: String, years: Int, fiscalYear: String?, db: Database
) async throws -> BreakdownLoadResult {
    let code4 = String(code.prefix(4))
    guard !code4.isEmpty, code4.allSatisfy({ $0.isLetter || $0.isNumber }) else { return .absent }
    if fiscalYear == nil, years <= 0 { return .absent }
    // 直近の有報の地域別が省略・未取得か。年次推移は省略された年を落とすので、
    // 古い年の実データを最新のように見せないよう、最新期の状態を応答に載せる
    // （呼び出し側が別に問い合わせなくて済む。年と同じ候補行から出すので DB の追加読みは無い）。
    var (snapshots, latest) = try await loadServableBreakdownYearsWithLatest(
        code: code4, axis: breakdownAxisGeography, db: db)
    // 報告セグメントが地域別の書類は、地域別の開示が「セグメント情報に同じ」と省略される。
    // その年を、同じ書類のセグメント行から地域別に読み替えて年次推移に載せる（応答の年に `source: segment`）。
    var composedDocIDs: Set<String> = []
    if snapshots.isEmpty || latest == geographyLatestStatusSameAsSegment {
        let segmentYears = try await loadServableBreakdownYears(
            code: code4, axis: breakdownAxisSegment, db: db)
        let present = Set(snapshots.map(\.fyEnd))
        for year in segmentYears where !present.contains(year.fyEnd) {
            guard let payload = GeographyWaterfall.geographyPayload(fromGeographicSegments: year.payload)
            else { continue }
            snapshots.append((fyEnd: year.fyEnd, docID: year.docID, payload: payload))
            composedDocIDs.insert(year.docID)
        }
        snapshots.sort { $0.fyEnd > $1.fyEnd }
        // 直近の有報が読み替えられたなら、最新期の地域別は読める。
        if let newest = segmentYears.first, composedDocIDs.contains(newest.docID) {
            latest = nil
        }
    }
    let latestStatus = latest ?? geographyLatestStatusOk
    guard !snapshots.isEmpty else {
        return latestStatus == geographyLatestStatusOk
            ? .absent : .notApplicable(reason: latestStatus)
    }
    var object = GeographyWaterfall.jsonObject(
        code: code4, years: snapshots, fiscalYear: fiscalYear, limit: max(1, years))
    var returned = object["years"] as? [[String: Any]] ?? []
    guard !returned.isEmpty else {
        return latestStatus == geographyLatestStatusOk
            ? .absent : .notApplicable(reason: latestStatus)
    }
    if !composedDocIDs.isEmpty {
        returned = returned.map { year in
            var year = year
            if let docID = year["doc_id"] as? String, composedDocIDs.contains(docID) {
                year["source"] = "segment"
            }
            return year
        }
        object["years"] = returned
    }
    object["latest_status"] = latestStatus
    if fiscalYear == nil {
        let missing = try await loadGeographyMissingYears(
            code: code4, returned: returned, limit: max(1, years), db: db)
        if !missing.isEmpty { object[geographyWaterfallMissingYearsKey] = missing }
    }
    return .found(object)
}

/// 範囲の中で地域別を返せない年の連結売上高（財務取り込みの値）。抜けた年が無ければ財務は読まない。
private func loadGeographyMissingYears(
    code: String, returned: [[String: Any]], limit: Int, db: Database
) async throws -> [[String: Any]] {
    let covered = Set(returned.compactMap { $0["fiscal_year"] as? Int })
    guard let newest = covered.max(),
        (newest - limit + 1..<newest).contains(where: { !covered.contains($0) }),
        let row = try await CompanyFinancials.find(code, on: db),
        isServableCompanyFinancialsCacheVersion(row.cacheVersion)
    else { return [] }
    return GeographyWaterfall.missingYears(
        covered: covered, sales: row.response.salesByYear(), limit: limit)
}

/// 最新期の地域別が実データとして読める。
let geographyLatestStatusOk = "ok"
/// 最新期の地域別が「セグメント情報に同じ」として省略されている（`same_as: segment`）。404 の reason にも同じ値を使う。
let geographyLatestStatusSameAsSegment = "same_as_segment"
