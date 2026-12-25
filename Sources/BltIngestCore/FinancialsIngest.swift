// 財務取り込み: edinet_documents に存在する企業（証券コード）について財務サマリを計算し、
// company_financials へ upsert する。計算は BlueTickerCore のファサード（computeFinancials）に
// 委譲し、ここでは企業選定・staleness 判定・DB upsert のみを担う（ネットワーク非依存でテスト可能）。
//
// 計算は HTML 依存抽出（US-GAAP・IFRS リース等）と waterfall を含み高コストなため、
// ローカル等のリソースに余裕がある環境で ingest し、Neon へ保存する。REST サーバー（Fly 等）は
// 読むだけにして OOM を回避する。read 経路は loadStoredFinancials。

import BltStoreCore
import BlueTickerCore
import FluentKit
import Foundation
import Logging

/// 財務取り込み結果のサマリ。`notApplicable`（有価証券報告書未提出等、設計通り）を
/// `failed`（抽出できず要調査）と分けて数える（issue #86）。
public struct FinancialsIngestSummary: Sendable, Equatable {
    /// 計算を試みた企業数（skip を除く。notApplicable も含む＝実際に compute を呼んだ数）。
    public let attempted: Int
    /// 計算・格納に成功した企業数。
    public let stored: Int
    /// 書類はあるが抽出できず失敗した企業数（要調査）。縮小ガードの保留（`refused`）は含めない。
    public let failed: Int
    /// 計算はできたが、最新 FY を失う上書き（ローカル EDINET インデックスが最新有報を欠く）として
    /// 格納を保留した企業数。行と high_water は据え置き、次回再試行される。
    public let refused: Int
    /// 有価証券報告書が未提出等、計算対象外だった企業数（設計通り・failed に含めない）。
    public let notApplicable: Int
    /// 既に現行バージョン・十分な年数で計算済みのためスキップした企業数。
    public let skipped: Int
    /// `stored` のうち、新しい有報の年度だけを解いて格納行に足した企業数（全組立しなかった数）。
    public var appendedNewYears: Int = 0
    /// `stored` のうち、項目だけを組み直した企業数（全組立しなかった数。`FinancialsPatchField`）。
    public var patchedFields: Int = 0
}

/// 証券コードを受けて財務サマリを返す計算器（成功／対象外／失敗を区別する）。
/// 本番は `context.computeFinancials`、テストはフェイクを注入する。
public typealias FinancialsComputer = @Sendable (String) async -> FinancialsComputeResult

/// 格納行（応答と `llm_audit`）に新しい有報の年度だけを足す計算器。足せないときは
/// `.needsFullRebuild` を返し、取り込みは `FinancialsComputer` の全組立へ戻る。
/// 本番は `context.appendNewFinancialsYears`、テストはフェイクを注入する。
public typealias FinancialsNewYearsComputer = @Sendable (
    String, FinancialsResponse, FinancialsLlmAuditPayload?
) async -> FinancialsNewYearsResult

/// 格納行が、新しい有報の年度だけを足せば済む状態か（全組立が要らないか）。
/// high-water だけがずれていて（新しい提出がある）、版・組立指紋・年数は現行で、格納行の high-water より後に
/// 訂正有報(130) が出ていないとき true。新しく出たのが有報(120) だけなので、古い年度の値は変わらない。
/// 書類の中身（格納最新年より新しい有報か等）は計算器側（`planNewFinancialsYears`）で確かめる。
func isNewAnnualOnlyCandidate(
    storedHighWater: String?, currentHighWater: String?, amendmentHighWater: String?,
    storedRequestedYears: Int, years: Int, storedCacheVersion: String,
    storedAssemblyFingerprint: String?
) -> Bool {
    guard let stored = storedHighWater, !stored.isEmpty,
        let current = currentHighWater, current > stored
    else { return false }
    guard storedRequestedYears >= years,
        storedCacheVersion == companyFinancialsCacheVersion,
        isCurrentFinancialsAssemblyFingerprint(storedAssemblyFingerprint)
    else { return false }
    return (amendmentHighWater ?? "") <= stored
}

