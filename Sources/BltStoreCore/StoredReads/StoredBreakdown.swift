import BlueTickerCore
import FluentKit
import Foundation
import Logging
import SQLKit

/// `loadStoredBreakdown` の結果。「行が無い/read不可」と「行はあるが product_service 軸が
/// 解決できなかった（reason付き）」と「行はあるが公開保留」を区別して呼び出し側（REST/MCP）へ伝える（issue #132）。
package enum BreakdownLoadResult {
    /// 実データあり。公開契約 {code, doc_id, axis, breakdown} の JSON。
    case found([String: Any])
    /// 行はあるが product_service 軸が解決できなかった（`breakdownNotApplicable*` のいずれか）。
    case notApplicable(reason: String)
    /// 行はあるが公開保留。interest_bearing_debt の needs_review のみ（reason は `breakdownWithheldNeedsReview`）。
    case withheld(reason: String)
    /// 行が無い、または read 不可（バージョン床未満等）。
    case absent
}

/// 格納済み 内訳取り込み 内訳を引いて公開契約 {code, doc_id, axis, breakdown} を返す。
/// axis は `isSupportedBreakdownAxis` が受け付ける軸を受け付ける
/// （geography は 2026-07-27、品質ゲート＝最新有報の needs_review=true・あいまい失敗0を確認のうえ
/// 解禁。employees / goodwill は決定論のみ。research_and_development は数値タグが無いとき
/// 本文の当期総額だけを別 Choice で補うことがある。未知の軸は absent）。
/// doc_id 指定時はその書類（当該 code のもの）、省略時は当該 code の最新会社有報
/// （提出日時降順のうち read 可能・会社開示府令の先頭）。特定有価証券府令(030)は選ばない。
/// read 可否は `isServableBreakdown`（決定論・LLM とも cache_version の床でゲート）。
/// 公開面はさらに `isPubliclyServableBreakdown`：`needs_review` / `llm_unit_unresolved` の
/// LLM 行は出さない（千円表の 1000 倍誤り stopgap。fail closed）。`revenue_recognition_llm` は
/// 単一行または明細合計 0 も出さない。残行が 0 なら `.absent`
/// （未算出と同じ 404。payload 形は変えない。最新を落としても前年へはフォールバックしない）。
/// interest_bearing_debt だけ、行が version-servable で公開除外の理由が needs_review だけのとき
/// `.withheld(needs_review)`（未算出の 404 と区別する）。他軸の公開除外は従来どおり `.absent`。
/// 無い・read 不可・府令対象外・公開除外なら `.absent`（呼び出し側は 404。ライブ解決へはフォールバックしない）。
///
/// geography 軸で地域別の行が返せないとき（行が無い・省略・公開保留・`same_as` だけ）は、同じ書類の報告セグメントが
/// 地域別（区分の行がすべて `segment_basis=geographic`）なら、その行を地域別として返す（`breakdown.source=segment`）。
/// 金額は報告セグメントの外部売上（会社の所在地ごと）。年次推移（`loadStoredGeographyWaterfall`）の読み替えと同じ規則。
package func loadStoredBreakdown(
    code: String, docId: String?, axis: String, db: Database
) async throws -> BreakdownLoadResult {
    let stored = try await loadStoredAxisBreakdown(code: code, docId: docId, axis: axis, db: db)
    guard axis == breakdownAxisGeography else { return stored }
    if case .found(let json) = stored,
        let rows = (json["breakdown"] as? [String: Any])?["rows"] as? [Any], !rows.isEmpty
    {
        return stored
    }
    return try await loadGeographyFromSegments(code: code, docId: docId, db: db) ?? stored
}

/// 当該 code の書類の内訳の行。`docId` 省略時は最新会社有報（read 可能な版の行）。
private func findBreakdownRow(
    code4: String, docId: String?, axis: String, db: Database
) async throws -> CompanyBreakdown? {
    if let docId, !docId.isEmpty {
        guard try await isCompanyDisclosureDoc(docID: docId, db: db) else { return nil }
        let key = CompanyBreakdown.compositeID(docID: docId, axis: axis)
        let found = try await CompanyBreakdown.find(key, on: db)
        return (found?.code == code4) ? found : nil
    }
    let candidates = try await CompanyBreakdown.query(on: db)
        .filter(\.$code == code4)
        .filter(\.$axis == axis)
        .sort(\.$submitDateTime, .descending)
        .all()
    let companyDocIDs = try await companyDisclosureDocIDs(
        among: candidates.map(\.docID), db: db)
    return candidates.first {
        isServableBreakdown(source: $0.source, cacheVersion: $0.cacheVersion, axis: axis)
            && companyDocIDs.contains($0.docID)
    }
}

