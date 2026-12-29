// 上期（H1）取り込み（`blt-ingest ingest --stages financials-h1`）。
// 半期報告書(160)・第2四半期報告書(140)を書類ごとに読み、company_financials の格納行へ
// 年度の `h1_sales` / `h1_operating_profit` / `h1_net_profit` / `h1_doc_id` と封筒の `latest_h1` を足す。
//
// 通期の値・high_water・assembly_fingerprint・cache_version には触れない（通期は組み直さない）。
// どの書類を読んだかは格納行の `h1_doc_id` / `latest_h1.doc_id` で持つので、新しい半期報告書が
// 出た社だけ読む。通期の組み直し（financials ステージ）は格納行の上期を引き継ぐ
// （`FinancialsResponse.carryOverFirstHalf`）。

import BltStoreCore
import BlueTickerCore
import FluentKit
import Foundation
import Logging
import SQLKit

/// 上期取り込みの結果（社数）。
public struct FirstHalfIngestSummary: Sendable, Equatable {
    /// 書類を読みに行った社数。
    public let attempted: Int
    /// 格納行へ上期を足した社数。
    public let stored: Int
    /// 読む書類はあったが 1 件もダウンロードできなかった社数（次回また読む）。
    public let failed: Int
    /// 格納行はあるが、まだ読んでいない上期の書類が無かった社数。
    public let skipped: Int
}

/// 上期の書類 1 件を読む（本番は `context.readFirstHalfIncome`、テストはフェイク）。
public typealias FirstHalfReader = @Sendable (FirstHalfFiling) async -> FirstHalfIncomeReadResult

/// `edinet_documents` の 1 行のうち、上期の付与に要る列。
struct FirstHalfDocumentRow: Sendable, Equatable {
    var docID: String
    var edinetCode: String
    var secCode: String?
    var docTypeCode: String
    var periodStart: String?
    var periodEnd: String?
    var submitDateTime: String
    var docDescription: String?
}

/// 1 社分の書類: 有報(120)の fy_end → 期首と、上期の書類の候補。
struct FirstHalfCompanyDocuments: Sendable, Equatable {
    var annualPeriodStarts: [String: String] = [:]
    var filings: [FirstHalfFiling] = []
}

/// 会社開示府令(010)の有報(120)・半期報告書(160)・第2四半期報告書(140) だけを読む。
/// 140 は概要に「第2四半期」を含むもの、または回次のない素の「四半期報告書」だけ（第1・第3四半期は転送しない）。
/// 最終の判定は `isFirstHalfFiling`（period_end が上期末）。
func firstHalfDocumentRows(db: Database) async throws -> [FirstHalfDocumentRow] {
    let sql = try requireSQLDatabase(db)
    let rows = try await sql.raw("""
        SELECT \(ident: "doc_id") AS doc_id, \(ident: "edinet_code") AS edinet_code,
            \(ident: "sec_code") AS sec_code, \(ident: "doc_type_code") AS doc_type_code,
            \(ident: "period_start") AS period_start, \(ident: "period_end") AS period_end,
            \(ident: "submit_date_time") AS submit_date_time,
            \(ident: "doc_description") AS doc_description
        FROM \(ident: EdinetDocument.schema)
        WHERE \(ident: "ordinance_code") = \(bind: Api.ordinanceCompanyDisclosure)
            AND (\(ident: "doc_type_code") IN (\(binds: [Api.docTypeAnnualReport, Api.docTypeHalfYearReport]))
                OR (\(ident: "doc_type_code") = \(bind: Api.docTypeQuarterlyReport)
                    AND (\(ident: "doc_description") LIKE \(bind: "%第2四半期%")
                        OR (\(ident: "doc_description") NOT LIKE \(bind: "%第1四半期%")
                            AND \(ident: "doc_description") NOT LIKE \(bind: "%第3四半期%")))))
        """).all()
    return try rows.map { row in
        FirstHalfDocumentRow(
            docID: try row.decode(column: "doc_id", as: String.self),
            edinetCode: try row.decode(column: "edinet_code", as: String.self),
            secCode: try row.decode(column: "sec_code", as: String?.self),
            docTypeCode: try row.decode(column: "doc_type_code", as: String?.self) ?? "",
            periodStart: try row.decode(column: "period_start", as: String?.self),
            periodEnd: try row.decode(column: "period_end", as: String?.self),
            submitDateTime: try row.decode(column: "submit_date_time", as: String.self),
            docDescription: try row.decode(column: "doc_description", as: String?.self))
    }
}