/// 格納行の項目だけを組み直す計算器（Jev を呼ばない）。組み直せなければ `.needsFullRebuild` を返し、
/// 取り込みは全組立へ戻る（`--fields` のときは戻さず飛ばす）。
/// 本番は `context.patchFinancialsFields`、テストはフェイクを注入する。
public typealias FinancialsFieldPatchComputer = @Sendable (
    String, FinancialsResponse, Set<FinancialsPatchField>
) async -> FinancialsFieldPatchResult

/// 格納行を項目だけの組み直しで済ませられるとき、組み直す項目を返す（済ませられなければ nil）。
/// high-water・年数・組立指紋が現行で（新しい提出が無く、他の正本の世代も同じ）、
/// - `requested` が nil（定例）: 版のずれが項目だけ（`financialsPatchFields(fromCacheVersion:)`）ならその項目。
///   現行版の行は対象外（skip）。
/// - `requested` あり（`--fields`）: 現行版の行は `requested` を組み直す。古い版の行は、版のずれの項目が
///   すべて `requested` に入っているときだけ `requested` を組み直す（他の項目が古いまま版を上げない）。
func financialsFieldPatchFields(
    storedHighWater: String?, currentHighWater: String?,
    storedRequestedYears: Int, years: Int, storedCacheVersion: String,
    storedAssemblyFingerprint: String?, requested: Set<FinancialsPatchField>?
) -> Set<FinancialsPatchField>? {
    guard storedHighWater == currentHighWater, storedRequestedYears >= years else { return nil }
    let fields: Set<FinancialsPatchField>?
    if storedCacheVersion == companyFinancialsCacheVersion {
        fields = requested
    } else if let changed = financialsPatchFields(fromCacheVersion: storedCacheVersion) {
        if let requested {
            fields = changed.isSubset(of: requested) ? requested : nil
        } else {
            fields = changed
        }
    } else {
        fields = nil
    }
    guard let fields,
        isFieldPatchableFinancialsAssemblyFingerprint(storedAssemblyFingerprint, fields: fields)
    else { return nil }
    return fields
}

