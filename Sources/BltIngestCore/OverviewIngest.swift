// 銘柄 Overview 取り込み: 上場企業の直近有報から「事業の内容」を材料に短い会社説明を生成し
// company_overviews へ upsert する。1社=1行（過去書類の履歴保持・purgeは不要）。
// 生成は LLM（`source=llm`）。入力が空で applicable=false の行は `not_applicable`。
// `ok=false` は needs_review として再試行する。最新有報の doc_id が変わったら上書きする。
// cache_version バンプだけでは LLM 成功行は再生成しない（有報が同じなら skip）。
// 決定論の not_applicable だけは版ずれで再実行する。

import BltStoreCore
import BlueTickerCore
import FluentKit
import Foundation
import Logging

/// 銘柄 Overview 取り込み結果のサマリ。
public struct OverviewIngestSummary: Sendable, Equatable {
    /// 生成を試みた会社数（skip を除く）。
    public let attempted: Int
    /// 生成・格納に成功した会社数（実データ行。`ok=false` の needs_review も含む）。
    public let stored: Int
    /// 書類取得失敗でスキップした会社数。
    public let failed: Int
    /// 入力空など設計通りの対象外（プレースホルダ行を格納）。
    public let notApplicable: Int
    /// 同一 doc_id・要再試行なしのためスキップした会社数（LLM 成功行は cache_version が古くても含む）。
    public let skipped: Int
}

/// docID・code を受けて Overview 生成結果を返す。
/// 本番は `context.generateCompanyOverview`、テストはフェイクを注入する。
public typealias CompanyOverviewGenerating =
    @Sendable (String, String) async -> CompanyOverviewResolveResult

/// 上場企業の直近有報1件ずつを走査し、未生成 / 最新 doc 変更 / needs_review /
/// 版ずれの not_applicable の Overview を生成・格納する。
/// `explicitCodes` / `priorityCodes` / `cachedDocIDs` は対象絞り込みと処理順（日経225先頭寄せ・キャッシュ済み先行）。
func runOverviewIngest(
    db: Database, listedCodes: Set<String>, limit: Int?, explicitCodes: Set<String>? = nil,
    priorityCodes: Set<String> = [], cachedDocIDs: Set<String> = [],
    forceDocIDs: Set<String> = [],
    logger: Logger? = nil, generate: CompanyOverviewGenerating
) async throws -> OverviewIngestSummary {
    let baseCandidates = try await latestAnnualReportPerCompany(
        db: db, listedCodes: listedCodes, explicitCodes: explicitCodes, logger: logger)

    var attempted = 0
    var failed = 0
    var skipped = 0
    var unhealthyRetries = 0
    var missing: [(docID: String, code: String, submitDateTime: String)] = []
    var flaggedForReview: [(docID: String, code: String, submitDateTime: String)] = []
    var staleDoc: [(docID: String, code: String, submitDateTime: String)] = []
    var staleNotApplicable: [(docID: String, code: String, submitDateTime: String)] = []

    let classifyRows = try await withDbRetry(
        logger: logger, context: "銘柄 Overview 取り込み 分類", onRetry: { unhealthyRetries += 1 }
    ) {
        try await CompanyOverviewClassifyRow.query(on: db).all()
    }
    let classifyIndex = ingestIndexByID(classifyRows) { $0.id }

    for cand in baseCandidates {
        if forceDocIDs.contains(cand.docID) {
            missing.append(cand)
            continue
        }
        guard let existing = classifyIndex[cand.code] else {
            missing.append(cand)
            continue
        }
        if existing.docID != cand.docID {
            staleDoc.append(cand)
        } else if existing.needsReview {
            flaggedForReview.append(cand)
        } else if existing.source == companyOverviewSourceNotApplicable,
            existing.cacheVersion != companyOverviewCacheVersion
        {
            staleNotApplicable.append(cand)
        } else {
            skipped += 1
        }
    }
    let candidates = ingestOrdered(
        interleaved([missing, flaggedForReview, staleDoc, staleNotApplicable]),
        docIDOf: \.docID, codeOf: \.code, cachedDocIDs: cachedDocIDs, priorityCodes: priorityCodes)
    unhealthyRetries = 0

    // 生成（LLM）は DB を触らずに進め、既存行の読み取りと書き込みは DeferredWriteBuffer に積んで
    // まとめて流す（Neon の compute を起こし続けない）。
    let stored = IngestCounter()
    let notApplicable = IngestCounter()
    let flushFailed = IngestCounter()
    try await DeferredWriteBuffer.run(db: db, label: "銘柄 Overview 取り込み", logger: logger) { buffer in
        var progress = IngestProgress(
            label: "概要取り込み",
            total: limit.map { min($0, candidates.count) } ?? candidates.count,
            logger: logger)
        for cand in candidates {
            progress.tick(attempted)
            if unhealthyRetries + buffer.retryCount >= Api.ingestDbUnhealthyRetryThreshold {
                logger?.error(
                    "DB接続が不安定なため 銘柄 Overview 取り込み を中断します(リトライ\(unhealthyRetries + buffer.retryCount)回・残り\(candidates.count - attempted)件は次回スケジュールで再試行)"
                )
                break
            }
            if let lim = limit, attempted >= lim { break }
            attempted += 1
            switch await generate(cand.docID, cand.code) {
            case .failed:
                failed += 1
                logger?.warning(
                    "銘柄 Overview 取り込み失敗: docID=\(cand.docID) code=\(cand.code)")
                continue
            case .generated(let draft, let sourceText):
                try await buffer.add(context: "code=\(cand.code)") { db in
                    let existing = try await CompanyOverview.find(cand.code, on: db)
                    // 生成失敗（モデル廃止・API 障害など）の行で、すでにある正常な概要を上書きしない。
                    if !draft.ok, let row = existing, row.payload.ok, row.payload.applicable {
                        flushFailed.increment()
                        logger?.warning(
                            "銘柄 Overview 生成失敗のため既存を残す: docID=\(cand.docID) code=\(cand.code)")
                        return
                    }
                    try await storeCompanyOverview(
                        existing: existing,
                        code: cand.code, docID: cand.docID, submitDateTime: cand.submitDateTime,
                        draft: draft, sourceText: sourceText, db: db)
                    if !draft.applicable, draft.ok {
                        notApplicable.increment()
                    } else {
                        stored.increment()
                    }
                }
            }
        }
    }

    return OverviewIngestSummary(
        attempted: attempted, stored: stored.value, failed: failed + flushFailed.value,
        notApplicable: notApplicable.value, skipped: skipped)
}

