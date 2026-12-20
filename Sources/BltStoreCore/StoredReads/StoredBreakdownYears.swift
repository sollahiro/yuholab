import BlueTickerCore
import FluentKit
import Foundation
import Logging

/// 決算期ごとに 1 書類の、公開面に出せる内訳スナップショット（新しい順）。axis ごとの read 床を使う。
package func loadServableBreakdownYears(
    code: String, axis: String, db: Database
) async throws -> [(fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)] {
    try await loadServableBreakdownYearsWithLatest(code: code, axis: axis, db: db).years
}

/// `loadServableBreakdownYears` と同じ年の並びに、直近の有報の状態（`breakdown` を doc_id 無しで引いたときの結果）を添える。
/// 同じ候補行・書類照会を使い回すので、状態のための追加の DB 読みは無い。
/// `latest` は、実データなら nil、省略（`not_applicable_reason`）ならその reason、行が無い・公開できないなら `unavailable`。
package func loadServableBreakdownYearsWithLatest(
    code: String, axis: String, db: Database
) async throws -> (
    years: [(fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)],
    latest: String?
) {
    let candidates = try await CompanyBreakdown.query(on: db)
        .filter(\.$code == code)
        .filter(\.$axis == axis)
        .sort(\.$submitDateTime, .ascending)
        .all()
    let companyDocIDs = try await companyDisclosureDocIDs(
        among: candidates.map(\.docID), db: db)
    // 直近の有報（提出の新しい方で、読める版の行）。`loadStoredBreakdown` の doc_id 無しと同じ選び方。
    let latestRow = candidates.reversed().first {
        isServableBreakdown(source: $0.source, cacheVersion: $0.cacheVersion, axis: axis)
            && companyDocIDs.contains($0.docID)
    }
    var latest: String?
    if let latestRow {
        if !isPubliclyServableBreakdown(
            source: latestRow.source, needsReview: latestRow.needsReview || latestRow.payload.needsReview,
            warnings: latestRow.payload.warnings, rows: latestRow.payload.rows, axis: axis)
        {
            latest = "unavailable"
        } else {
            latest = latestRow.notApplicableReason
            // 地域ごとの情報がセグメント情報と同じとして省略された書類（行は無く `same_as` だけ）。
            if latest == nil, axis == breakdownAxisGeography, latestRow.payload.sameAs != nil {
                latest = geographyLatestStatusSameAsSegment
            }
        }
    } else {
        latest = "unavailable"
    }
    let servable = candidates.filter {
        isServableBreakdown(
            source: $0.source, cacheVersion: $0.cacheVersion, axis: axis)
            && companyDocIDs.contains($0.docID)
            && $0.notApplicableReason == nil
            && isPubliclyServableBreakdown(
                source: $0.source, needsReview: $0.needsReview || $0.payload.needsReview,
                warnings: $0.payload.warnings, rows: $0.payload.rows, axis: axis)
    }
    let documents = try await EdinetDocument.query(on: db)
        .filter(\.$id ~~ servable.map(\.docID))
        .all()
    let fyEndByDoc = Dictionary(
        uniqueKeysWithValues: documents.compactMap { doc -> (String, String)? in
            guard let id = doc.id, let fy = doc.periodEnd, !fy.isEmpty else { return nil }
            return (id, fy)
        })
    var unique: [String: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload, submit: String)] = [:]
    for row in servable {
        let fyEnd = fyEndByDoc[row.docID] ?? row.submitDateTime
        if let existing = unique[fyEnd], existing.submit > row.submitDateTime { continue }
        unique[fyEnd] = (fyEnd: fyEnd, docID: row.docID, payload: row.payload, submit: row.submitDateTime)
    }
    let years = unique.values
        .sorted { $0.fyEnd > $1.fyEnd }
        .map { (fyEnd: $0.fyEnd, docID: $0.docID, payload: $0.payload) }
    return (years, latest)
}