/// edinet_documents の企業（証券コード）を走査し、未計算 or バージョン不一致／年数不足のものを計算・格納する。
/// `limit` は新規計算件数の上限（計算が重いためバッチ実行用）。
/// `listedCodes` を渡すと候補をその集合に絞る（上場廃止・外国法人等、二度と成功しない企業への
/// 無駄なリトライを避ける。`nil` は絞り込みなし＝従来どおり全企業）。
/// `explicitCodes` を渡すと候補をその集合に絞る（`--codes` 手動指定。`nil` は絞り込みなし）。
/// `priorityCodes` に含まれる企業は候補の中で先頭へ寄せる（対象選定ではなく処理順序のみ。空集合は無効化）。
/// `appendNewYears` を渡すと、新しい有報(120) だけが増えた企業（`isNewAnnualOnlyCandidate`）は
/// 格納行に新しい年度だけを足す。足せなければ `compute` で全組立する。`nil` は従来どおり全組立。
/// `patchFields` を渡すと、版のずれが項目だけの企業（`financialsFieldPatchFields`）はその項目だけを組み直す。
/// 組み直せなければ `compute` で全組立する。`nil` は従来どおり全組立。
/// `onlyFields`（`--fields`）を渡すと、項目だけを組み直せる企業だけを処理し、全組立も新年度の追加もしない
/// （現行版の行もその項目を組み直す。組み直せない企業は skip）。`patchFields` が要る。
/// `blankGuard`（`--allow-blank`）は、格納済みの数字を空白にしてよい項目。既定は何も許さず、空白になる項目は格納値を残す。
func runFinancialsIngest(
    db: Database, years: Int, limit: Int?, listedCodes: Set<String>? = nil,
    explicitCodes: Set<String>? = nil, priorityCodes: Set<String> = [],
    forceCodes: Set<String> = [], logger: Logger? = nil,
    appendNewYears: FinancialsNewYearsComputer? = nil,
    patchFields: FinancialsFieldPatchComputer? = nil,
    onlyFields: Set<FinancialsPatchField>? = nil,
    blankGuard: BlankGuardPolicy = .strict,
    compute: FinancialsComputer
) async throws -> FinancialsIngestSummary {
    // `--fields` は項目だけの組み直し専用（全組立・新年度の追加はしない）。
    let fieldsOnly = onlyFields != nil && patchFields != nil
    let appendNewYears = fieldsOnly ? nil : appendNewYears
    let (allCodes, highWaterMap, newestAnnualMap, amendmentHighWaterMap) =
        try await distinctCompanyCodesWithHighWater(
            db: db, docTypes: Api.financialsFreshnessDocTypes, logger: logger)
    let listedFiltered = listedCodes.map { listed in allCodes.filter { listed.contains($0) } } ?? allCodes
    let codes = explicitCodes.map { explicit in listedFiltered.filter { explicit.contains($0) } } ?? listedFiltered

    var attempted = 0
    var failed = 0
    var skipped = 0
    var unhealthyRetries = 0
    var missing: [(code: String, highWater: String?)] = []
    var staleVersion: [(code: String, highWater: String?)] = []
    var staleYears: [(code: String, highWater: String?)] = []
    var staleHighWater: [(code: String, highWater: String?)] = []
    /// staleHighWater のうち、新しい年度だけを足せば済みそうな企業。
    var newYearCodes = Set<String>()
    /// 項目だけを組み直す企業と、その項目。
    var patchCodes: [String: Set<FinancialsPatchField>] = [:]
    var fieldPatchTargets: [(code: String, highWater: String?)] = []

    let classifyRows = try await withDbRetry(
        logger: logger, context: "財務取り込み 分類", onRetry: { unhealthyRetries += 1 }
    ) {
        try await CompanyFinancialsCacheVersionOnly.query(on: db).all()
    }
    let classifyIndex = ingestIndexByID(classifyRows) { $0.id }

    for code in codes {
        let highWater = highWaterMap[code]
        if fieldsOnly {
            // `--fields`: 項目だけを組み直せる行だけ。行が無い・新しい提出がある・組立指紋が古いなどは飛ばす。
            if !forceCodes.contains(code), let row = classifyIndex[code],
                let fields = financialsFieldPatchFields(
                    storedHighWater: row.highWater, currentHighWater: highWater,
                    storedRequestedYears: row.requestedYears, years: years,
                    storedCacheVersion: row.cacheVersion,
                    storedAssemblyFingerprint: row.assemblyFingerprint, requested: onlyFields)
            {
                patchCodes[code] = fields
                fieldPatchTargets.append((code, highWater))
            } else {
                skipped += 1
            }
            continue
        }
        if forceCodes.contains(code) {
            missing.append((code, highWater))
            continue
        }
        guard let row = classifyIndex[code] else {
            missing.append((code, highWater))
            continue
        }
        if row.highWater != highWater {
            staleHighWater.append((code, highWater))
            if appendNewYears != nil,
                isNewAnnualOnlyCandidate(
                    storedHighWater: row.highWater, currentHighWater: highWater,
                    amendmentHighWater: amendmentHighWaterMap[code],
                    storedRequestedYears: row.requestedYears, years: years,
                    storedCacheVersion: row.cacheVersion,
                    storedAssemblyFingerprint: row.assemblyFingerprint)
            {
                newYearCodes.insert(code)
            }
        } else if row.requestedYears < years {
            staleYears.append((code, highWater))
        } else if row.cacheVersion != companyFinancialsCacheVersion
            || !isCurrentFinancialsAssemblyFingerprint(row.assemblyFingerprint)
        {
            staleVersion.append((code, highWater))
            if patchFields != nil,
                let fields = financialsFieldPatchFields(
                    storedHighWater: row.highWater, currentHighWater: highWater,
                    storedRequestedYears: row.requestedYears, years: years,
                    storedCacheVersion: row.cacheVersion,
                    storedAssemblyFingerprint: row.assemblyFingerprint, requested: nil)
            {
                patchCodes[code] = fields
            }
        } else {
            skipped += 1
        }
    }
    let candidates = prioritized(
        interleaved([missing, staleHighWater, staleYears, staleVersion, fieldPatchTargets]),
        codeOf: \.code, priorityCodes: priorityCodes)
    // 分類フェーズと実処理フェーズでリトライ予算を分ける。
    // 分類中の一過性リトライで処理フェーズが即中断しないようにする。
    unhealthyRetries = 0

    // 計算（XBRL 取得・LLM）は DB を触らずに進める。縮小ガード用の既存行の読み取りと書き込みは
    // DeferredWriteBuffer に積み、まとめて流す（Neon の compute を起こし続けない）。
    let tally = FinancialsIngestTally()
    var appendedNewYears = 0
    var patchedFields = 0
    // 差分組立・項目だけの組み直しの候補は格納行（応答と llm_audit）が要る。1 社ずつ読むと Neon を
    // 起こし続けるので、処理順で先の候補をまとめて読む。
    var storedForNewYears: [String: StoredFinancialsForNewYears] = [:]
    var prefetchedNewYearCodes = Set<String>()
    let newYearCodesInOrder = candidates.map(\.code).filter {
        (appendNewYears != nil && newYearCodes.contains($0)) || patchCodes[$0] != nil
    }
    var newYearCursor = 0
    /// 処理順で先の候補の格納行をまとめて読み、`code` の格納行を返す（読めなければ nil）。
    func storedRow(for code: String) async throws -> StoredFinancialsForNewYears? {
        if !prefetchedNewYearCodes.contains(code) {
            while newYearCursor < newYearCodesInOrder.count,
                newYearCodesInOrder[newYearCursor] != code
            {
                newYearCursor += 1
            }
            let chunk = Array(
                newYearCodesInOrder[newYearCursor..<min(
                    newYearCursor + newYearsPrefetchChunk, newYearCodesInOrder.count)])
            newYearCursor += chunk.count
            prefetchedNewYearCodes.formUnion(chunk)
            if !chunk.isEmpty {
                let rows = try await withDbRetry(
                    logger: logger, context: "財務取り込み 差分用の格納行",
                    onRetry: { unhealthyRetries += 1 }
                ) {
                    try await CompanyFinancials.query(on: db).filter(\.$id ~~ chunk).all()
                }
                for row in rows {
                    guard let id = row.id else { continue }
                    storedForNewYears[id] = StoredFinancialsForNewYears(
                        response: row.response, llmAudit: row.llmAudit)
                }
            }
        }
        return storedForNewYears.removeValue(forKey: code)
    }
    try await DeferredWriteBuffer.run(db: db, label: "財務取り込み", logger: logger) { buffer in
        var progress = IngestProgress(
            label: "財務取り込み",
            total: limit.map { min($0, candidates.count) } ?? candidates.count,
            logger: logger)
        for cand in candidates {
            progress.tick(attempted)
            let code = cand.code
            let highWater = cand.highWater
            if unhealthyRetries + buffer.retryCount >= Api.ingestDbUnhealthyRetryThreshold {
                logger?.error(
                    "DB接続が不安定なため 財務取り込み を中断します(リトライ\(unhealthyRetries + buffer.retryCount)回・残り\(candidates.count - attempted)社は次回スケジュールで再試行)"
                )
                break
            }
            if let lim = limit, attempted >= lim { break }
            attempted += 1
            if let patchFields, let fields = patchCodes[code] {
                // 項目だけの組み直し。格納行の他の値・high-water・llm_audit はそのまま、版だけ現行にする。
                var declined: String?
                if let stored = try await storedRow(for: code) {
                    switch await patchFields(code, stored.response, fields) {
                    case .patched(let response):
                        patchedFields += 1
                        let fieldNames = fields.sorted().map(\.rawValue).joined(separator: ",")
                        try await buffer.add(context: "code=\(code)") { db in
                            guard let existing = try await CompanyFinancials.find(code, on: db) else { return }
                            let guarded = guardAgainstBlanking(
                                stored: existing.response, computed: response, policy: blankGuard)
                            recordBlankGuard(code: code, result: guarded, logger: logger)
                            try await storePatchedCompanyFinancials(
                                existing: existing, response: guarded.response, db: db)
                            tally.addStored()
                        }
                        logger?.debug(
                            "財務取り込み 項目だけを組み直した: code=\(code) fields=\(fieldNames)",
                            metadata: [
                                "event": "financials_fields_patched", "code": .string(code),
                                "fields": .string(fieldNames),
                            ])
                        continue
                    case .needsFullRebuild(let reason):
                        declined = reason
                    }
                } else {
                    declined = "stored_row_missing"
                }
                logger?.info(
                    "財務取り込み 項目だけの組み直しをやめた: code=\(code) reason=\(declined ?? "")\(fieldsOnly ? "（--fields のため飛ばす）" : "（全組立）")",
                    metadata: [
                        "event": "financials_field_patch_fallback", "code": .string(code),
                        "reason": .string(declined ?? ""),
                    ])
                if fieldsOnly {
                    skipped += 1
                    continue
                }
            }
            var computed: FinancialsComputeResult?
            if let appendNewYears, newYearCodes.contains(code) {
                if let stored = try await storedRow(for: code) {
                    switch await appendNewYears(code, stored.response, stored.llmAudit) {
                    case .appended(let response):
                        computed = .success(response)
                        appendedNewYears += 1
                    case .needsFullRebuild(let reason):
                        logger?.info(
                            "財務取り込み 新年度だけの組立をやめて全組立: code=\(code) reason=\(reason)",
                            metadata: [
                                "event": "financials_new_years_fallback", "code": .string(code),
                                "reason": .string(reason),
                            ])
                    }
                }
            }
            let result: FinancialsComputeResult
            if let computed {
                result = computed
            } else {
                result = await compute(code)
            }
            let newestAnnual = newestAnnualMap[code]
            switch result {
            case .success(let computedResponse):
                try await buffer.add(context: "code=\(code)") { db in
                    let existing = try await CompanyFinancials.find(code, on: db)
                    // 通期の組み立て（全組立・新年度だけの差分とも）では上期の書類を読まない。
                    // 格納行の上期（financials-h1 が足した分）を引き継ぐ。
                    var response = computedResponse
                    response.carryOverFirstHalf(from: existing?.response)
                    // 計算結果の最新 fy_end が格納済み行や DB の最新有報より古い（＝ローカル EDINET 年次インデックスが
                    // 最新有報を欠く）なら書かない。行全体を上書きし high_water まで進めると、欠落した FY が
                    // 以後 skip され続ける（2026-09-18 提出分の FY2026 が 12 社で消えた）。refused として数え、
                    // 行と high_water を据え置くので次回 ingest で再試行される。
                    if let refusal = financialsStoreRefusal(
                        computedYears: response, stored: existing?.response, newestAnnual: newestAnnual)
                    {
                        tally.refused(code: code, refusal: refusal, logger: logger)
                        return
                    }
                    let guarded = guardAgainstBlanking(
                        stored: existing?.response, computed: response, policy: blankGuard)
                    recordBlankGuard(code: code, result: guarded, logger: logger)
                    try await storeCompanyFinancials(
                        existing: existing, code: code, years: years, response: guarded.response,
                        highWater: highWater, db: db)
                    tally.addStored()
                }
            case .notApplicable:
                try await buffer.add(context: "code=\(code)") { db in
                    let existing = try await CompanyFinancials.find(code, on: db)
                    // notApplicable は、years を持つ格納行があり DB に格納最新 FY 以上の有報があるときだけ保留する
                    // （603A 型: 遅れたインデックスで years 行を空プレースホルダへ置き換えない）。格納 years が無い
                    // 正当な対象外社は従来どおりプレースホルダを書く（毎回再計算するループにしない）。
                    if let refusal = financialsStoreRefusal(
                        computedYears: nil, stored: existing?.response, newestAnnual: newestAnnual)
                    {
                        tally.refused(code: code, refusal: refusal, logger: logger)
                        return
                    }
                    // 格納行に years があるのに対象外へ変わるときは、全年度が空白になる。`--allow-blank all` が
                    // 無ければ書かずに記録する（行と high_water は据え置くので次回も再試行される）。
                    if !blankGuard.allowAll, existing?.response.newestFiscalYearEnd != nil {
                        tally.heldPlaceholder(code: code, logger: logger)
                        recordBlankGuard(
                            code: code, result: BlankGuardResult(response: .notApplicablePlaceholder(code: code)),
                            note: "not_applicable_placeholder_over_stored_years", logger: logger)
                        return
                    }
                    // 有価証券報告書未提出等、設計通りの対象外。プレースホルダ行（years 空）を保存し、
                    // 次回 ingest で highWater 一致のまま無駄な再試行を繰り返さないようにする
                    // （読み取り経路 loadStoredFinancials/loadStoredAnalysis は years 空を検出し 404 を維持する）。
                    // ノイズになるため warning ログは出さない。
                    try await storeCompanyFinancials(
                        existing: existing, code: code, years: years,
                        response: .notApplicablePlaceholder(code: code), highWater: highWater, db: db)
                    tally.addNotApplicable()
                }
            case .failed:
                failed += 1
                logger?.warning("財務取り込み失敗: code=\(code)")
            }
        }
    }

    if appendedNewYears > 0 {
        logger?.info(
            "財務取り込み 新年度だけを足した企業: \(appendedNewYears)",
            metadata: ["event": "financials_new_years_appended", "count": "\(appendedNewYears)"])
    }
    if patchedFields > 0 {
        logger?.info(
            "財務取り込み 項目だけを組み直した企業: \(patchedFields)",
            metadata: ["event": "financials_fields_patched_total", "count": "\(patchedFields)"])
    }
    return FinancialsIngestSummary(
        attempted: attempted, stored: tally.stored, failed: failed, refused: tally.refusedCount,
        notApplicable: tally.notApplicable, skipped: skipped, appendedNewYears: appendedNewYears,
        patchedFields: patchedFields)
}

