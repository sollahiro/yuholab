// セグメント注記（business / geography の省略）だけを Jev に判定させる。
// コードが候補の文と表を切り出す。Jev は Choice だけを返す。
// business の専用タグに本文があるときは、収益認識の分解表も製品・サービス別表も無く、
// 当期の報告セグメント売上 member が 1 以下なら `single_segment_disclosed`。
// 製品・サービス別表があるときは専用タグで短絡せず表ステップへ進む。
// 決定論が単一セグメントまたは LLM の NR にしたあとは Jev 第二パスで妥当性を聞く。
// その本文が無いとき、`OPENROUTER_DECISION_API_KEY` が無ければ今日の決定論のまま。
// 研究開発費・設備投資・減損の省略判定は対象外。公開 reason は既存の文字列だけを使う。
// 研究開発費の本文総額は ResearchAndDevelopmentProseTotal が別の Choice で扱う。

import Foundation

enum SegmentNoteAxis: Sendable {
    case business
    case geography

    var wire: String {
        switch self {
        case .business: return breakdownAxisProductService
        case .geography: return "geography"
        }
    }
}

enum SegmentNoteAction: Equatable, Sendable {
    case unchanged
    case omitBusiness
    case omitGeography
    case keepTable(Int)
}

struct SegmentNoteTableCandidate: Equatable, Sendable {
    var index: Int
    var heading: String
    var period: String?
    var markdown: String
}

enum SegmentNoteTableSelection: Equatable, Sendable {
    case table(Int)
    case noneOfThese
    case unavailable

    var choiceKey: String? {
        switch self {
        case .table(let index): return "\(index)"
        case .noneOfThese: return OpenRouterSegmentNoteDecider.noneOfThese
        case .unavailable: return nil
        }
    }
}

/// Jev が返した Choice 一つ。`selected == nil` は応答が無い（今日の分類に戻す）。
struct SegmentNoteConsultedChoice: Equatable, Sendable {
    var question: String
    var selected: String?
    var probability: Double?
    var options: [String]
    var sentences: [String]
}

enum SegmentNoteOmission: Equatable, Sendable {
    case singleSegment
    case productOrServiceExternalSalesOver90
    case domesticExternalSalesOver90
    case none
    case unavailable

    var choiceKey: String? {
        switch self {
        case .singleSegment: return "single_segment"
        case .productOrServiceExternalSalesOver90: return "product_or_service_external_sales_over_90"
        case .domesticExternalSalesOver90: return "domestic_external_sales_over_90"
        case .none: return "none"
        case .unavailable: return nil
        }
    }

    static func fromChoiceKey(_ key: String) -> SegmentNoteOmission {
        switch key {
        case "single_segment": return .singleSegment
        case "product_or_service_external_sales_over_90": return .productOrServiceExternalSalesOver90
        case "domestic_external_sales_over_90": return .domesticExternalSalesOver90
        case "none": return .none
        default: return .unavailable
        }
    }
}

enum SegmentNoteReviewProposal: Equatable, Sendable {
    case singleSegment(reason: String)
    case needsReview(reason: String)

    var kindKey: String {
        switch self {
        case .singleSegment: return "single_segment_disclosed"
        case .needsReview: return "needs_review"
        }
    }

    var reason: String {
        switch self {
        case .singleSegment(let reason), .needsReview(let reason):
            return reason
        }
    }
}

protocol SegmentNoteDeciding: Sendable {
    func selectBreakdownTable(
        tables: [SegmentNoteTableCandidate], sentences: [String]
    ) async -> SegmentNoteConsultedChoice

    func classifyOmission(sentence: String) async -> SegmentNoteConsultedChoice

    /// 決定論が単一セグメント省略または needs_review にしたあと、その判断がまだ妥当か。
    /// 高信頼で表インデックスを返したときだけカバレッジを回復する（fail-closed）。
    func reviewDecision(
        proposal: SegmentNoteReviewProposal,
        tables: [SegmentNoteTableCandidate],
        sentences: [String]
    ) async -> SegmentNoteConsultedChoice
}

struct SegmentNoteDecisionOutcome: Equatable, Sendable {
    var action: SegmentNoteAction
    /// 確率不足・欠測・解釈不能・文クラスの衝突、または省略理由の根拠が無い。決定論の結果は変えない。
    var needsReview: Bool
    var audit: SegmentNoteJevAuditPayload?
    /// business の省略を適用したときの公開 reason。`single_segment_disclosed` か `geography_only`。
    var omissionReason: String?
    var appliedOmission: SegmentNoteOmission?

