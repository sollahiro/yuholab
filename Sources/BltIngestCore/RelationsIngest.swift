// 関係取り込み（stage `relations`）: 上場企業の最新有報 1 件から、主要な顧客・大株主を
// company_relations へ書く（会社ごとに行を差し替える）。
// 抽出は Core（`BltServerContext.extractCompanyRelations`）。名前解決はすべて決定論（`RelationNameResolver`）で、
// 書き込み時に解き、解いたときの名簿（`resolver_key`）が今の名簿とずれた行（コードリストの更新・新規上場・
// 上場廃止・社名変更・規則の版上げ）を最後に解き直す。

import BltStoreCore
import BlueTickerCore
import FluentKit
import Foundation
import Logging
import SQLKit

public struct RelationsIngestSummary: Sendable, Equatable {
    /// 抽出を試みた会社数（skip を除く）。
    public let attempted: Int
    /// 行を書き込んだ会社数。
    public let stored: Int
    /// 書類取得失敗の会社数（行は作らない）。
    public let failed: Int
    /// 同一 doc_id・現行版で飛ばした会社数。
    public let skipped: Int
    /// 解き直しで結果が変わった既存行の数。
    public let reresolved: Int
}

/// docID・code を受けて抽出結果を返す。本番は `context.extractCompanyRelations`、テストはフェイク。
public typealias CompanyRelationsExtracting = @Sendable (String, String) async -> CompanyRelationsResolveResult

/// 1 回の挿入の行数（Postgres の bind 上限 65535 ÷ 列数に十分収まる）。
let relationsInsertChunk = 500
/// keyset 1 ページの行数。
let relationsKeysetPage = 2000

/// 分類用の会社単位の集約（payload 無し）。
struct RelationsClassifyRow: Equatable, Sendable {
    var code: String
    var docID: String
    var cacheVersion: String
}

func runRelationsIngest(
    db: Database, listedCodes: Set<String>, limit: Int?, explicitCodes: Set<String>? = nil,
    priorityCodes: Set<String> = [], cachedDocIDs: Set<String> = [], forceDocIDs: Set<String> = [],
    onlyDocIDs: Set<String>? = nil,
    directory: RelationNameDirectory, logger: Logger? = nil,
    extract: CompanyRelationsExtracting
) async throws -> RelationsIngestSummary {
    // `--doc-ids` 指定時はその書類だけを対象にする（未指定の会社へ広げない）。
    let baseCandidates = try await latestAnnualReportPerCompany(
        db: db, listedCodes: listedCodes, explicitCodes: explicitCodes, logger: logger
    ).filter { onlyDocIDs?.contains($0.docID) ?? true }
    var unhealthyRetries = 0
    let classify = try await withDbRetry(
        logger: logger, context: "関係取り込み 分類", onRetry: { unhealthyRetries += 1 }
    ) {
        try await relationsClassifyRows(db: db)
    }
    var byCode: [String: [RelationsClassifyRow]] = [:]
    for row in classify { byCode[row.code, default: []].append(row) }

    typealias Candidate = (docID: String, code: String, submitDateTime: String)
    var missing: [Candidate] = []
    var staleDoc: [Candidate] = []
    var staleVersion: [Candidate] = []
    var skipped = 0
    for cand in baseCandidates {
        guard !forceDocIDs.contains(cand.docID), let existing = byCode[cand.code], !existing.isEmpty else {
            missing.append(cand)
            continue
        }
        if existing.count > 1 || existing[0].docID != cand.docID {
            staleDoc.append(cand)
        } else if existing[0].cacheVersion != companyRelationsCacheVersion {
            staleVersion.append(cand)
        } else {
            skipped += 1
        }
    }
    let candidates = ingestOrdered(
        interleaved([missing, staleDoc, staleVersion]),
        docIDOf: \.docID, codeOf: \.code, cachedDocIDs: cachedDocIDs, priorityCodes: priorityCodes)

    unhealthyRetries = 0
    var attempted = 0
    var stored = 0
    var failed = 0
    // 抽出・名前解決はメモリ内。書き込みは DeferredWriteBuffer に積んでまとめて流す
    // （Neon の compute を起こし続けない）。
    try await DeferredWriteBuffer.run(db: db, label: "関係取り込み", logger: logger) { buffer in
        for cand in candidates {
            if unhealthyRetries + buffer.retryCount >= Api.ingestDbUnhealthyRetryThreshold {
                logger?.error(
                    "DB接続が不安定なため 関係取り込み を中断します(リトライ\(unhealthyRetries + buffer.retryCount)回・残り\(candidates.count - attempted)件は次回スケジュールで再試行)"
                )
                break
            }
            if let lim = limit, attempted >= lim { break }
            attempted += 1
            guard case .extracted(let extraction) = await extract(cand.docID, cand.code) else {
                failed += 1
                logger?.warning("関係取り込み失敗: docID=\(cand.docID) code=\(cand.code)")
                continue
            }
            let models = relationModels(
                code: cand.code, docID: cand.docID, submitDateTime: cand.submitDateTime,
                extraction: extraction)
            for model in models {
                applyResolution(to: model, directory: directory)
            }
            try await buffer.add(context: "code=\(cand.code)") { db in
                try await replaceCompanyRelations(code: cand.code, with: models, db: db)
            }
            stored += 1
        }
    }

    // 再試行は 1 ページ（keyset 2000 行）ごと（reresolveCompanyRelations の中）。全体を 1 回の操作にすると、
    // 規則の版上げで全行が対象のとき 60 秒のタイムアウトを毎回超える。
    let reresolved = try await reresolveCompanyRelations(db: db, directory: directory, logger: logger)
    return RelationsIngestSummary(
        attempted: attempted, stored: stored, failed: failed, skipped: skipped, reresolved: reresolved)
}