/// 差分組立の候補を一度に読む件数。
let newYearsPrefetchChunk = 50

/// 差分組立に渡す格納行。
struct StoredFinancialsForNewYears {
    let response: FinancialsResponse
    let llmAudit: FinancialsLlmAuditPayload?
}

/// バッファ flush 内（@Sendable）で更新する件数。flush は 1 本の async ループから逐次実行される。
final class FinancialsIngestTally: @unchecked Sendable {
    private let lock = NSLock()
    private var _stored = 0
    private var _refused = 0
    private var _notApplicable = 0

    var stored: Int { lock.withLock { _stored } }
    var refusedCount: Int { lock.withLock { _refused } }
    var notApplicable: Int { lock.withLock { _notApplicable } }
    func addStored() { lock.withLock { _stored += 1 } }
    func addNotApplicable() { lock.withLock { _notApplicable += 1 } }
    func heldPlaceholder(code: String, logger: Logger?) {
        lock.withLock { _refused += 1 }
        logger?.warning(
            "財務取り込み 対象外への変更が格納済みの全年度を空白にするため保留: code=\(code)",
            metadata: ["event": "financials_blank_held_placeholder", "code": .string(code)])
    }
    func refused(code: String, refusal: FinancialsStoreRefusal, logger: Logger?) {
        lock.withLock { _refused += 1 }
        logger?.warning(
            "財務取り込み保留: code=\(code) local EDINET index lacks \(refusal.lacking)",
            metadata: refusal.logMetadata(code: code))
    }
}