    static let unchanged = SegmentNoteDecisionOutcome(
        action: .unchanged, needsReview: false, audit: nil, omissionReason: nil, appliedOmission: nil)
}

enum SegmentNoteDecision {
    /// 製品90％だが、Jev の単一セグメントも地域報告セグメントも無い。公開 reason にはしない。
    static let withheldProductOmissionReason =
        "product_or_service_over_90_without_single_segment_or_geography_evidence"

    /// 専用タグ本文で business を確定した監査。Jev は呼んでいない。公開 reason ではない。
    static let dedicatedTagDecisionSource = "dedicated_single_segment_tag"

    /// 単一セグメント / NR の第二パスで表を回復した監査。公開 reason ではない。
    static let reviewDecisionSource = "jev_review_decision"

    /// 省略（`none_of_these` のあとの文クラス）だけに使う。表を選んだときは見ない。
    /// `confidence` では代用しない。校正値は PR 本文。誤った省略より needs_review を残す。
    static let applyProbabilityThreshold: Double = 0.9

    static let tablePolicy = JevDecisionPolicy(
        question: OpenRouterSegmentNoteDecider.breakdownTableQuestion,
        noneOfTheseKey: OpenRouterSegmentNoteDecider.noneOfThese,
        confidenceThreshold: nil,
        auditThreshold: applyProbabilityThreshold)
    static let omissionPolicy = JevDecisionPolicy(
        kind: .classify,
        question: OpenRouterSegmentNoteDecider.omissionQuestion,
        noneOfTheseKey: nil,
        confidenceThreshold: applyProbabilityThreshold)
    static let reviewPolicy = JevDecisionPolicy(
        kind: .select,
        question: OpenRouterSegmentNoteDecider.reviewDecisionQuestion,
        noneOfTheseKey: OpenRouterSegmentNoteDecider.reviewKeep,
        confidenceThreshold: applyProbabilityThreshold)

    /// 地域別の判定に渡す省略文。主要な顧客の省略（「10％超を占める相手先はないため記載を省略」）は
    /// 地域とは関係がなく、Jev が「地域別の表ではない」と傾く原因になる（日本ペイント 4612）。
    /// 地域・本邦・国の語がある文は残す。
    static func geographyRelevantSentences(_ sentences: [String]) -> [String] {
        sentences.filter { sentence in
            guard sentence.contains("相手先") || sentence.contains("主要な顧客") else { return true }
            return sentence.contains("地域") || sentence.contains("本邦") || sentence.contains("国")
        }
    }

    /// 表が分析すべき当期の内訳か。表を選んだときは確率に関係なくその表を残し、
    /// `needs_review` は列選択 0.5 と合計・軸チェックに任せる。
    /// `none_of_these` のときは省略の種類が軸に合い、確率が閾値以上で、
    /// 文の種類が食い違わないときだけ今日の経路を変える。
    /// 決定論で既に business / geography が確定しているときは呼ばない前提で、
    /// `hasCleanDeterministicSnapshot` が true ならネットワークに行かない。
    static func decide(
        axis: SegmentNoteAxis,
        code: String = "",
        docID: String = "",
        tables: [BreakdownTable],
        sentences: [String],
        hasCleanDeterministicSnapshot: Bool,
        decider: any SegmentNoteDeciding
    ) async -> SegmentNoteDecisionOutcome {
        guard !hasCleanDeterministicSnapshot, !tables.isEmpty, !sentences.isEmpty else {
            return .unchanged
        }
        let candidates = tables.enumerated().map { index, table in
            SegmentNoteTableCandidate(
                index: index, heading: table.heading, period: table.period, markdown: table.markdown)
        }
        let tableOptions = candidates.map { "\($0.index)" } + [OpenRouterSegmentNoteDecider.noneOfThese]
        let tableResult = await JevDecisionSampler.decide(
            policy: tablePolicy, options: tableOptions, sentences: sentences
        ) {
            let choice = await decider.selectBreakdownTable(
                tables: candidates, sentences: sentences)
            return JevChoiceAggregate.fromReview(choice)
        }
        guard !tableResult.isEmpty else { return .unchanged }

        if tableResult.status == .noneOfThese {
            guard meetsThreshold(tableResult.aggregate.probability) else {
                return finish(
                    axis: axis, code: code, docID: docID, sentences: sentences,
                    action: .unchanged, needsReview: true,
                    calls: tableResult.calls)
            }
            return await classifySentences(
                axis: axis, code: code, docID: docID, sentences: sentences,
                tableCalls: tableResult.calls, decider: decider)
        }
        if case .accepted(let selected) = tableResult.status,
           let index = Int(selected), tables.indices.contains(index)
        {
            return finish(
                axis: axis, code: code, docID: docID, sentences: sentences,
                action: .keepTable(index), needsReview: false,
                calls: tableResult.calls)
        }
        return finish(
            axis: axis, code: code, docID: docID, sentences: sentences,
            action: .unchanged, needsReview: true,
            calls: tableResult.calls)
    }

