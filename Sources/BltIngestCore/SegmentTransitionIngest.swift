// 格納済み segment-v3 スナップショットから隣接年のつなぎを書く。
// 同じキーは行にしない。残りは決定論、決められないものは needs_review。

import BltStoreCore
import BlueTickerCore
import FluentKit
import Foundation
import Logging

/// 定期取り込みで、つなぎを書き直す会社を選ぶ期間。この時間内に segment の行が書かれた会社だけを読む。
/// 全社の payload を毎回読むと DB の転送量が大きい。途中で止まった回の分は、期間内の次の回が拾う。
let segmentTransitionLookbackSeconds: TimeInterval = 72 * 60 * 60

/// `listedCodes` のうち、`since` 以降に segment の行が書かれた会社。payload は転送しない。
func segmentTransitionUpdatedCodes(
    db: Database, listedCodes: Set<String>, since: Date, logger: Logger? = nil
) async throws -> Set<String> {
    let rows = try await withDbRetry(logger: logger, context: "company_segment_transitions 対象会社") {
        try await CompanyBreakdown.query(on: db)
            .filter(\.$axis == breakdownAxisSegment)
            .filter(\.$updatedAt >= since)
            .field(\.$id)
            .field(\.$code)
            .all()
    }
    return Set(rows.map(\.code)).intersection(listedCodes)
}

/// 渡した会社のつなぎを会社ごとに書く。DB 操作の再試行とタイムアウトは会社 1 社ごとに掛ける。
/// 全社のループ全体を 1 つの `withDbRetry`（1 試行 60 秒）で包むと、会社数が多いときに必ず
/// タイムアウトし、再試行も先頭からやり直しになって取り込みが毎回異常終了する。
/// 1 社の処理は、既存行との差分があるときだけ書き直すので、再試行しても結果は同じ。
func runSegmentTransitionIngest(
    db: Database, listedCodes: Set<String>, logger: Logger? = nil,
    judge: SegmentReorgJudge? = nil
) async throws {
    // 1 周目: 決定論のつなぎを会社ごとに書く（DB の読み書きだけ。LLM を挟まないので短時間に終わる）。
    var pendingByCode: [(code: String, items: [PendingReorg])] = []
    for code in listedCodes.sorted() {
        let pending = try await withDbRetry(
            logger: logger, context: "company_segment_transitions code=\(code)"
        ) {
            try await writeSegmentTransitions(code: code, db: db, logger: logger)
        }
        if !pending.isEmpty { pendingByCode.append((code, pending)) }
    }
    guard let judge, !pendingByCode.isEmpty else { return }
    // 2 周目: 書類の取得と Jev の呼び出しは長い。DB を触らずに判定し、書き込みは
    // DeferredWriteBuffer に積んでまとめて流す（Neon の compute を起こし続けない）。
    try await DeferredWriteBuffer.run(
        db: db, label: "company_segment_transitions 判定", logger: logger
    ) { buffer in
        for (code, pending) in pendingByCode {
            for item in pending {
                let judgement = await judge(item.question, item.previousDocID, item.docID)
                guard !judgement.isEmpty else { continue }
                if let basis = judgement.basis {
                    logger?.info(
                        "segment reorg basis",
                        metadata: [
                            "code": .string(code), "fy_end": .string(item.question.fyEnd),
                            "decision": .string(basis), "samples": .string(judgement.basisDetail),
                        ])
                }
                for verdict in judgement.verdicts {
                    logger?.info(
                        "segment reorg verdict",
                        metadata: [
                            "code": .string(code), "fy_end": .string(item.question.fyEnd),
                            "old": .string(verdict.oldKey), "new": .string(verdict.newKey ?? "-"),
                            "split": .string(verdict.splitKeys.joined(separator: ",")),
                            "decision": .string(verdict.decision), "samples": .string(verdict.detail),
                        ])
                }
                let fyEnd = item.question.fyEnd
                try await buffer.add(context: "company_segment_transitions successor code=\(code)") { db in
                    try await writeJudgement(judgement, code: code, fyEnd: fyEnd, db: db)
                }
            }
        }
    }
}

