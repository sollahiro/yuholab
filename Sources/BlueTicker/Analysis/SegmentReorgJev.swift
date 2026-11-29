// 再編で、名称と金額では移り先が決まらない旧区分の「主な移り先」を、有報のセグメント注記の記載から Jev に判定させる。
// 旧区分 1 つにつき 1 問。選択肢は新区分と「決められない」。区分名の似ていることは根拠にしない。
// 段階: Api.openrouterReorgModels（liquid/d1.2 → liquid/d1.2-ultra）の順に聞き、
// 3 回一致・中央値 0.85（`destinationThreshold`）を満たして新区分を選べた段階で止める。どの段階でも選べなければ
// 「決められない」にする。理由と切り方の質問は 0.9 のまま。
// 再編年ごとに 1 回、まず区分の切り方（事業別・地域別など）を変えたかを聞く。
// 「決められない」旧区分だけ、後段で理由（終了・分割）を聞く。切り方を変えた年は理由を聞かない。
// 移り先の質問と採用の基準は変えない。
// 取り込みのときだけ呼ぶ（配信の経路では呼ばない）。

import Foundation

/// 判定する再編 1 年分。`old` は聞く旧区分、`new` は当年の新区分。
public struct SegmentReorgQuestion: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public var key: String
        public var label: String
        /// 旧区分は前年の有報の外部売上、新区分は当年の外部売上。
        public var sales: Double?
        /// 新区分の前年（当年の有報での組替後）の外部売上。旧区分では nil。
        public var priorSales: Double?

        public init(key: String, label: String, sales: Double? = nil, priorSales: Double? = nil) {
            self.key = key
            self.label = label
            self.sales = sales
            self.priorSales = priorSales
        }
    }

    public var fyEnd: String
    public var old: [Segment]
    public var new: [Segment]
    /// 前年の有報の区分（金額つき）の全体。聞かない旧区分も含む。
    public var allOld: [Segment]

    /// 移り先の判定は済み（決められない）で、理由の分類だけ聞く旧区分。
    public var classifyOnly: [Segment] = []
    /// この年の区分の切り方の変更を聞くか。
    public var asksBasis = false
    /// 判定済みの「切り方を変えた」年。
    public var basisChanged = false
    /// 前年の有報の報告セグメントの外部売上の合計。1 区分でも無ければ nil。
    public var filedTotal: Double?
    /// 当年の有報の前年の値（組替後）の合計。1 区分でも無ければ nil。
    public var restatedTotal: Double?
    /// 判定済みの「終了」の旧区分の売上の合計。
    public var endedSales: Double = 0

    public init(
        fyEnd: String, old: [Segment], new: [Segment], allOld: [Segment]? = nil,
        filedTotal: Double? = nil, restatedTotal: Double? = nil
    ) {
        self.fyEnd = fyEnd
        self.old = old
        self.new = new
        self.allOld = allOld ?? old
        self.filedTotal = filedTotal
        self.restatedTotal = restatedTotal
    }

    /// 聞くことが残っているか。
    public var isEmpty: Bool { old.isEmpty && classifyOnly.isEmpty && !asksBasis }
}

/// 旧区分 1 つの判定結果。`newKey` は主な移り先（決められないときは nil）。
/// `decision` は `segmentTransitionDecisionSuccessor`（移り先が決まった）、`…SuccessorNone`（終了）、
/// `…SuccessorSplit`（主な移り先が無く分かれた。`splitKeys` は分かった行き先）、`…SuccessorReview`（決められない）。
public struct SegmentReorgVerdict: Equatable, Sendable {
    public var oldKey: String
    public var newKey: String?
    public var decision: String
    /// 各段の 3 回の選択と確率（ログ用。保存しない）。
    public var detail: String
    /// 分割の行き先（2 区分以上が確かめられたときだけ。それ以外は空）。
    public var splitKeys: [String]
    /// 理由の分類まで済んだか。false の「決められない」は次回に分類だけ聞く。
    public var classified: Bool