    private static func classifySentences(
        axis: SegmentNoteAxis, code: String, docID: String, sentences: [String],
        tableCalls: [SegmentNoteJevCallPayload],
        decider: any SegmentNoteDeciding
    ) async -> SegmentNoteDecisionOutcome {
        struct Record {
            var choice: SegmentNoteConsultedChoice
            var omission: SegmentNoteOmission?
            var unparsable: Bool
            var sentence: String
            var sampleCalls: [SegmentNoteJevCallPayload]
        }
        var records: [Record] = []
        for sentence in sentences {
            let result = await JevDecisionSampler.decide(
                policy: omissionPolicy,
                options: OpenRouterSegmentNoteDecider.omissionOptionKeys,
                sentences: [sentence]
            ) {
                let choice = await decider.classifyOmission(sentence: sentence)
                return JevChoiceAggregate.fromReview(choice)
            }
            let choice = consultedChoice(
                from: result, question: OpenRouterSegmentNoteDecider.omissionQuestion,
                options: OpenRouterSegmentNoteDecider.omissionOptionKeys, sentences: [sentence])
            if result.isEmpty || choice.selected == nil {
                records.append(Record(
                    choice: choice, omission: nil, unparsable: false, sentence: sentence,
                    sampleCalls: result.calls))
                continue
            }
            if result.status == .rejected, result.aggregate.outcome != .agreed {
                records.append(Record(
                    choice: choice, omission: nil, unparsable: true, sentence: sentence,
                    sampleCalls: result.calls))
                continue
            }
            let parsed = SegmentNoteOmission.fromChoiceKey(choice.selected ?? "")
            if parsed == .unavailable {
                records.append(Record(
                    choice: choice, omission: nil, unparsable: true, sentence: sentence,
                    sampleCalls: result.calls))
            } else {
                records.append(Record(
                    choice: choice, omission: parsed, unparsable: false, sentence: sentence,
                    sampleCalls: result.calls))
            }
        }

        let parsed = records.compactMap(\.omission)
        let classes = Set(parsed.compactMap(positiveClass))
        let conflict = classes.count > 1
        let weak = records.contains { record in
            record.omission != nil && !meetsThreshold(record.choice.probability)
        }
        let sawUnparsable = records.contains { $0.unparsable }
        let sawTransportGap = records.contains { $0.choice.selected == nil }
        let needsReview = parsed.isEmpty
            ? sawUnparsable
            : (weak || conflict || sawUnparsable || sawTransportGap)
        let agreed = classes.count == 1 ? classes.first : nil
        let canOmit = !needsReview && agreed.map { omissionMatches(axis: axis, $0) } == true
        var calls = tableCalls.map { payload in
            var copy = payload
            copy.applied = canOmit
            return copy
        }
        for record in records {
            let applied = canOmit && record.omission.map { omissionMatches(axis: axis, $0) } == true
            if record.sampleCalls.isEmpty {
                calls.append(call(record.choice, sentences: [record.sentence], applied: applied))
            } else {
                calls.append(contentsOf: record.sampleCalls.map { payload in
                    var copy = payload
                    copy.applied = applied
                    return copy
                })
            }
        }
        let action: SegmentNoteAction
        if canOmit {
            switch axis {
            case .business: action = .omitBusiness
            case .geography: action = .omitGeography
            }
        } else {
            action = .unchanged
        }
        return finish(
            axis: axis, code: code, docID: docID, sentences: sentences,
            action: action, needsReview: needsReview, calls: calls,
            appliedOmission: canOmit ? agreed : nil)
    }