/// 書類を上場の 4 桁コードごとにまとめる（`sec_code` が空なら EDINET コードから写す）。
func groupFirstHalfDocuments(
    _ rows: [FirstHalfDocumentRow], listedSecCodeByEdinetCode: [String: String]
) -> [String: FirstHalfCompanyDocuments] {
    var byCode: [String: FirstHalfCompanyDocuments] = [:]
    for row in rows {
        guard let code = listedIssuerCode(
            secCode: row.secCode, edinetCode: row.edinetCode,
            listedSecCodeByEdinetCode: listedSecCodeByEdinetCode)
        else { continue }
        var documents = byCode[code] ?? FirstHalfCompanyDocuments()
        if row.docTypeCode == Api.docTypeAnnualReport {
            let end = String((row.periodEnd ?? "").prefix(10))
            let start = String((row.periodStart ?? "").prefix(10))
            if !end.isEmpty, !start.isEmpty { documents.annualPeriodStarts[end] = start }
        } else {
            documents.filings.append(
                FirstHalfFiling(
                    docID: row.docID, docTypeCode: row.docTypeCode, periodStart: row.periodStart,
                    periodEnd: row.periodEnd, submitDateTime: row.submitDateTime,
                    docDescription: row.docDescription))
        }
        byCode[code] = documents
    }
    return byCode
}

/// EDINET に XBRL が無く（API が 404）取得できない半期報告書。対象に入れない（毎回の取得失敗を避ける）。
/// いずれも 2023 年に上場前の会社が提出した分（2026-12-21 に確認）:
/// 423A ライオン事務器 / 6695 キャストリコ（旧トリプルワン）/ 8303 SBI新生銀行 / 8729 ソニーフィナンシャルG / 9388 パパネッツ。
let firstHalfUnavailableDocIDs: Set<String> = [
    "S100R2Z9", "S100RHSP", "S100SAZI", "S100SC7Y", "S100SCW6",
]

/// 格納行ごとの上期の状態（年度の fy_end と `h1_doc_id`、`latest_h1.doc_id`）。
/// Postgres は JSONB から射影し、行全体（`response`）を転送しない。それ以外（テストの SQLite）は
/// 上期の書類がある社（`codes`）の行だけを読んで `FinancialsResponse.firstHalfState` で同じ形にする。
func storedFirstHalfStates(db: Database, codes: Set<String>) async throws -> [String: StoredFirstHalfState] {
    let sql = try requireSQLDatabase(db)
    guard sql.dialect.name == "postgresql" else {
        var states: [String: StoredFirstHalfState] = [:]
        let sortedCodes = codes.sorted()
        for start in stride(from: 0, to: sortedCodes.count, by: 500) {
            let chunk = Array(sortedCodes[start..<min(start + 500, sortedCodes.count)])
            let rows = try await CompanyFinancials.query(on: db).filter(\.$id ~~ chunk).all()
            for row in rows {
                guard let code = row.id else { continue }
                states[code] = row.response.firstHalfState
            }
        }
        return states
    }
    let rows = try await sql.raw("""
        SELECT \(ident: "code") AS code,
            \(ident: "response") -> 'latest_h1' ->> 'doc_id' AS latest_doc_id,
            (SELECT string_agg(
                    COALESCE(y.elem ->> 'fy_end', '') || '|' || COALESCE(y.elem ->> 'h1_doc_id', ''), ','
                    ORDER BY y.idx)
                FROM jsonb_array_elements(
                    CASE WHEN jsonb_typeof(\(ident: "response") -> 'years') = 'array'
                        THEN \(ident: "response") -> 'years' ELSE '[]'::jsonb END)
                    WITH ORDINALITY AS y(elem, idx)) AS years
        FROM \(ident: CompanyFinancials.schema)
        """).all()
    var states: [String: StoredFirstHalfState] = [:]
    for row in rows {
        let code = try row.decode(column: "code", as: String.self)
        states[code] = StoredFirstHalfState(
            years: parseStoredFirstHalfYears(try row.decode(column: "years", as: String?.self)),
            latestDocID: try row.decode(column: "latest_doc_id", as: String?.self))
    }
    return states
}

/// `fy_end|h1_doc_id` のカンマ区切り（SQL 射影）を年度の列へ戻す。空の doc_id は nil。
func parseStoredFirstHalfYears(_ packed: String?) -> [StoredFirstHalfState.Year] {
    guard let packed, !packed.isEmpty else { return [] }
    return packed.split(separator: ",", omittingEmptySubsequences: true).compactMap { item in
        let parts = item.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let fyEnd = String(parts.first ?? "")
        guard !fyEnd.isEmpty else { return nil }
        let docID = parts.count > 1 ? String(parts[1]) : ""
        return StoredFirstHalfState.Year(fyEnd: fyEnd, h1DocID: docID.isEmpty ? nil : docID)
    }
}