/// 発行体の最新有報（会社開示府令の 120・period_end あり）。財務取り込みの縮小ガード用。
struct NewestAnnualFiling: Sendable, Equatable {
    let periodEnd: String
    let docID: String
}

/// 財務取り込みの格納保留（縮小ガード）。自動上書き（override）はしない。恒久的に続く保留
/// （最新有報の XBRL が取れない、別 EDINET コードが同じ 4 桁コードに写る等）を構造化ログで追えるようにする。
struct FinancialsStoreRefusal: Sendable, Equatable {
    enum Reason: String, Sendable {
        /// 計算結果の最新 fy_end < DB の最新有報（会社開示 120）period_end。
        case olderThanDatabaseAnnual = "older_than_db_annual"
        /// 計算結果の最新 fy_end < 格納済み行の最新 fy_end。
        case olderThanStoredRow = "older_than_stored_row"
        /// notApplicable（years 空）だが、格納行に years があり DB に格納最新 FY 以上の有報がある。
        case placeholderOverStoredYears = "placeholder_over_stored_years"
    }

    let reason: Reason
    /// 欠けている書類（DB の最新有報 docID、無ければ格納行の最新年の doc_id）。
    let missingDocID: String?
    let computedNewestFyEnd: String?
    let storedNewestFyEnd: String?
    let databaseNewestPeriodEnd: String?