    /// 決定論の単一セグメント / NR が、使える製品・事業表を見落としていないか Jev に聞く。
    /// 確率 0.9 未満・keep・欠測は提案を維持する。表インデックスが高信頼のときだけ keepTable。
    /// 空行の捏造はしない（呼び出し側が組立不能ならスナップショットを作らない）。
    static func review(
        proposal: SegmentNoteReviewProposal,
        axis: SegmentNoteAxis = .business,
        code: String = "",
        docID: String = "",
        tables: [BreakdownTable],
        sentences: [String],
        existing: SegmentNoteDecisionOutcome,
        decider: any SegmentNoteDeciding
    ) async -> SegmentNoteDecisionOutcome {
        guard !tables.isEmpty else { return existing }
        let candidates = tables.enumerated().map { index, table in
            SegmentNoteTableCandidate(
                index: index, heading: table.heading, period: table.period, markdown: table.markdown)
        }
        let reviewOptions = candidates.map { "\($0.index)" } + [OpenRouterSegmentNoteDecider.reviewKeep]
        let reviewResult = await JevDecisionSampler.decide(
            policy: reviewPolicy, options: reviewOptions, sentences: sentences
        ) {
            let choice = await decider.reviewDecision(
                proposal: proposal, tables: candidates, sentences: sentences)
            return JevChoiceAggregate.fromReview(choice)
        }
        let recoveredIndex: Int?
        if case .accepted(let selected) = reviewResult.status,
           let index = Int(selected),
           tables.indices.contains(index)
        {
            recoveredIndex = index
        } else {
            recoveredIndex = nil
        }
        let reviewCalls = reviewResult.calls.isEmpty
            ? [call(
                consultedChoice(
                    from: reviewResult, question: OpenRouterSegmentNoteDecider.reviewDecisionQuestion,
                    options: reviewOptions, sentences: sentences),
                sentences: sentences, applied: recoveredIndex != nil)]
            : reviewResult.calls.map { payload in
                var copy = payload
                copy.applied = recoveredIndex != nil && payload.selected == reviewResult.selectedKey
                return copy
            }
        var audit = existing.audit ?? SegmentNoteJevAuditPayload(
            code: code, docID: docID, axis: axis.wire, model: Api.openrouterDecisionsModel,
            threshold: applyProbabilityThreshold, applied: existing.action != .unchanged,
            needsReview: existing.needsReview, sentences: sentences, calls: [],
            decisionSource: existing.audit?.decisionSource)
        audit.calls.append(contentsOf: reviewCalls)
        if let recoveredIndex {
            audit.applied = true
            audit.needsReview = false
            audit.decisionSource = reviewDecisionSource
            if audit.model.isEmpty {
                audit.model = Api.openrouterDecisionsModel
            }
            return SegmentNoteDecisionOutcome(
                action: .keepTable(recoveredIndex), needsReview: false, audit: audit,
                omissionReason: nil, appliedOmission: nil)
        }
        return SegmentNoteDecisionOutcome(
            action: existing.action, needsReview: existing.needsReview, audit: audit,
            omissionReason: existing.omissionReason, appliedOmission: existing.appliedOmission)
    }

    /// 専用タグの本文だけで business を `single_segment_disclosed` にする。Jev は呼ばない。
    /// 製品90％・本邦90％・顧客表はこの結果を取り消さない。
    /// 当期の報告セグメント売上 member が 2 以上あるときは呼び出し側がタグを信じない。
    /// geography には使わない。
    static func dedicatedTagBusinessOutcome(
        code: String = "", docID: String = "", tagText: String
    ) -> SegmentNoteDecisionOutcome {
        let text = tagText.trimmingCharacters(in: .whitespacesAndNewlines)
        let audit = SegmentNoteJevAuditPayload(
            code: code, docID: docID, axis: SegmentNoteAxis.business.wire, model: "",
            threshold: applyProbabilityThreshold, applied: true, needsReview: false,
            sentences: text.isEmpty ? [] : [text], calls: [],
            decisionSource: dedicatedTagDecisionSource)
        return SegmentNoteDecisionOutcome(
            action: .omitBusiness, needsReview: false, audit: audit,
            omissionReason: breakdownNotApplicableSingleSegmentDisclosed, appliedOmission: nil)
    }