    public init(
        oldKey: String, newKey: String?, decision: String, detail: String = "",
        splitKeys: [String] = [], classified: Bool = false
    ) {
        self.oldKey = oldKey
        self.newKey = newKey
        self.decision = decision
        self.detail = detail
        self.splitKeys = splitKeys
        self.classified = classified
    }

    /// ログ用の `detail` は比べない。
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.oldKey == rhs.oldKey && lhs.newKey == rhs.newKey && lhs.decision == rhs.decision
            && lhs.splitKeys == rhs.splitKeys && lhs.classified == rhs.classified
    }
}

/// 再編 1 年分の判定結果。
public struct SegmentReorgJudgement: Sendable {
    public var verdicts: [SegmentReorgVerdict]
    /// 切り方の変更の判定（`segmentTransitionDecisionBasis*`）。聞かなかった・届かなかったときは nil。
    public var basis: String?
    /// 切り方の質問の 3 回の記録（ログ用）。
    public var basisDetail: String

    public init(verdicts: [SegmentReorgVerdict], basis: String? = nil, basisDetail: String = "") {
        self.verdicts = verdicts
        self.basis = basis
        self.basisDetail = basisDetail
    }

    public var isEmpty: Bool { verdicts.isEmpty && basis == nil }
}

/// Jev に渡す 1 問と根拠。
struct SegmentReorgPair: Sendable {
    var fyEnd: String
    var oldLabel: String
    var filedOld: [SegmentReorgQuestion.Segment]
    var currentNew: [SegmentReorgQuestion.Segment]
    var previousFilingText: String
    var currentFilingText: String
}

