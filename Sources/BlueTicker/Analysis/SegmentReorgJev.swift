// 再編で、名称と金額では移り先が決まらない旧区分の「主な移り先」を、有報のセグメント注記の記載から Jev に判定させる。
// 旧区分 1 つにつき 1 問。選択肢は新区分と「決められない」。区分名の似ていることは根拠にしない。
// 段階: Api.openrouterReorgModels（liquid/d1.2 → liquid/d1.2-ultra）の順に聞き、
// 3 回一致・0.9 を満たして新区分を選べた段階で止める。どの段階でも選べなければ「決められない」にする。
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
    /// この再編年の「区分の切り方を変えたか」をまだ判定していないとき true（年ごとに 1 回聞く）。
    public var askAxis: Bool

    public init(
        fyEnd: String, old: [Segment], new: [Segment], allOld: [Segment]? = nil, askAxis: Bool = false
    ) {
        self.fyEnd = fyEnd
        self.old = old
        self.new = new
        self.allOld = allOld ?? old
        self.askAxis = askAxis
    }
}

/// 判定結果 1 件。旧区分ごとの結果と、再編年ごとの「区分の切り方」の結果（`oldKey` が `SegmentReorgJev.axisKey`）がある。
/// `newKey` は主な移り先（決められないとき・移っていないときは nil）。
/// `decision` は `segmentTransitionDecisionSuccessor`（移り先が決まった）、`…SuccessorNone`（売却・廃止で移っていない）、
/// `…SuccessorReview`（決められない）、年の結果は `…AxisChanged` / `…AxisSame` / `…AxisReview`。
public struct SegmentReorgVerdict: Equatable, Sendable {
    public var oldKey: String
    public var newKey: String?
    public var decision: String
    /// 各段の 3 回の選択と確率（ログ用。保存しない）。
    public var detail: String

    public init(oldKey: String, newKey: String?, decision: String, detail: String = "") {
        self.oldKey = oldKey
        self.newKey = newKey
        self.decision = decision
        self.detail = detail
    }

    /// ログ用の `detail` は比べない。
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.oldKey == rhs.oldKey && lhs.newKey == rhs.newKey && lhs.decision == rhs.decision
    }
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
    /// `model` で 1 回聞く。選択肢は `SegmentReorgJev.axisChanged` / `axisSame` / `cannotDecide`。
    func chooseAxis(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample
}

enum SegmentReorgJev {
    static let question = "segment_reorg_destination"
    static let axisQuestion = "segment_reorg_axis"
    static let cannotDecide = "cannot_decide"
    /// 旧区分の事業を売却・廃止して、当年のどの区分にも主な部分が移っていない。
    static let divested = "divested"
    static let axisChanged = "axis_changed"
    static let axisSame = "same_axis"
    /// 再編年ごとの結果を入れる行の旧区分キー（旧区分ではない印）。
    static let axisKey = segmentReorgAxisVerdictKey
    /// 売却・廃止が金額と矛盾しない上限: 新区分の前年（組替後）の売上の合計が、旧区分の合計の何割以上なら
    /// 旧区分の事業は残っている（売却・廃止ではない）とみなす。
    static let divestedRetainedShare = 0.98
    static let jevPolicy = JevDecisionPolicy(
        kind: .select,
        question: question,
        noneOfTheseKey: cannotDecide,
        confidenceThreshold: SegmentNoteDecision.applyProbabilityThreshold)
    static let axisPolicy = JevDecisionPolicy(
        kind: .select,
        question: axisQuestion,
        noneOfTheseKey: cannotDecide,
        confidenceThreshold: SegmentNoteDecision.applyProbabilityThreshold)

    /// 段階（モデルの順）で聞き、3 回一致・0.9 を満たして `cannotDecide` 以外が選べた段階で止める。
    /// `incomplete` は、どれかの呼び出しが失敗した（混雑・接続エラー）こと。
    private static func cascade(
        policy: JevDecisionPolicy, options: [String], models: [String],
        ask: @escaping @Sendable (String) async -> JevChoiceAggregate.Sample
    ) async -> (chosen: String?, incomplete: Bool, detail: String) {
        var incomplete = false
        var chosen: String?
        var detail: [String] = []
        for model in models {
            let result = await JevDecisionSampler.decide(policy: policy, options: options) {
                await ask(model)
            }
            if result.calls.contains(where: { $0.selected == nil }) { incomplete = true }
            detail.append(
                "\(model): "
                    + result.calls.map {
                        ($0.selected ?? "failed") + "@"
                            + ($0.probability.map { String(format: "%.2f", $0) } ?? "-")
                    }.joined(separator: ","))
            if case .accepted(let key) = result.status, key != cannotDecide {
                chosen = key
                break
            }
        }
        return (chosen, incomplete, detail.joined(separator: " | "))
    }