    /// ログ本文の `local EDINET index lacks <doc>` に入れる値。
    var lacking: String { missingDocID ?? "fy_end=\(storedNewestFyEnd ?? "")" }

    func logMetadata(code: String) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "event": "financials_store_refused",
            "code": .string(code),
            "reason": .string(reason.rawValue),
        ]
        if let missingDocID { metadata["doc_id"] = .string(missingDocID) }
        if let computedNewestFyEnd { metadata["computed_newest_fy_end"] = .string(computedNewestFyEnd) }
        if let storedNewestFyEnd { metadata["stored_newest_fy_end"] = .string(storedNewestFyEnd) }
        if let databaseNewestPeriodEnd { metadata["db_newest_period_end"] = .string(databaseNewestPeriodEnd) }
        return metadata
    }
}

/// 格納してよいかを判定する。nil なら格納してよい。
/// - `computedYears` が success の応答: 最新 fy_end が格納済み行の最新 fy_end または DB の最新有報
///   period_end より古ければ保留。
/// - `computedYears == nil`（notApplicable プレースホルダ）: 格納行に years があり、かつ DB に格納最新 FY
///   以上の会社開示 120 があるときだけ保留。格納 years が無ければ従来どおり格納してよい。
func financialsStoreRefusal(
    computedYears: FinancialsResponse?, stored: FinancialsResponse?, newestAnnual: NewestAnnualFiling?
) -> FinancialsStoreRefusal? {
    let storedNewest = stored?.newestFiscalYearEnd
    guard let computed = computedYears else {
        guard let storedNewest, let annual = newestAnnual, annual.periodEnd >= storedNewest.fyEnd
        else { return nil }
        return FinancialsStoreRefusal(
            reason: .placeholderOverStoredYears, missingDocID: annual.docID, computedNewestFyEnd: nil,
            storedNewestFyEnd: storedNewest.fyEnd, databaseNewestPeriodEnd: annual.periodEnd)
    }
    let computedNewest = computed.newestFiscalYearEnd?.fyEnd
    if let annual = newestAnnual, (computedNewest ?? "") < annual.periodEnd {
        return FinancialsStoreRefusal(
            reason: .olderThanDatabaseAnnual, missingDocID: annual.docID,
            computedNewestFyEnd: computedNewest, storedNewestFyEnd: storedNewest?.fyEnd,
            databaseNewestPeriodEnd: annual.periodEnd)
    }
    if let storedNewest, (computedNewest ?? "") < storedNewest.fyEnd {
        return FinancialsStoreRefusal(
            reason: .olderThanStoredRow, missingDocID: storedNewest.docID,
            computedNewestFyEnd: computedNewest, storedNewestFyEnd: storedNewest.fyEnd,
            databaseNewestPeriodEnd: newestAnnual?.periodEnd)
    }
    return nil
}