/// 移り先の判定（問い・前年の docID・当年の docID → 判定結果）。判定済みのものは問いに含めない。
typealias SegmentReorgJudge = @Sendable (
    SegmentReorgQuestion, String, String
) async -> SegmentReorgJudgement

private struct PendingReorg: Sendable {
    var question: SegmentReorgQuestion
    var previousDocID: String
    var docID: String
}

/// 同じ旧区分の判定の行（分割は複数行）があれば置き換える（再試行しても結果は同じ）。
private func writeJudgement(
    _ judgement: SegmentReorgJudgement, code: String, fyEnd: String, db: Database
) async throws {
    let stored = try await CompanySegmentTransition.query(on: db)
        .filter(\.$code == code)
        .filter(\.$fyEnd == fyEnd)
        .all()
        .filter { segmentTransitionSuccessorDecisions.contains($0.decision) }
    // 年のつなぎの行（同じ旧・新の組がありうる）と ID を分ける。
    func create(
        oldKey: String?, newKey: String?, suffix: String, decision: String, matched: String
    ) async throws {
        let model = CompanySegmentTransition(
            code: code, fyEnd: fyEnd, oldKey: oldKey, newKey: newKey)
        model.id =
            CompanySegmentTransition.compositeID(
                code: code, fyEnd: fyEnd, oldKey: oldKey, newKey: nil) + suffix
        model.decision = decision
        model.basis = segmentTransitionBasisJev
        model.matched = matched
        model.needsReview = decision == segmentTransitionDecisionSuccessorReview
            || decision == segmentTransitionDecisionBasisReview
        try await model.create(on: db)
    }
    for verdict in judgement.verdicts {
        for row in stored where row.oldKey == verdict.oldKey {
            try await row.delete(on: db)
        }
        let matched =
            verdict.classified
            ? segmentTransitionMatchedReorgClassified : segmentTransitionMatchedReorgCurrent
        if verdict.decision == segmentTransitionDecisionSuccessorSplit, !verdict.splitKeys.isEmpty {
            for key in verdict.splitKeys {
                try await create(
                    oldKey: verdict.oldKey, newKey: key, suffix: "#successor#\(key)",
                    decision: verdict.decision, matched: matched)
            }
        } else {
            try await create(
                oldKey: verdict.oldKey, newKey: verdict.newKey, suffix: "#successor",
                decision: verdict.decision, matched: matched)
        }
    }
    if let basis = judgement.basis {
        for row in stored where segmentTransitionBasisDecisions.contains(row.decision) {
            try await row.delete(on: db)
        }
        try await create(
            oldKey: nil, newKey: nil, suffix: "#basis", decision: basis,
            matched: segmentTransitionMatchedReorgClassified)
    }
}

/// 判定済みの行を問いから外す。採用した移り先は聞き直さない。決められない・終了・分割は、移り先の質問の版が
/// 今のものなら移り先は聞かず、分類の版が古ければ分類だけ聞く。切り方の変更は年に 1 回。
private func pendingQuestion(
    _ question: SegmentReorgQuestion, stored: [CompanySegmentTransition]
) -> SegmentReorgQuestion {
    var question = question
    let currentDestination = segmentTransitionMatchedReorgCurrent + "/"
    let verdicts = stored.filter {
        segmentTransitionSuccessorDecisions.contains($0.decision)
            && !segmentTransitionBasisDecisions.contains($0.decision)
    }
    var done: Set<String> = []
    var classifyOnly: Set<String> = []
    for row in verdicts {
        guard let key = row.oldKey else { continue }
        if row.decision == segmentTransitionDecisionSuccessor
            || row.matched == segmentTransitionMatchedReorgClassified
        {
            done.insert(key)
        } else if row.matched == segmentTransitionMatchedReorgCurrent
            || row.matched.hasPrefix(currentDestination)
        {
            classifyOnly.insert(key)
        }
    }
    let endedKeys = Set(
        verdicts.filter {
            $0.decision == segmentTransitionDecisionSuccessorNone && done.contains($0.oldKey ?? "")
        }.compactMap(\.oldKey))
    question.endedSales = question.old.filter { endedKeys.contains($0.key) }
        .compactMap(\.sales).reduce(0, +)
    question.classifyOnly = question.old.filter {
        classifyOnly.contains($0.key) && !done.contains($0.key)
    }
    question.old = question.old.filter {
        !done.contains($0.key) && !classifyOnly.contains($0.key)
    }
    let basis = stored.filter {
        segmentTransitionBasisDecisions.contains($0.decision)
            && $0.matched == segmentTransitionMatchedReorgClassified
    }
    question.asksBasis = basis.isEmpty
    question.basisChanged = basis.contains { $0.decision == segmentTransitionDecisionBasisChanged }
    return question
}

