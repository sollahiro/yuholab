// 財務取り込みの項目だけの組み直し: fin-vN で変わった項目（`financialsFieldChangesByVersion`）や
// `--fields` で指定した項目だけを、格納行の各年度の書類から読み直す。Jev は呼ばない。

import Foundation

/// 項目だけを組み直した結果。
public enum FinancialsFieldPatchResult: Sendable {
    /// 格納行の項目を書き換えた応答（他の値・上期・封筒は格納行のまま、schema_version は現行）。
    case patched(FinancialsResponse)
    /// 組み直せなかった。`reason` はログ用。
    case needsFullRebuild(reason: String)
}

public extension BltServerContext {
    /// 格納行 `stored` の `fields` だけを各年度の書類から読み直す（Jev は呼ばない）。
    /// 年度の窓が変わっている、書類が取れないなどで組み直せなければ `.needsFullRebuild`。
    func patchFinancialsFields(
        code: String, years: Int, stored: FinancialsResponse, fields: Set<FinancialsPatchField>
    ) async -> FinancialsFieldPatchResult {
        let stock = await masterDataManager.getByCode(code)
        let analyzer = IndividualAnalyzer(
            edinetClient: edinetClient, cacheManager: cacheManager, edinetIndustry: stock?.s33nm)
        switch await analyzer.patchFields(
            code: code, analysisYears: years, stored: stored.years, fields: fields)
        {
        case .fullRebuild(let reason):
            return .needsFullRebuild(reason: reason)
        case .patched(let patched):
            return .patched(patchedFinancialsResponse(stored: stored, years: patched))
        }
    }
}

/// 組み直した年度で格納行の応答を作る。封筒・上期は格納行のまま、`schema_version` だけ現行にする。
func patchedFinancialsResponse(stored: FinancialsResponse, years: [FinancialsYear]) -> FinancialsResponse {
    var response = stored
    response.schemaVersion = Api.financialsSchemaVersion
    response.years = years
    return response
}