/// edinet_documents の secCode（5 桁・末尾 0）から 4 桁コードを導出し、重複排除して返す。
/// secCode が無い／非上場（末尾 0 でない・桁数不一致）は、master の EDINETコードで
/// 上場発行体に写せるときだけ対象にする（提出当日の secCode 欠落対策）。
/// コード列挙は財務行の対象社集合を変えないため全 doc から行うが、high-water は
/// `docTypes` に含まれる **かつ会社開示府令(010)** の doc のみで `code -> max(submitDateTime)`
/// （辞書順）を構築する。信託受益証券等の 120 では通期再計算を起こさない。
/// 該当種別の書類が無い社は high-water map に現れない（nil 扱い）。
/// `newestAnnual` は code ごとの最新有報（会社開示府令の 120 で period_end 最大。縮小ガード用）。
/// `amendmentHighWater` は code ごとの会社開示府令の訂正有報(130) の max(submitDateTime)（差分組立の判定用）。
func distinctCompanyCodesWithHighWater(
    db: Database, docTypes: Set<String>, logger: Logger? = nil
) async throws -> (
    codes: [String], highWater: [String: String], newestAnnual: [String: NewestAnnualFiling],
    amendmentHighWater: [String: String]
) {
    let listedSecByEdinet = await listedSecCodeByEdinetCode()
    let issuers = try await withDbRetry(logger: logger, context: "全書類一覧") {
        try await issuerHighWaterRows(db: db, docTypes: docTypes)
    }
    var seen = Set<String>()
    var codes: [String] = []
    var highWater: [String: String] = [:]
    var newestAnnual: [String: NewestAnnualFiling] = [:]
    var amendmentHighWater: [String: String] = [:]
    for issuer in issuers {
        guard let code = listedIssuerCode(
            secCode: issuer.secCode, edinetCode: issuer.edinetCode,
            listedSecCodeByEdinetCode: listedSecByEdinet)
        else { continue }
        if seen.insert(code).inserted { codes.append(code) }
        if let water = issuer.highWater, water > (highWater[code] ?? "") {
            highWater[code] = water
        }
        if let water = issuer.amendmentHighWater, water > (amendmentHighWater[code] ?? "") {
            amendmentHighWater[code] = water
        }
        if let packed = issuer.newestAnnual, let sep = packed.firstIndex(of: "|") {
            let filing = NewestAnnualFiling(
                periodEnd: String(packed[..<sep]), docID: String(packed[packed.index(after: sep)...]))
            if filing.periodEnd > (newestAnnual[code]?.periodEnd ?? "") { newestAnnual[code] = filing }
        }
    }
    return (codes, highWater, newestAnnual, amendmentHighWater)
}