private func writeSegmentTransitions(
    code: String, db: Database, logger: Logger?
) async throws -> [PendingReorg] {
    // 年次応答（`loadStoredSegmentWaterfall`）と同じ年の並びでつなぐ。決算期ごとに 1 書類、
    // 公開面に出ない行は飛ばす。書類の提出順で隣を取ると、同じ期の書類が 2 つあるときに
    // 前年とのつなぎが消える。
    let years = Array(try await loadServableSegmentYears(code: code, db: db).reversed())
    guard years.count >= 2 else { return [] }
    var written = 0
    var pending: [PendingReorg] = []
    for index in years.indices.dropFirst() {
        let previous = years[index - 1]
        let current = years[index]
        let drafts = SegmentTransitionMatcher.match(
            oldRows: previous.payload.rows, newRows: current.payload.rows,
            fyEnd: current.fyEnd)
        let stored = try await CompanySegmentTransition.query(on: db)
            .filter(\.$code == code)
            .filter(\.$fyEnd == current.fyEnd)
            .all()
        let existing = stored.filter { !segmentTransitionSuccessorDecisions.contains($0.decision) }
        // 移り先の判定は残す。判定済みの組は聞き直さない。
        if let asked = SegmentWaterfall.reorgQuestion(
            fyEnd: current.fyEnd, previous: previous, payload: current.payload, transitions: drafts)
        {
            let question = pendingQuestion(asked, stored: stored)
            if !question.isEmpty {
                pending.append(
                    PendingReorg(
                        question: question, previousDocID: previous.docID, docID: current.docID))
            }
        }
        if sameTransitions(existing, drafts) { continue }
        for row in existing {
            try await row.delete(on: db)
        }
        for draft in drafts {
            let model = CompanySegmentTransition(
                code: code, fyEnd: draft.fyEnd, oldKey: draft.oldKey, newKey: draft.newKey)
            model.decision = draft.decision
            model.basis = draft.basis
            model.matched = draft.matched
            model.needsReview = draft.decision == segmentTransitionDecisionNeedsReview
            try await model.create(on: db)
        }
        written += 1
    }
    logger?.info(
        "segment transitions",
        metadata: [
            "code": .string(code), "pairs": .stringConvertible(years.count - 1),
            "rewritten": .stringConvertible(written),
        ])
    return pending
}

/// 格納済みの行と今回の判定が同じか。同じなら書き直さない（毎回の delete / insert を避ける）。
private func sameTransitions(
    _ existing: [CompanySegmentTransition], _ drafts: [SegmentTransitionDraft]
) -> Bool {
    guard existing.count == drafts.count else { return false }
    func signature(
        _ oldKey: String?, _ newKey: String?, _ decision: String, _ basis: String, _ matched: String
    ) -> String {
        [oldKey ?? "", newKey ?? "", decision, basis, matched].joined(separator: "\u{1F}")
    }
    let stored = existing.map {
        signature($0.oldKey, $0.newKey, $0.decision, $0.basis, $0.matched)
    }
    let fresh = drafts.map { signature($0.oldKey, $0.newKey, $0.decision, $0.basis, $0.matched) }
    return stored.sorted() == fresh.sorted()
}