    /// 売却・廃止の答えを、金額と照らす。新区分の前年（組替後）の売上の合計が旧区分の合計とほぼ同じなら、
    /// 旧区分の事業はどこかに残っているので、売却・廃止とは採らない。
    static func divestedContradictsAmounts(_ question: SegmentReorgQuestion) -> Bool {
        let oldTotal = question.allOld.compactMap(\.sales).reduce(0, +)
        let restated = question.new.compactMap(\.priorSales)
        guard oldTotal > 0, restated.count == question.new.count else { return false }
        return restated.reduce(0, +) >= oldTotal * divestedRetainedShare
    }

    /// 聞く旧区分すべてを判定する。呼び出しに届かなかった旧区分は結果に含めない（次回に聞き直す）。
    /// `askAxis` のときは、先にその年の区分の切り方を聞く。切り方が変わった年は、旧区分の移り先を聞かない。
    static func judge(
        _ question: SegmentReorgQuestion, previousFilingText: String, currentFilingText: String,
        decider: any SegmentReorgDeciding, models: [String] = Api.openrouterReorgModels
    ) async -> [SegmentReorgVerdict] {
        var verdicts: [SegmentReorgVerdict] = []
        if question.askAxis {
            let pair = SegmentReorgPair(
                fyEnd: question.fyEnd, oldLabel: "",
                filedOld: question.allOld, currentNew: question.new,
                previousFilingText: previousFilingText, currentFilingText: currentFilingText)
            let options = [axisChanged, axisSame, cannotDecide]
            let outcome = await cascade(policy: axisPolicy, options: options, models: models) { model in
                await decider.chooseAxis(pair, options: options, model: model)
            }
            if outcome.chosen != nil || !outcome.incomplete {
                let decision: String
                switch outcome.chosen {
                case axisChanged: decision = segmentTransitionDecisionAxisChanged
                case axisSame: decision = segmentTransitionDecisionAxisSame
                default: decision = segmentTransitionDecisionAxisReview
                }
                verdicts.append(
                    SegmentReorgVerdict(
                        oldKey: axisKey, newKey: nil, decision: decision, detail: outcome.detail))
                if decision == segmentTransitionDecisionAxisChanged { return verdicts }
            }
        }
        let options = question.new.map(\.key) + [divested, cannotDecide]
        for old in question.old {
            let pair = SegmentReorgPair(
                fyEnd: question.fyEnd, oldLabel: old.label,
                filedOld: question.allOld, currentNew: question.new,
                previousFilingText: previousFilingText, currentFilingText: currentFilingText)
            let outcome = await cascade(policy: jevPolicy, options: options, models: models) { model in
                await decider.chooseDestination(pair, options: options, model: model)
            }
            var chosen = outcome.chosen
            if chosen == divested, divestedContradictsAmounts(question) { chosen = nil }
            // 呼び出しが 1 回でも失敗した（混雑・接続エラー）のに結果が決まらなかった旧区分は保存しない。
            // 「決められない」を保存すると、失敗が原因でも聞き直されなくなる。
            guard chosen != nil || !outcome.incomplete else { continue }
            let decision: String
            switch chosen {
            case nil: decision = segmentTransitionDecisionSuccessorReview
            case divested: decision = segmentTransitionDecisionSuccessorNone
            default: decision = segmentTransitionDecisionSuccessor
            }
            verdicts.append(
                SegmentReorgVerdict(
                    oldKey: old.key, newKey: decision == segmentTransitionDecisionSuccessor ? chosen : nil,
                    decision: decision, detail: outcome.detail))
        }
        return verdicts
    }
}

struct OpenRouterSegmentReorgDecider: SegmentReorgDeciding {
    let client: any DecisionsCompleting