/// 計算済みサマリを company_financials へ書き込む（既存行があれば更新、無ければ作成）。
/// cache_version に現行 companyFinancialsCacheVersion、requested_years に計算年数、
/// high_water に消費書類集合の現在の max(submitDateTime)、
/// assembly_fingerprint に現行正本組立指紋を埋め込む。
func storeCompanyFinancials(
    existing: CompanyFinancials?, code: String, years: Int,
    response: FinancialsResponse, highWater: String?, db: Database
) async throws {
    let applyFields: (CompanyFinancials) -> Void = { row in
        row.response = response
        row.cacheVersion = companyFinancialsCacheVersion
        row.requestedYears = years
        row.highWater = highWater
        row.assemblyFingerprint = financialsAssemblyFingerprint()
        row.llmAudit = response.sgaJevLlmAudit
    }
    if let row = existing {
        applyFields(row)
        try await row.update(on: db)
    } else {
        let model = CompanyFinancials()
        model.id = code
        applyFields(model)
        try await createIdempotently(
            create: { try await model.create(on: db) },
            recover: {
                guard let recovered = try await CompanyFinancials.find(code, on: db) else { return false }
                applyFields(recovered)
                try await recovered.update(on: db)
                return true
            }
        )
    }
}

/// 項目だけを組み直した応答を書く。版だけ現行にし、high_water・requested_years・組立指紋・llm_audit
/// （販管費・資金配分の Jev 判定）は格納行のまま。上期は書く直前の格納行から引き継ぐ。
/// 年度の集合は変わらないので縮小ガードはかけない。
func storePatchedCompanyFinancials(
    existing: CompanyFinancials, response: FinancialsResponse, db: Database
) async throws {
    var patched = response
    patched.carryOverFirstHalf(from: existing.response)
    existing.response = patched
    existing.cacheVersion = companyFinancialsCacheVersion
    // 組み直せる行の指紋は現行と同じか、外した正本の分だけ違う（`financialsFieldPatchFields`）。
    existing.assemblyFingerprint = financialsAssemblyFingerprint()
    try await existing.update(on: db)
}

// MARK: - servable/unservable 集計

/// `cache_version` / 年数 / high-water / 組立指紋を対象にした軽量射影（`response` の JSONB を転送しない）。
/// company_financials 全件の servable/unservable 集計用（`EdinetMasterSnapshotUpdatedAt` と同型）。
final class CompanyFinancialsCacheVersionOnly: Model, @unchecked Sendable {
    static let schema = CompanyFinancials.schema

    @ID(custom: "code", generatedBy: .user)
    var id: String?

    @Field(key: "cache_version")
    var cacheVersion: String

    @Field(key: "requested_years")
    var requestedYears: Int

    @OptionalField(key: "high_water")
    var highWater: String?

    @OptionalField(key: "assembly_fingerprint")
    var assemblyFingerprint: String?

    init() {}
}

/// company_financials 全件を read 床（`companyFinancialsMinServableVersion`）で集計する。
/// ingest サマリログに DB 全体のカバレッジを添えるため、`response` を転送しない軽量クエリで行う。
func countServableCompanyFinancials(db: Database) async throws -> (servable: Int, unservable: Int) {
    let versions = try await CompanyFinancialsCacheVersionOnly.query(on: db).all()
        .map(\.cacheVersion)
    let servable = versions.filter(isServableCompanyFinancialsCacheVersion).count
    return (servable, versions.count - servable)
}

// MARK: - read 経路（REST financials）