protocol SegmentReorgDeciding: Sendable {
    /// `model` で 1 回聞く。選択肢は新区分のキーと `SegmentReorgJev.cannotDecide`。
    func chooseDestination(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample

    /// 移り先が決められない旧区分の理由を 1 回聞く。
    func chooseReason(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample

    /// 分かれた旧区分の事業を受け継いだかを、新区分ごとに 1 回の呼び出しで聞く。届かなければ nil。
    func chooseRecipients(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> [String: JevChoiceAggregate.Sample]?

    /// 区分の切り方を変えたかを 1 回聞く（`pair.oldLabel` は使わない）。
    func chooseBasis(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample
}

enum SegmentReorgJev {
    static let question = "segment_reorg_destination"
    static let cannotDecide = "cannot_decide"
    /// 移り先を採る確率の中央値の下限。60 社の試行の記録で、0.85 で増える採用のうち線になるものに
    /// 明らかな誤りが無かったので、他の注記の判定（0.9）より下げている。
    static let destinationThreshold = 0.85
    static let jevPolicy = JevDecisionPolicy(
        kind: .select,
        question: question,
        noneOfTheseKey: cannotDecide,
        confidenceThreshold: destinationThreshold)

    static let reasonQuestion = "segment_reorg_reason"
    static let ended = "ended"
    static let split = "split"
    static let basisQuestion = "segment_reorg_basis"
    static let basisChanged = "changed"
    static let basisUnchanged = "unchanged"
    static let received = "received"
    static let notReceived = "not_received"
    /// 終了とする旧区分の売上が、前年の合計から組替後の前年の合計を引いた差で説明できる下限（丸めの幅）。
    static let endedGapShare = 0.95

    static func policy(_ question: String, noneOfThese: String?) -> JevDecisionPolicy {
        JevDecisionPolicy(
            kind: .select, question: question, noneOfTheseKey: noneOfThese,
            confidenceThreshold: SegmentNoteDecision.applyProbabilityThreshold)
    }

    /// 段階を順に聞いた結果。`chosen` は 3 回一致で基準を満たした選択肢（決められないは nil）。
    struct Staged {
        var chosen: String?
        /// 呼び出しが 1 回でも失敗したか。
        var incomplete: Bool
        var detail: [String]
    }

    static func staged(
        name: String, policy: JevDecisionPolicy, options: [String], models: [String],
        sample: @escaping @Sendable (String) async -> JevChoiceAggregate.Sample
    ) async -> Staged {
        var out = Staged(chosen: nil, incomplete: false, detail: [])
        for model in models {
            let result = await JevDecisionSampler.decide(policy: policy, options: options) {
                await sample(model)
            }
            if result.calls.contains(where: { $0.selected == nil }) { out.incomplete = true }
            out.detail.append(
                "\(name)\(model): "
                    + result.calls.map {
                        ($0.selected ?? "failed") + "@"
                            + ($0.probability.map { String(format: "%.2f", $0) } ?? "-")
                    }.joined(separator: ","))
            if case .accepted(let key) = result.status, key != cannotDecide {
                out.chosen = key
                break
            }
        }
        return out
    }

    /// 聞く旧区分すべてを判定する。呼び出しに届かなかった旧区分は結果に含めない（次回に聞き直す）。
    static func judge(
        _ question: SegmentReorgQuestion, previousFilingText: String, currentFilingText: String,
        decider: any SegmentReorgDeciding, models: [String] = Api.openrouterReorgModels
    ) async -> SegmentReorgJudgement {
        func pair(_ oldLabel: String) -> SegmentReorgPair {
            SegmentReorgPair(
                fyEnd: question.fyEnd, oldLabel: oldLabel,
                filedOld: question.allOld, currentNew: question.new,
                previousFilingText: previousFilingText, currentFilingText: currentFilingText)
        }
        // 切り方の変更を先に聞く。変えた年は理由を聞かない（区分の切り口が違うので、終了・分割の問いに意味がない）。
        var basis: String?
        var basisDetail = ""
        if question.asksBasis {
            let options = [basisChanged, basisUnchanged, cannotDecide]
            let pair = pair("")
            let result = await staged(
                name: "basis ", policy: policy(basisQuestion, noneOfThese: cannotDecide),
                options: options, models: models
            ) { model in
                await decider.chooseBasis(pair, options: options, model: model)
            }
            basisDetail = result.detail.joined(separator: " | ")
            switch result.chosen {
            case basisChanged: basis = segmentTransitionDecisionBasisChanged
            case basisUnchanged: basis = segmentTransitionDecisionBasisUnchanged
            default: basis = result.incomplete ? nil : segmentTransitionDecisionBasisReview
            }
        }
        let changed = question.basisChanged || basis == segmentTransitionDecisionBasisChanged
        // 切り方の質問が届かなかった年は、理由を次の回に回す。
        let basisPending = question.asksBasis && basis == nil
        /// 移り先の決まらない旧区分の理由。聞けない・届かないときは nil（次回に分類だけ聞く）。
        func reason(_ oldKey: String, _ oldLabel: String) async -> SegmentReorgVerdict? {
            if changed {
                return SegmentReorgVerdict(
                    oldKey: oldKey, newKey: nil, decision: segmentTransitionDecisionSuccessorReview,
                    detail: "reason skipped: basis changed", classified: true)
            }
            if basisPending { return nil }
            return await classify(oldKey, pair: pair(oldLabel), decider: decider, models: models)
        }
        let options = question.new.map(\.key) + [cannotDecide]
        var verdicts: [SegmentReorgVerdict] = []
        for old in question.old {
            let pair = pair(old.label)
            let destination = await staged(
                name: "", policy: jevPolicy, options: options, models: models
            ) { model in
                await decider.chooseDestination(pair, options: options, model: model)
            }
            if let chosen = destination.chosen {
                verdicts.append(
                    SegmentReorgVerdict(
                        oldKey: old.key, newKey: chosen, decision: segmentTransitionDecisionSuccessor,
                        detail: destination.detail.joined(separator: " | ")))
                continue
            }
            // 呼び出しが 1 回でも失敗した（混雑・接続エラー）のに移り先が決まらなかった旧区分は保存しない。
            // 「決められない」を保存すると、失敗が原因でも聞き直されなくなる。
            guard !destination.incomplete else { continue }
            var verdict = await reason(old.key, old.label)
                ?? SegmentReorgVerdict(
                    oldKey: old.key, newKey: nil, decision: segmentTransitionDecisionSuccessorReview)
            verdict.detail = (destination.detail + [verdict.detail]).filter { !$0.isEmpty }
                .joined(separator: " | ")
            verdicts.append(verdict)
        }
        for old in question.classifyOnly {
            if let verdict = await reason(old.key, old.label) { verdicts.append(verdict) }
        }
        verdicts = checkingEnds(verdicts, question: question)
        return SegmentReorgJudgement(verdicts: verdicts, basis: basis, basisDetail: basisDetail)
    }

    /// 「決められない」旧区分の理由。呼び出しが失敗して決まらなければ nil（次回に分類だけ聞く）。
    private static func classify(
        _ oldKey: String, pair: SegmentReorgPair, decider: any SegmentReorgDeciding, models: [String]
    ) async -> SegmentReorgVerdict? {
        let options = [ended, split, cannotDecide]
        let reason = await staged(
            name: "reason ", policy: policy(reasonQuestion, noneOfThese: cannotDecide),
            options: options, models: models
        ) { model in
            await decider.chooseReason(pair, options: options, model: model)
        }
        var verdict = SegmentReorgVerdict(
            oldKey: oldKey, newKey: nil, decision: segmentTransitionDecisionSuccessorReview,
            detail: reason.detail.joined(separator: " | "), classified: true)
        switch reason.chosen {
        case ended:
            verdict.decision = segmentTransitionDecisionSuccessorNone
        case split:
            guard let recipients = await recipients(pair: pair, decider: decider, models: models)
            else { return nil }
            verdict.decision = segmentTransitionDecisionSuccessorSplit
            verdict.splitKeys = recipients.keys
            verdict.detail = (reason.detail + recipients.detail).joined(separator: " | ")
        default:
            if reason.incomplete { return nil }
        }
        return verdict
    }

    /// 分かれた行き先。新区分ごとに 3 回一致・基準以上の「受け継いだ」を集め、2 区分以上になった段で止める。
    /// どの段でも 2 区分に満たなければ空。呼び出しが失敗して 2 区分に満たなければ nil。
    private static func recipients(
        pair: SegmentReorgPair, decider: any SegmentReorgDeciding, models: [String]
    ) async -> (keys: [String], detail: [String])? {
        let options = pair.currentNew.map(\.key)
        let yesNo = [received, notReceived]
        var detail: [String] = []
        var incomplete = false
        for model in models {
            let calls = await JevDecisionSampler.collect {
                await decider.chooseRecipients(pair, options: options, model: model)
            }
            // 呼び出しの失敗も、一部の区分の答えの欠けも、次回に聞き直す。
            if calls.contains(where: { call in
                call == nil || options.contains { call?[$0]?.selected == nil }
            }) {
                incomplete = true
            }
            var keys: [String] = []
            for key in options {
                let samples = calls.map {
                    $0?[key]
                        ?? JevChoiceAggregate.Sample(
                            selected: nil, probability: nil, options: yesNo, model: model)
                }
                let result = JevDecision.evaluate(
                    policy: policy(key, noneOfThese: nil), samples: samples, options: yesNo,
                    sentences: [])
                detail.append(
                    "recipient \(model) \(key): "
                        + samples.map {
                            ($0.selected ?? "failed") + "@"
                                + ($0.probability.map { String(format: "%.2f", $0) } ?? "-")
                        }.joined(separator: ","))
                if case .accepted(let choice) = result.status, choice == received { keys.append(key) }
            }
            if keys.count >= 2 { return (keys, detail) }
        }
        return incomplete ? nil : ([], detail)
    }

    /// 終了は金額の裏付けがあるときだけ採る。前年の有報の合計から、当年の有報の前年の合計を引いた差が、
    /// 終了とした旧区分の売上の合計に満たない（その売上が当年の区分の前年の値に残っている）なら「決められない」にする。
    static func checkingEnds(
        _ verdicts: [SegmentReorgVerdict], question: SegmentReorgQuestion
    ) -> [SegmentReorgVerdict] {
        let ends = Set(
            verdicts.filter { $0.decision == segmentTransitionDecisionSuccessorNone }.map(\.oldKey))
        guard !ends.isEmpty else { return verdicts }
        let sales = (question.old + question.classifyOnly)
            .filter { ends.contains($0.key) }.compactMap(\.sales).reduce(question.endedSales, +)
        if let filed = question.filedTotal, let restated = question.restatedTotal,
            filed - restated >= sales * endedGapShare
        {
            return verdicts
        }
        return verdicts.map { verdict in
            guard ends.contains(verdict.oldKey),
                verdict.decision == segmentTransitionDecisionSuccessorNone
            else { return verdict }
            var rejected = verdict
            rejected.decision = segmentTransitionDecisionSuccessorReview
            rejected.detail += " | ended rejected by restated totals"
            return rejected
        }
    }
}

struct OpenRouterSegmentReorgDecider: SegmentReorgDeciding {
    let client: any DecisionsCompleting

    func chooseDestination(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample {
        var presented = pair.currentNew.map {
            JevPresentedCandidate(key: $0.key, criterion: $0.label)
        }
        presented.append(
            JevPresentedCandidate(
                key: SegmentReorgJev.cannotDecide,
                criterion: "the notes do not show which new segment received most of it"))
        let instructions = """
            A Japanese company reorganized its reportable segments. Decide which of the current-year \
            segments received the largest part of the business that old_segment ran in the previous \
            year. Use the two segment notes (what each segment sells, the subsidiaries that run it, \
            and the description of the change) and the three lists of segment names and sales: the \
            previous-year segments as filed, the current-year segments, and the current-year \
            segments' prior-year sales restated on the new basis. Names alone are not evidence; a \
            similar name does not decide the answer. Answer cannot_decide when the notes do not \
            show it.
            """
        return await choose(
            SegmentReorgJev.question, instructions: instructions, candidates: presented,
            state: state(pair, includesOldSegment: true), options: options, model: model)
    }

    func chooseReason(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample {
        let presented = [
            JevPresentedCandidate(
                key: SegmentReorgJev.ended,
                criterion: "the business left the company's reportable segments (for example it was "
                    + "disposed of or discontinued), so no current-year segment received most of it"),
            JevPresentedCandidate(
                key: SegmentReorgJev.split,
                criterion: "the business was divided among two or more current-year segments and no "
                    + "single one of them clearly received the largest part"),
            JevPresentedCandidate(
                key: SegmentReorgJev.cannotDecide,
                criterion: "the notes do not show either of these"),
        ]
        let instructions = """
            A Japanese company reorganized its reportable segments, and no single current-year segment \
            could be identified as the main destination of the business that old_segment ran in the \
            previous year. Decide why, using only what the two segment notes and the three lists of \
            segment names and sales show. Answer cannot_decide when they show neither reason.
            """
        return await choose(
            SegmentReorgJev.reasonQuestion, instructions: instructions, candidates: presented,
            state: state(pair, includesOldSegment: true), options: options, model: model)
    }

    func chooseRecipients(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> [String: JevChoiceAggregate.Sample]? {
        // 新区分ごとに 1 問。質問キーは通し番号にして、区分キーへ戻す。
        var questions: [String: Any] = [:]
        var segmentKeys: [String: String] = [:]
        for (index, segment) in pair.currentNew.enumerated() where options.contains(segment.key) {
            let name = "segment_reorg_recipient_\(index)"
            segmentKeys[name] = segment.key
            questions[name] = OpenRouterDecisionsCodec.choiceQuestion(
                instructions: """
                    A Japanese company reorganized its reportable segments. Did the current-year \
                    segment named \(segment.label) receive part of the business that old_segment ran \
                    in the previous year? Use only what the two segment notes and the three lists of \
                    segment names and sales show. Names alone are not evidence.
                    """,
                criteria: [
                    SegmentReorgJev.received: "the notes show that it received part of that business",
                    SegmentReorgJev.notReceived: "the notes do not show that it did",
                ])
        }
        guard let body = OpenRouterDecisionsCodec.requestJSON(
            model: model, state: state(pair, includesOldSegment: true), questions: questions),
            let data = await send(body)
        else { return nil }
        let answers = OpenRouterDecisionsCodec.answers(from: data)
        let yesNo = [SegmentReorgJev.received, SegmentReorgJev.notReceived]
        return Dictionary(
            uniqueKeysWithValues: segmentKeys.map { name, key in
                (key, sample(answers[name]?.choice, options: yesNo, model: model))
            })
    }

    func chooseBasis(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample {
        let presented = [
            JevPresentedCandidate(
                key: SegmentReorgJev.basisChanged,
                criterion: "the kind of criterion that divides the segments changed (for example from "
                    + "products or businesses to regions or to customer markets)"),
            JevPresentedCandidate(
                key: SegmentReorgJev.basisUnchanged,
                criterion: "the same kind of criterion is used; segments were only renamed, merged, "
                    + "split, added, removed or moved"),
            JevPresentedCandidate(
                key: SegmentReorgJev.cannotDecide, criterion: "the notes do not show it"),
        ]
        let instructions = """
            A Japanese company reorganized its reportable segments. Decide whether it changed the \
            kind of criterion by which it divides its segments between the previous year and the \
            current year, using only what the two segment notes and the lists of segment names show.
            """
        return await choose(
            SegmentReorgJev.basisQuestion, instructions: instructions, candidates: presented,
            state: state(pair, includesOldSegment: false), options: options, model: model)
    }

    private func state(_ pair: SegmentReorgPair, includesOldSegment: Bool) -> [String: Any] {
        func list(_ segments: [SegmentReorgQuestion.Segment], prior: Bool) -> [[String: Any]] {
            segments.map { segment in
                var row: [String: Any] = ["name": segment.label]
                row["sales_yen"] = segment.sales.map(breakdownJSONAmount) ?? NSNull()
                if prior { row["prior_year_sales_yen"] = segment.priorSales.map(breakdownJSONAmount) ?? NSNull() }
                return row
            }
        }
        var state: [String: Any] = [
            "fy_end": pair.fyEnd,
            "previous_year_segments_as_filed": list(pair.filedOld, prior: false),
            "current_year_segments": list(pair.currentNew, prior: true),
            "previous_year_segment_note": pair.previousFilingText,
            "current_year_segment_note": pair.currentFilingText,
        ]
        if includesOldSegment { state["old_segment"] = pair.oldLabel }
        return state
    }

    private func send(_ body: Data) async -> Data? {
        await JevDecisionTransport.decide(
            client: client, requestJSON: body,
            retries: SegmentReorgJev.jevPolicy.transportRetries,
            onFailure: "SegmentReorgJev: Jev呼び出し失敗")
    }

    private func choose(
        _ question: String, instructions: String, candidates: [JevPresentedCandidate],
        state: [String: Any], options: [String], model: String
    ) async -> JevChoiceAggregate.Sample {
        guard let body = JevDecisionRequest.json(
            model: model, question: question, instructions: instructions, candidates: candidates,
            state: state),
            let data = await send(body)
        else { return sample(nil, options: options, model: model) }
        return sample(
            OpenRouterDecisionsCodec.answers(from: data)[question]?.choice, options: options,
            model: model)
    }

    private func sample(
        _ choice: (selected: String, probabilities: [String: Double], confidence: Double?)?,
        options: [String], model: String
    ) -> JevChoiceAggregate.Sample {
        guard let choice else {
            return JevChoiceAggregate.Sample(
                selected: nil, probability: nil, options: options, model: model)
        }
        return JevChoiceAggregate.Sample(
            selected: choice.selected,
            probability: OpenRouterSegmentNoteDecider.selectedProbability(
                selected: choice.selected, probabilities: choice.probabilities),
            probabilities: choice.probabilities, options: options, model: model)
    }
}
