// 財務取り込みの差分組立: 新しい有報が出たとき、その年度だけを解いて格納行に足す。
// 全組立（`computeFinancials`）と同じ値になることを前提に、足せないときは全組立へ戻す。

import Foundation

/// 新しい年度だけを足した結果。
public enum FinancialsNewYearsResult: Sendable {
    /// 格納行に新しい年度を足した応答（Jev 監査は残った年度の分と新しい年度の分）。
    case appended(FinancialsResponse)
    /// 足せなかった。呼び出し側は全組立する。`reason` はログ用。
    case needsFullRebuild(reason: String)
}

public extension BltServerContext {
    /// 格納行 `stored` に、新しい有報の年度だけを解いて足す。
    /// 古い年度は格納行の値をそのまま使い、新しい年度だけ XBRL を解く（販管費などの Jev 判定も新しい年度だけ）。
    /// `storedAudit` は格納行の `llm_audit`。窓から外れた年度の監査を落とし、新しい年度の監査を足す。
    func appendNewFinancialsYears(
        code: String, years: Int, stored: FinancialsResponse,
        storedAudit: FinancialsLlmAuditPayload?
    ) async -> FinancialsNewYearsResult {
        let stock = await masterDataManager.getByCode(code)
        let analyzer = IndividualAnalyzer(
            edinetClient: edinetClient, cacheManager: cacheManager,
            edinetIndustry: stock?.s33nm, sgaLineDecider: sgaLineDecider,
            cashFlowFinancingDecider: cashFlowFinancingDecider)
        switch await analyzer.appendNewYears(code: code, analysisYears: years, stored: stored.years) {
        case .fullRebuild(let reason):
            return .needsFullRebuild(reason: reason)
        case .appended(let merged, let newEntries):
            return .appended(
                appendedFinancialsResponse(
                    code: code,
                    name: stock?.coName ?? stored.name,
                    sector: stock?.s33nm ?? stored.sector,
                    market: stock?.mktNm ?? stored.market,
                    years: merged, newEntries: newEntries,
                    stored: stored, storedAudit: storedAudit))
        }
    }
}

/// 差分組立の応答を作る。封筒は全組立（`FinancialsResponse.init(code:name:sector:market:result:)`）と同じ形。
/// Jev 監査は、窓から外れた年度（格納行にあって `years` に無い doc_id）の分だけ落とし、新しい年度の分を先頭に足す。
func appendedFinancialsResponse(
    code: String, name: String, sector: String, market: String,
    years: [FinancialsYear], newEntries: [YearEntry],
    stored: FinancialsResponse, storedAudit: FinancialsLlmAuditPayload?
) -> FinancialsResponse {
    var response = FinancialsResponse(
        schemaVersion: Api.financialsSchemaVersion, code: code, name: name, sector: sector,
        market: market, currency: "JPY", unit: "百万円", years: years)

    let kept = Set(years.compactMap(\.docId))
    let dropped = Set(stored.years.compactMap(\.docId)).subtracting(kept)
    func withCode(_ audit: SegmentNoteJevAuditPayload) -> SegmentNoteJevAuditPayload {
        var copy = audit
        if copy.code.isEmpty { copy.code = code }
        return copy
    }
    let newSga = newEntries.compactMap(\.calculatedData.sgaJevAudit).map(withCode)
    let newCash = newEntries.compactMap(\.calculatedData.cashAllocationJevAudit).map(withCode)
    response.sgaJevAudits = newSga
        + (storedAudit?.sgaJev ?? []).filter { !dropped.contains($0.docID) }
    response.cashAllocationJevAudits = newCash
        + (storedAudit?.cashAllocationJev ?? []).filter { !dropped.contains($0.docID) }
    return response
}