/// 格納行のある社について、まだ読んでいない上期の書類を読み、格納行へ足す。
/// `listedCodes` / `explicitCodes` は対象の絞り込み（nil は絞らない）。`priorityCodes` は処理順だけ。
/// `limit` は書類を読みに行く社数の上限。
func runFirstHalfIngest(
    db: Database, limit: Int?, listedCodes: Set<String>? = nil, explicitCodes: Set<String>? = nil,
    priorityCodes: Set<String> = [], logger: Logger? = nil, read: FirstHalfReader
) async throws -> FirstHalfIngestSummary {
    var unhealthyRetries = 0
    let listedSecByEdinet = await listedSecCodeByEdinetCode()
    let rows = try await withDbRetry(
        logger: logger, context: "上期の書類一覧", onRetry: { unhealthyRetries += 1 }
    ) {
        try await firstHalfDocumentRows(db: db)
    }
    let documents = groupFirstHalfDocuments(rows, listedSecCodeByEdinetCode: listedSecByEdinet)
    let states = try await withDbRetry(
        logger: logger, context: "上期の格納状態", onRetry: { unhealthyRetries += 1 }
    ) {
        try await storedFirstHalfStates(db: db, codes: Set(documents.keys))
    }

    var skipped = 0
    var candidates: [(code: String, targets: [FirstHalfTarget])] = []
    for code in states.keys.sorted() {
        if let listedCodes, !listedCodes.contains(code) { continue }
        if let explicitCodes, !explicitCodes.contains(code) { continue }
        guard let state = states[code], let companyDocuments = documents[code] else {
            skipped += 1
            continue
        }
        let targets = firstHalfTargets(
            stored: state, annualPeriodStarts: companyDocuments.annualPeriodStarts,
            filings: companyDocuments.filings.filter { !firstHalfUnavailableDocIDs.contains($0.docID) })
        if targets.isEmpty {
            skipped += 1
        } else {
            candidates.append((code, targets))
        }
    }
    let ordered = prioritized(candidates, codeOf: \.code, priorityCodes: priorityCodes)
    unhealthyRetries = 0

    var attempted = 0
    var failed = 0
    let stored = IngestCounter()
    try await DeferredWriteBuffer.run(db: db, label: "上期取り込み", logger: logger) { buffer in
        var progress = IngestProgress(
            label: "上期取り込み",
            total: limit.map { min($0, ordered.count) } ?? ordered.count,
            logger: logger)
        for candidate in ordered {
            progress.tick(attempted)
            if unhealthyRetries + buffer.retryCount >= Api.ingestDbUnhealthyRetryThreshold {
                logger?.error(
                    "DB接続が不安定なため 上期取り込み を中断します(残り\(ordered.count - attempted)社は次回スケジュールで再試行)"
                )
                break
            }
            if let limit, attempted >= limit { break }
            attempted += 1
            var readings:
                [(
                    target: FirstHalfTarget, sales: Double?, operatingProfit: Double?, netProfit: Double?,
                    currency: String?
                )] = []
            for target in candidate.targets {
                switch await read(target.filing) {
                case .values(let sales, let operatingProfit, let netProfit, let currency):
                    readings.append((target, sales, operatingProfit, netProfit, currency))
                case .failed:
                    logger?.warning(
                        "上期取り込み 書類を読めません: code=\(candidate.code) doc_id=\(target.filing.docID)")
                }
            }
            guard !readings.isEmpty else {
                failed += 1
                continue
            }
            let code = candidate.code
            let applied = readings
            try await buffer.add(context: "code=\(code)") { db in
                // 書き込み時点の行へ足す（同じ実行の financials ステージが行を組み直していても、その上に乗せる）。
                guard let row = try await CompanyFinancials.find(code, on: db) else { return }
                var response = row.response
                for reading in applied {
                    response.applyFirstHalf(
                        reading.target, sales: reading.sales,
                        operatingProfit: reading.operatingProfit, netProfit: reading.netProfit,
                        currency: reading.currency)
                }
                row.response = response
                try await row.update(on: db)
                stored.increment()
            }
        }
    }
    return FirstHalfIngestSummary(
        attempted: attempted, stored: stored.value, failed: failed, skipped: skipped)
}