/// 生成済み Overview を company_overviews へ書き込む（既存行があれば更新、無ければ作成）。
func storeCompanyOverview(
    existing: CompanyOverview?, code: String, docID: String, submitDateTime: String,
    draft: CompanyOverviewDraft, sourceText: String, db: Database
) async throws {
    let payload = CompanyOverviewPayload(draft: draft)
    let hash = companyOverviewContentHash(sourceText)
    let applyFields: (CompanyOverview) -> Void = { row in
        row.docID = docID
        row.submitDateTime = submitDateTime
        row.payload = payload
        row.needsReview = payload.needsReview
        row.source = payload.source
        row.contentHash = hash
        row.cacheVersion = companyOverviewCacheVersion
        row.notApplicableReason = payload.notApplicableReason
    }
    if let row = existing {
        applyFields(row)
        try await row.update(on: db)
    } else {
        let model = CompanyOverview(
            code: code, docID: docID, submitDateTime: submitDateTime, payload: payload,
            contentHash: hash)
        try await createIdempotently(
            create: { try await model.create(on: db) },
            recover: {
                guard let recovered = try await CompanyOverview.find(code, on: db) else { return false }
                applyFields(recovered)
                try await recovered.update(on: db)
                return true
            }
        )
    }
}

/// 分類の N+1 find 回避用。payload JSONB は転送しない。
final class CompanyOverviewClassifyRow: Model, @unchecked Sendable {
    static let schema = CompanyOverview.schema

    @ID(custom: "code", generatedBy: .user)
    var id: String?

    @Field(key: "doc_id")
    var docID: String

    @Field(key: "cache_version")
    var cacheVersion: String

    @Field(key: "needs_review")
    var needsReview: Bool

    @Field(key: "source")
    var source: String

    init() {}
}

// MARK: - 会社単位ステージ共通（overviews）

/// 上場（listedCodes）× 会社有報(120・府令010) の直近1件を会社ごとに選ぶ。
/// `explicitCodes` を渡すとその集合だけを対象にし、listedCodes 未収録でも有報があれば含める。
/// docType 120 でも特定有価証券府令(030)の信託受益証券等は除外（statements / filings と同じ）。
func latestAnnualReportPerCompany(
    db: Database, listedCodes: Set<String>, explicitCodes: Set<String>? = nil, logger: Logger? = nil
) async throws -> [(docID: String, code: String, submitDateTime: String)] {
    let listedSecByEdinet = await listedSecCodeByEdinetCode()
    let documents = try await withDbRetry(logger: logger, context: "有報一覧") {
        try await EdinetDocumentListing.query(on: db)
            .filter(\.$docTypeCode == Api.docTypeAnnualReport)
            .filter(\.$ordinanceCode == Api.ordinanceCompanyDisclosure)
            .all()
    }

    var byCode: [String: (docID: String, submitDateTime: String)] = [:]
    for doc in documents {
        guard let docID = doc.id,
            let code = listedIssuerCode(
                secCode: doc.secCode, edinetCode: doc.edinetCode,
                listedSecCodeByEdinetCode: listedSecByEdinet)
        else { continue }
        // `--codes` はマスタ未収録の新規上場（英数字コード等）でも、有報 120 があれば取り込む。
        if let explicit = explicitCodes {
            guard explicit.contains(code) else { continue }
        } else {
            guard listedCodes.contains(code) else { continue }
        }
        if let current = byCode[code], current.submitDateTime >= doc.submitDateTime { continue }
        byCode[code] = (docID, doc.submitDateTime)
    }
    return byCode.map {
        (docID: $0.value.docID, code: $0.key, submitDateTime: $0.value.submitDateTime)
    }.sorted { $0.code < $1.code }
}