/// 報告セグメントが地域別の書類の segment 軸を、geography 軸の応答に読み替える。読み替えられなければ nil。
private func loadGeographyFromSegments(
    code: String, docId: String?, db: Database
) async throws -> BreakdownLoadResult? {
    let code4 = String(code.prefix(4))
    guard !code4.isEmpty, code4.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
    guard
        let row = try await findBreakdownRow(
            code4: code4, docId: docId, axis: breakdownAxisSegment, db: db),
        isServableBreakdown(
            source: row.source, cacheVersion: row.cacheVersion, axis: breakdownAxisSegment),
        row.notApplicableReason == nil,
        isPubliclyServableBreakdown(
            source: row.source, needsReview: row.needsReview || row.payload.needsReview,
            warnings: row.payload.warnings, rows: row.payload.rows, axis: breakdownAxisSegment),
        let docID = row.id?.components(separatedBy: "#").first
    else { return nil }
    // 地域別の方が新しい書類を持つときは、古い書類のセグメントを最新のように返さない。
    if docId?.isEmpty ?? true,
        let geography = try await findBreakdownRow(
            code4: code4, docId: nil, axis: breakdownAxisGeography, db: db),
        geography.submitDateTime > row.submitDateTime
    {
        return nil
    }
    guard let payload = GeographyWaterfall.geographyPayload(fromGeographicSegments: row.payload),
        let segmentRows = GeographicSegmentYears.rows(fromGeographicSegments: row.payload)
    else { return nil }

    var object = payload.jsonObject()
    if var rowObjects = object["rows"] as? [[String: Any]], rowObjects.count == segmentRows.count {
        for (index, segment) in segmentRows.enumerated() {
            if let tag = segment.tag { rowObjects[index]["geo"] = tag.geoJSONObject() }
        }
        object["rows"] = rowObjects
    }
    object["source"] = "segment"
    let currency =
        (try? await loadStoredStatementYear(code: code4, docID: docID, db: db))??.currency
        ?? AmountUnit.jpy
    return .found([
        "code": code4,
        "doc_id": docID,
        "axis": breakdownAxisGeography,
        "currency": currency,
        "unit": breakdownAmountUnit(axis: breakdownAxisGeography).rawValue,
        "breakdown": object,
    ])
}

private func loadStoredAxisBreakdown(
    code: String, docId: String?, axis: String, db: Database
) async throws -> BreakdownLoadResult {
    let code4 = String(code.prefix(4))
    guard !code4.isEmpty, code4.allSatisfy({ $0.isLetter || $0.isNumber }) else { return .absent }
    guard isSupportedBreakdownAxis(axis) else { return .absent }

    let row = try await findBreakdownRow(code4: code4, docId: docId, axis: axis, db: db)

    guard let row, isServableBreakdown(source: row.source, cacheVersion: row.cacheVersion, axis: axis),
        let docID = row.id?.components(separatedBy: "#").first
    else { return .absent }

    let needsReview = row.needsReview || row.payload.needsReview
    guard isPubliclyServableBreakdown(
        source: row.source,
        needsReview: needsReview,
        warnings: row.payload.warnings,
        rows: row.payload.rows, axis: axis)
    else {
        // この軸だけ、行が存在し version-servable で、公開除外の理由が needs_review だけのとき reason を載せる。
        // 他軸（geography の llm_unit_unresolved 等）は従来どおり absent。
        if axis == breakdownAxisInterestBearingDebt, needsReview {
            return .withheld(reason: breakdownWithheldNeedsReview)
        }
        return .absent
    }

    if let reason = row.notApplicableReason {
        return .notApplicable(reason: reason)
    }

    // 金額（amount / denominator / 各セル）は基本単位。employees 軸だけ人数で通貨を持たない。
    // 通貨は同じ書類の statement から読む（外貨建て開示 6269 は USD）。statement が無ければ円。
    let unit = breakdownAmountUnit(axis: row.axis)
    let currency: Any = unit == .persons
        ? NSNull()
        : ((try? await loadStoredStatementYear(code: code4, docID: docID, db: db))??.currency ?? AmountUnit.jpy)
    var result: [String: Any] = [
        "code": code4,
        "doc_id": docID,
        "axis": row.axis,
        "currency": currency,
        "unit": unit.rawValue,
        "breakdown": breakdownJSONObject(row),
    ]
    // LLM 経由の行のみ（xbrl_facts 経由は llmAudit が無い）。denominator_tag が
    // "income_statement.sales" 以外（例: "llm_table_subtotal"）のとき、実際の指標名を
    // notes から確認できるようにする（issue #105 のprofit指標区別ギャップ対応）。
    if let llmAudit = row.llmAudit {
        result["llm_audit"] = llmAudit.jsonObject()
    }
    return .found(result)
}

/// 応答用の内訳 JSON。行の地理タグ（`geo_tags`）があれば、対象の行に `geo` を足す（互換追加）。
/// 結果が無い行・`label_raw` が一致しない行にはキーを出さない。
private func breakdownJSONObject(_ row: CompanyBreakdown) -> [String: Any] {
    var object = row.payload.jsonObject()
    // 地域の区分の書類は読み出し時に付け直す（保存済みの列は `business` の行が欠けていることがある）。
    let stored = row.geoTags
    let tags =
        GeoRowTagging.isRegionSegmentation(row.payload) ? GeoRowTagging.tags(for: row.payload) : stored
    guard let tags, !tags.isEmpty,
        var rowObjects = object["rows"] as? [[String: Any]],
        rowObjects.count == row.payload.rows.count
    else { return object }
    let geo = GeoRowTagging.geoObjects(
        rowCount: rowObjects.count, rows: row.payload.rows, tags: tags)
    for (index, value) in geo { rowObjects[index]["geo"] = value }
    object["rows"] = rowObjects
    return object
}