    /// business の Jev 省略を公開 reason に写す。
    /// `single_segment_disclosed` は Jev の `single_segment` だけ。専用タグはここでは見ない。
    /// 製品90％の文だけでは `single_segment_disclosed` にしない。
    /// 製品90％で報告セグメントが地域だけのときは `geography_only`。
    /// どちらも無ければ省略しない。`detectSingleSegmentDisclosure` の散文は使わない。
    static func resolveBusinessOmissionReason(
        _ outcome: SegmentNoteDecisionOutcome,
        reportedSegmentsAreGeographic: Bool
    ) -> SegmentNoteDecisionOutcome {
        guard outcome.action == .omitBusiness else { return outcome }
        if outcome.appliedOmission == .singleSegment {
            var copy = outcome
            copy.omissionReason = breakdownNotApplicableSingleSegmentDisclosed
            return copy
        }
        if outcome.appliedOmission == .productOrServiceExternalSalesOver90, reportedSegmentsAreGeographic {
            var copy = outcome
            copy.omissionReason = breakdownNotApplicableGeographyOnly
            return copy
        }
        var copy = outcome
        copy.action = .unchanged
        copy.needsReview = true
        copy.omissionReason = nil
        if var audit = copy.audit {
            audit.applied = false
            audit.needsReview = true
            audit.withheldReason = withheldProductOmissionReason
            audit.calls = audit.calls.map { call in
                var call = call
                call.applied = false
                return call
            }
            copy.audit = audit
        }
        return copy
    }

    private static func positiveClass(_ omission: SegmentNoteOmission) -> SegmentNoteOmission? {
        switch omission {
        case .singleSegment, .productOrServiceExternalSalesOver90, .domesticExternalSalesOver90:
            return omission
        case .none, .unavailable:
            return nil
        }
    }

    private static func omissionMatches(axis: SegmentNoteAxis, _ omission: SegmentNoteOmission) -> Bool {
        switch axis {
        case .business:
            return omission == .singleSegment || omission == .productOrServiceExternalSalesOver90
        case .geography:
            return omission == .domesticExternalSalesOver90
        }
    }

    /// 選ばれたキーの確率だけを見る。欠ける、有限でない、0...1 の外は適用しない。
    static func meetsThreshold(_ probability: Double?) -> Bool {
        JevDecision.meetsThreshold(applyProbabilityThreshold, probability)
    }

    private static func consultedChoice(
        from result: JevDecisionResult, question: String, options: [String], sentences: [String]
    ) -> SegmentNoteConsultedChoice {
        let selected: String?
        switch result.status {
        case .accepted(let key):
            selected = key
        case .noneOfThese:
            selected = result.aggregate.selected
        case .rejected, .empty:
            selected = result.isEmpty ? nil : result.aggregate.selected
        }
        return SegmentNoteConsultedChoice(
            question: question, selected: selected, probability: result.aggregate.probability,
            options: options, sentences: sentences)
    }

    private static func call(
        _ choice: SegmentNoteConsultedChoice, sentences: [String], applied: Bool
    ) -> SegmentNoteJevCallPayload {
        SegmentNoteJevCallPayload(
            question: choice.question, options: choice.options, selected: choice.selected,
            probability: choice.probability, sentences: sentences, applied: applied)
    }

    private static func finish(
        axis: SegmentNoteAxis, code: String, docID: String, sentences: [String],
        action: SegmentNoteAction, needsReview: Bool, calls: [SegmentNoteJevCallPayload],
        appliedOmission: SegmentNoteOmission? = nil
    ) -> SegmentNoteDecisionOutcome {
        let audit = SegmentNoteJevAuditPayload(
            code: code, docID: docID, axis: axis.wire, model: Api.openrouterDecisionsModel,
            threshold: applyProbabilityThreshold, applied: action != .unchanged,
            needsReview: needsReview, sentences: sentences, calls: calls)
        return SegmentNoteDecisionOutcome(
            action: action, needsReview: needsReview, audit: audit, omissionReason: nil,
            appliedOmission: appliedOmission)
    }
}

/// Decisions API へセグメント注記の Choice を出す。失敗時は `.unavailable`（今日の分類に戻す）。
struct OpenRouterSegmentNoteDecider: SegmentNoteDeciding {
    let client: any DecisionsCompleting
    var model: String = Api.openrouterDecisionsModel