/// 抽出結果を格納行にする（名前解決はまだ。`kind = none` の行は解決しない）。`retiredRelationKinds` の行は格納しない。
func relationModels(
    code: String, docID: String, submitDateTime: String, extraction: CompanyRelationsExtraction
) -> [CompanyRelation] {
    let warning = extraction.warnings.isEmpty ? nil : extraction.warnings.joined(separator: " ")
    return extraction.rows.filter { !retiredRelationKinds.contains($0.kind) }.map {
        CompanyRelation(
            code: code, docID: docID, submitDateTime: submitDateTime, fyEnd: extraction.fyEnd,
            draft: $0, warning: warning)
    }
}

/// 1 行に名前解決を当てる。`needs_review` は「区分が決まっていない」か「候補が複数」のとき。
func applyResolution(to model: CompanyRelation, directory: RelationNameDirectory) {
    guard model.kind != relationKindNone else {
        model.relatedCode = nil
        model.resolution = nil
        model.resolverKey = nil
        return
    }
    let resolved = RelationNameResolver.resolve(
        nameNorm: model.nameNorm, kind: model.kind, ownCode: model.code, directory: directory)
    model.relatedCode = resolved.relatedCode
    model.resolution = resolved.resolution
    model.needsReview = resolved.needsReview
    model.resolverKey = directory.fingerprint
}

/// 会社の行を差し替える（同じトランザクションで削除 → 挿入）。
func replaceCompanyRelations(code: String, with models: [CompanyRelation], db: Database) async throws {
    try await db.transaction { tx in
        try await CompanyRelation.query(on: tx).filter(\.$code == code).delete()
        var start = 0
        while start < models.count {
            let end = min(start + relationsInsertChunk, models.count)
            try await Array(models[start..<end]).create(on: tx)
            start = end
        }
    }
}

/// 会社単位の分類（code・doc_id・cache_version ごとに 1 行）。payload は転送しない。
func relationsClassifyRows(db: Database) async throws -> [RelationsClassifyRow] {
    let sql = try requireSQLDatabase(db)
    let rows = try await sql.raw(
        """
        SELECT code, doc_id, cache_version
        FROM company_relations
        GROUP BY code, doc_id, cache_version
        """
    ).all()
    return try rows.map { row in
        RelationsClassifyRow(
            code: try row.decode(column: "code", as: String.self),
            docID: try row.decode(column: "doc_id", as: String.self),
            cacheVersion: try row.decode(column: "cache_version", as: String.self))
    }
}

/// 解き直し。`resolver_key` が今の名簿とずれた行（keyset）だけを読む。結果が変わった行だけ書き、その数を返す
/// （名簿の指紋だけがずれた行は指紋だけをまとめて書く）。
/// DB の再試行は 1 ページ（1 チャンク）ごと。書いた行は `resolver_key` が今の指紋になるので、再試行しても
/// 済んだ行は対象から外れ、同じ行を二重に数えない。
func reresolveCompanyRelations(
    db: Database, directory: RelationNameDirectory, logger: Logger? = nil
) async throws -> Int {
    @Sendable func reresolve(_ rows: [CompanyRelation], renormalize: Bool) async throws -> (
        changed: Int, keyOnly: [UUID]
    ) {
        var keyOnly: [UUID] = []
        var changed = 0
        for row in rows {
            let before = (row.nameNorm, row.relatedCode, row.resolution, row.needsReview)
            // 名簿の指紋には正規化の版も入るので、指紋がずれた行は name_norm も今の規則で作り直す。
            if renormalize { row.nameNorm = relationNameNorm(nameRaw: row.nameRaw, kind: row.kind) }
            applyResolution(to: row, directory: directory)
            if before != (row.nameNorm, row.relatedCode, row.resolution, row.needsReview) {
                try await row.update(on: db)
                changed += 1
            } else if let id = row.id {
                keyOnly.append(id)
            }
        }
        return (changed, keyOnly)
    }

    var changed = 0
    var after: UUID?
    while true {
        let cursor = after
        let fingerprint = directory.fingerprint
        let (pageCount, lastID, pageChanged) = try await withDbRetry(
            logger: logger, context: "関係取り込み 解き直し"
        ) {
            var query = CompanyRelation.query(on: db)
                .filter(\.$kind != relationKindNone)
                .group(.or) { $0.filter(\.$resolverKey == nil).filter(\.$resolverKey != fingerprint) }
            if let cursor { query = query.filter(\.$id > cursor) }
            let page = try await query.sort(\.$id).limit(relationsKeysetPage).all()
            let result = try await reresolve(page, renormalize: true)
            if !result.keyOnly.isEmpty {
                try await CompanyRelation.query(on: db).filter(\.$id ~~ result.keyOnly)
                    .set(\.$resolverKey, to: fingerprint).update()
            }
            return (page.count, page.last?.id, result.changed)
        }
        changed += pageChanged
        guard pageCount == relationsKeysetPage, let lastID else { break }
        after = lastID
    }

    return changed
}