    private static func list(
        _ segments: [SegmentReorgQuestion.Segment], prior: Bool
    ) -> [[String: Any]] {
        segments.map { segment in
            var row: [String: Any] = ["name": segment.label]
            row["sales_yen"] = segment.sales.map(breakdownJSONAmount) ?? NSNull()
            if prior { row["prior_year_sales_yen"] = segment.priorSales.map(breakdownJSONAmount) ?? NSNull() }
            return row
        }
    }

    private func sample(
        question: String, instructions: String, candidates: [JevPresentedCandidate],
        state: [String: Any], options: [String], model: String
    ) async -> JevChoiceAggregate.Sample {
        let unavailable = JevChoiceAggregate.Sample(
            selected: nil, probability: nil, options: options, model: model)
        guard let body = JevDecisionRequest.json(
            model: model, question: question,
            instructions: instructions, candidates: candidates, state: state)
        else { return unavailable }
        guard let data = await JevDecisionTransport.decide(
            client: client, requestJSON: body,
            retries: SegmentReorgJev.jevPolicy.transportRetries,
            onFailure: "SegmentReorgJev: Jev呼び出し失敗")
        else { return unavailable }
        guard let choice = OpenRouterDecisionsCodec.answers(from: data)[question]?.choice
        else { return unavailable }
        return JevChoiceAggregate.Sample(
            selected: choice.selected,
            probability: OpenRouterSegmentNoteDecider.selectedProbability(
                selected: choice.selected, probabilities: choice.probabilities),
            probabilities: choice.probabilities, options: options, model: model)
    }

    private func state(_ pair: SegmentReorgPair, includeOld: Bool) -> [String: Any] {
        var state: [String: Any] = [
            "fy_end": pair.fyEnd,
            "previous_year_segments_as_filed": Self.list(pair.filedOld, prior: false),
            "current_year_segments": Self.list(pair.currentNew, prior: true),
            "previous_year_segment_note": pair.previousFilingText,
            "current_year_segment_note": pair.currentFilingText,
        ]
        if includeOld { state["old_segment"] = pair.oldLabel }
        return state
    }

    func chooseDestination(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample {
        var presented = pair.currentNew.map {
            JevPresentedCandidate(key: $0.key, criterion: $0.label)
        }
        presented.append(
            JevPresentedCandidate(
                key: SegmentReorgJev.divested,
                criterion:
                    "the business of old_segment was sold, closed or discontinued, so no current segment took most of it"
            ))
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
            similar name does not decide the answer. Answer divested only when the notes say the \
            business was sold, closed or discontinued. Answer cannot_decide when the notes do not \
            show it, including when the business was split about evenly across several segments.
            """
        return await sample(
            question: SegmentReorgJev.question, instructions: instructions, candidates: presented,
            state: state(pair, includeOld: true), options: options, model: model)
    }

    func chooseAxis(
        _ pair: SegmentReorgPair, options: [String], model: String
    ) async -> JevChoiceAggregate.Sample {
        let presented = [
            JevPresentedCandidate(
                key: SegmentReorgJev.axisChanged,
                criterion:
                    "the way the business is divided into segments changed (for example from segments by business to segments by region, by market to by service, or by product to by customer), so the old and new segments are not versions of each other"
            ),
            JevPresentedCandidate(
                key: SegmentReorgJev.axisSame,
                criterion:
                    "the segments are still divided the same way; businesses were regrouped, merged, split or renamed"
            ),
            JevPresentedCandidate(
                key: SegmentReorgJev.cannotDecide,
                criterion: "the notes do not show how the segments are divided"),
        ]
        let instructions = """
            A Japanese company reorganized its reportable segments. Decide whether the basis on which \
            the company divides its business into segments changed, or whether the new segments are \
            the same kind of division (businesses regrouped, merged, split or renamed). Use the two \
            segment notes and the three lists of segment names and sales: the previous-year segments \
            as filed, the current-year segments, and the current-year segments' prior-year sales \
            restated on the new basis. Answer cannot_decide when the notes do not show it.
            """
        return await sample(
            question: SegmentReorgJev.axisQuestion, instructions: instructions, candidates: presented,
            state: state(pair, includeOld: false), options: options, model: model)
    }
}