    static let breakdownTableQuestion = "breakdown_table"
    static let omissionQuestion = "omission"
    static let reviewDecisionQuestion = "review_decision"
    static let reviewKeep = "keep"
    static let noneOfThese = "none_of_these"
    static let omissionOptionKeys = [
        "single_segment",
        "product_or_service_external_sales_over_90",
        "domestic_external_sales_over_90",
        "none",
    ]
    private static let markdownLimit = 4_000

    func selectBreakdownTable(
        tables: [SegmentNoteTableCandidate], sentences: [String]
    ) async -> SegmentNoteConsultedChoice {
        let options = tables.map { "\($0.index)" } + [Self.noneOfThese]
        let unavailable = SegmentNoteConsultedChoice(
            question: Self.breakdownTableQuestion, selected: nil, probability: nil,
            options: options, sentences: sentences)
        guard let body = Self.tableRequestJSON(model: model, tables: tables, sentences: sentences) else {
            return unavailable
        }
        guard let data = await JevDecisionTransport.decide(
            client: client, requestJSON: body,
            retries: SegmentNoteDecision.tablePolicy.transportRetries,
            onFailure: "SegmentNoteDecision: Jev呼び出し失敗")
        else { return unavailable }
        return Self.consultedChoice(
            from: data, question: Self.breakdownTableQuestion, options: options, sentences: sentences)
    }

    func classifyOmission(sentence: String) async -> SegmentNoteConsultedChoice {
        let unavailable = SegmentNoteConsultedChoice(
            question: Self.omissionQuestion, selected: nil, probability: nil,
            options: Self.omissionOptionKeys, sentences: [sentence])
        guard let body = Self.omissionRequestJSON(model: model, sentence: sentence) else {
            return unavailable
        }
        guard let data = await JevDecisionTransport.decide(
            client: client, requestJSON: body,
            retries: SegmentNoteDecision.omissionPolicy.transportRetries,
            onFailure: "SegmentNoteDecision: Jev呼び出し失敗")
        else { return unavailable }
        return Self.consultedChoice(
            from: data, question: Self.omissionQuestion, options: Self.omissionOptionKeys,
            sentences: [sentence])
    }

    func reviewDecision(
        proposal: SegmentNoteReviewProposal,
        tables: [SegmentNoteTableCandidate],
        sentences: [String]
    ) async -> SegmentNoteConsultedChoice {
        let options = tables.map { "\($0.index)" } + [Self.reviewKeep]
        let unavailable = SegmentNoteConsultedChoice(
            question: Self.reviewDecisionQuestion, selected: nil, probability: nil,
            options: options, sentences: sentences)
        guard let body = Self.reviewRequestJSON(
            model: model, proposal: proposal, tables: tables, sentences: sentences)
        else {
            return unavailable
        }
        guard let data = await JevDecisionTransport.decide(
            client: client, requestJSON: body,
            retries: SegmentNoteDecision.reviewPolicy.transportRetries,
            onFailure: "SegmentNoteDecision: Jev呼び出し失敗")
        else { return unavailable }
        return Self.consultedChoice(
            from: data, question: Self.reviewDecisionQuestion, options: options,
            sentences: sentences)
    }

    static func tableRequestJSON(
        model: String, tables: [SegmentNoteTableCandidate], sentences: [String]
    ) -> Data? {
        var criteria: [String: String] = [
            noneOfThese: """
                どれも分析すべき当期のセグメント内訳ではない。関連情報の表（主要な顧客など）は \
                セグメント内訳ではない。当期の注記が記載を省略していて、残っているのが前期の表だけのときも、 \
                その前期表は分析しない。
                """,
        ]
        var tableState: [[String: String]] = []
        for table in tables {
            let period = table.period ?? "不明"
            criteria["\(table.index)"] = """
                表\(table.index)（期間: \(period)、見出し: \(table.heading)）が、分析すべき当期の \
                セグメント内訳である。報告セグメント別、地域別の外部売上、または製品・サービス別の当期の表が \
                これにあたる。単一セグメントの省略文が別にあっても、当期の内訳表ならこの表を選ぶ。
                """
            tableState.append([
                "index": "\(table.index)",
                "period": period,
                "heading": table.heading,
                "markdown": String(table.markdown.prefix(markdownLimit)),
            ])
        }
        let questions: [String: Any] = [
            breakdownTableQuestion: OpenRouterDecisionsCodec.choiceQuestion(
                instructions: "抽出された表のうち、分析すべき当期のセグメント内訳はどれか。無ければ none_of_these。",
                criteria: criteria),
        ]
        return OpenRouterDecisionsCodec.requestJSON(
            model: model,
            state: ["sentences": sentences, "tables": tableState],
            questions: questions)
    }

    static func omissionRequestJSON(model: String, sentence: String) -> Data? {
        let criteria: [String: String] = [
            "single_segment": """
                単一セグメントであるため、セグメント情報の記載を省略している。 \
                例: 当社グループは、コミュニケーション・プラットフォーム関連事業の単一セグメントであるため、記載を省略しております。
                """,
            "product_or_service_external_sales_over_90": """
                単一の製品・サービスの区分の外部顧客への売上高が連結損益計算書の売上高の90％を超えるため、記載を省略している。
                """,
            "domestic_external_sales_over_90": """
                本邦の外部顧客への売上高が、連結損益計算書または連結損益及び包括利益計算書の売上高の90％を超えるため、記載を省略している。
                """,
            "none": """
                上のどれでもない。報告セグメントと同一のため、または同様の情報を開示しているための記載省略を含む。
                """,
        ]
        let questions: [String: Any] = [
            omissionQuestion: OpenRouterDecisionsCodec.choiceQuestion(
                instructions: "この文は、セグメント注記のどの記載省略か。文の意味で一つ選ぶ。",
                criteria: criteria),
        ]
        return OpenRouterDecisionsCodec.requestJSON(
            model: model,
            state: ["sentence": sentence],
            questions: questions)
    }

    static func reviewRequestJSON(
        model: String,
        proposal: SegmentNoteReviewProposal,
        tables: [SegmentNoteTableCandidate],
        sentences: [String]
    ) -> Data? {
        var criteria: [String: String] = [
            reviewKeep: """
                提案どおりでよい。使える当期の製品・サービス別または事業別の内訳表は無い。 \
                単一セグメント省略または needs_review を維持する。表から行を捏造してはいけない。
                """,
        ]
        var tableState: [[String: String]] = []
        for table in tables {
            let period = table.period ?? "不明"
            criteria["\(table.index)"] = """
                表\(table.index)（期間: \(period)、見出し: \(table.heading)）は、当期の使える \
                製品・サービス別または事業別の内訳である。単一セグメントタグや省略文があっても、 \
                この表から公開可能な行を組める。顧客表・前期のみ・合計行だけの表は選ばない。
                """
            tableState.append([
                "index": "\(table.index)",
                "period": period,
                "heading": table.heading,
                "markdown": String(table.markdown.prefix(markdownLimit)),
            ])
        }
        let questions: [String: Any] = [
            reviewDecisionQuestion: OpenRouterDecisionsCodec.choiceQuestion(
                instructions: """
                    決定論は \(proposal.kindKey)（理由: \(proposal.reason)）とした。 \
                    その判断は、与えた表と文を見てまだ妥当か。使える製品・事業の内訳表があれば \
                    その表番号、無ければ keep。自信が無いときは keep。
                    """,
                criteria: criteria),
        ]
        return OpenRouterDecisionsCodec.requestJSON(
            model: model,
            state: [
                "proposal": proposal.kindKey,
                "proposal_reason": proposal.reason,
                "sentences": sentences,
                "tables": tableState,
            ],
            questions: questions)
    }

    static func consultedChoice(
        from data: Data, question: String, options: [String], sentences: [String]
    ) -> SegmentNoteConsultedChoice {
        guard let choice = OpenRouterDecisionsCodec.answers(from: data)[question]?.choice else {
            return SegmentNoteConsultedChoice(
                question: question, selected: nil, probability: nil, options: options, sentences: sentences)
        }
        return SegmentNoteConsultedChoice(
            question: question, selected: choice.selected,
            probability: selectedProbability(selected: choice.selected, probabilities: choice.probabilities),
            options: options, sentences: sentences)
    }

    /// `probabilities` の選ばれたキーだけ。`confidence` が別にあっても使わない。
    static func selectedProbability(selected: String, probabilities: [String: Double]) -> Double? {
        guard let value = probabilities[selected], value.isFinite, (0.0...1.0).contains(value) else {
            return nil
        }
        return value
    }
}
