import Foundation
import Testing

@testable import BlueTickerCore

/// 旧区分の名称 → 移り先（無ければ決められない）・理由・行き先。呼んだ質問を記録する。
private actor ClassAnswers: SegmentReorgDeciding {
    var destinations: [String: String] = [:]
    var reasons: [String: String] = [:]
    var recipients: [String: [String]] = [:]
    var basis = SegmentReorgJev.cannotDecide
    private(set) var asked: [String] = []

    init(
        destinations: [String: String] = [:], reasons: [String: String] = [:],
        recipients: [String: [String]] = [:], basis: String = SegmentReorgJev.cannotDecide
    ) {
        self.destinations = destinations
        self.reasons = reasons
        self.recipients = recipients
        self.basis = basis
    }

    private func sample(_ selected: String?, _ options: [String], _ model: String) -> JevChoiceAggregate.Sample {
        JevChoiceAggregate.Sample(
            selected: selected, probability: selected == nil ? nil : 0.99, options: options, model: model)
    }

    func chooseDestination(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> JevChoiceAggregate.Sample
    {
        asked.append("destination \(pair.oldLabel)")
        return sample(destinations[pair.oldLabel] ?? SegmentReorgJev.cannotDecide, options, model)
    }

    func chooseReason(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> JevChoiceAggregate.Sample
    {
        asked.append("reason \(pair.oldLabel)")
        let reason = reasons[pair.oldLabel] ?? SegmentReorgJev.cannotDecide
        return sample(reason == "FAIL" ? nil : reason, options, model)
    }

    func chooseRecipients(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> [String: JevChoiceAggregate.Sample]?
    {
        asked.append("recipients \(pair.oldLabel)")
        guard let keys = recipients[pair.oldLabel] else { return nil }
        let yesNo = [SegmentReorgJev.received, SegmentReorgJev.notReceived]
        let answered = reasons[pair.oldLabel + " partial"] == nil ? options : Array(options.prefix(1))
        return Dictionary(
            uniqueKeysWithValues: answered.map { key in
                (key, sample(keys.contains(key) ? yesNo[0] : yesNo[1], yesNo, model))
            })
    }

    func chooseBasis(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> JevChoiceAggregate.Sample
    {
        asked.append("basis")
        return sample(basis == "FAIL" ? nil : basis, options, model)
    }
}

@Suite struct SegmentReorgClassificationJudgeTests {
    private func segment(_ key: String, _ sales: Double, prior: Double? = nil) -> SegmentReorgQuestion.Segment {
        SegmentReorgQuestion.Segment(key: key, label: key, sales: sales, priorSales: prior)
    }

    // 旧 A(100) B(60) C(40) → 新 X・Y。組替後の前年の合計が 40 少ない（C が抜けた）。
    private func question(restated: Double? = 160) -> SegmentReorgQuestion {
        SegmentReorgQuestion(
            fyEnd: "2025-03-31", old: [segment("A", 100), segment("B", 60), segment("C", 40)],
            new: [segment("X", 120, prior: 110), segment("Y", 60, prior: 50)],
            filedTotal: 200, restatedTotal: restated)
    }

    private func judge(_ question: SegmentReorgQuestion, _ decider: ClassAnswers) async -> SegmentReorgJudgement {
        await SegmentReorgJev.judge(
            question, previousFilingText: "前", currentFilingText: "当", decider: decider)
    }

    @Test func classifiesOnlyTheUndecidedOldSegments() async {
        let decider = ClassAnswers(
            destinations: ["A": "X"], reasons: ["B": "split", "C": "ended"],
            recipients: ["B": ["X", "Y"]])
        let result = await judge(question(), decider)
        #expect(result.verdicts == [
            SegmentReorgVerdict(oldKey: "A", newKey: "X", decision: segmentTransitionDecisionSuccessor),
            SegmentReorgVerdict(
                oldKey: "B", newKey: nil, decision: segmentTransitionDecisionSuccessorSplit,
                splitKeys: ["X", "Y"], classified: true),
            SegmentReorgVerdict(
                oldKey: "C", newKey: nil, decision: segmentTransitionDecisionSuccessorNone,
                classified: true),
        ])
        // 採用した旧区分には理由を聞かない。切り方は問いに含めなければ聞かない。
        let asked = await decider.asked
        #expect(!asked.contains("reason A"))
        #expect(!asked.contains("basis"))
        #expect(result.basis == nil)
    }

    @Test func endedIsRejectedWhenRestatedTotalsDoNotSupportIt() async {
        for restated in [200.0, nil] as [Double?] {
            let decider = ClassAnswers(destinations: ["A": "X", "B": "Y"], reasons: ["C": "ended"])
            let result = await judge(question(restated: restated), decider)
            #expect(result.verdicts.last == SegmentReorgVerdict(
                oldKey: "C", newKey: nil, decision: segmentTransitionDecisionSuccessorReview,
                classified: true))
        }
    }

    @Test func earlierEndedSalesCountAgainstTheSameGap() async {
        var question = question()
        question.old = [segment("C", 40)]
        question.endedSales = 40
        let result = await judge(question, ClassAnswers(reasons: ["C": "ended"]))
        #expect(result.verdicts.first?.decision == segmentTransitionDecisionSuccessorReview)
    }

    @Test func splitWithoutTwoConfirmedRecipientsKeepsNoDestinations() async {
        var question = question()
        question.old = [segment("B", 60)]
        let result = await judge(
            question, ClassAnswers(reasons: ["B": "split"], recipients: ["B": ["X"]]))
        #expect(result.verdicts == [
            SegmentReorgVerdict(
                oldKey: "B", newKey: nil, decision: segmentTransitionDecisionSuccessorSplit,
                classified: true)
        ])
    }

    @Test func failedClassificationCallsLeaveItForTheNextRun() async {
        var question = question()
        question.old = [segment("A", 100), segment("B", 60)]
        // A は理由の呼び出し、B は行き先の呼び出しが失敗する。
        let decider = ClassAnswers(reasons: ["A": "FAIL", "B": "split"])
        let asked = await judge(question, decider)
        #expect(asked.verdicts == [
            SegmentReorgVerdict(oldKey: "A", newKey: nil, decision: segmentTransitionDecisionSuccessorReview),
            SegmentReorgVerdict(oldKey: "B", newKey: nil, decision: segmentTransitionDecisionSuccessorReview),
        ])
        // 分類だけの問いで失敗したら何も書かない。
        question.old = []
        question.classifyOnly = [segment("A", 100)]
        let retried = await judge(question, decider)
        #expect(retried.verdicts.isEmpty)
    }

    @Test func missingRecipientAnswersAreAskedAgain() async {
        var question = question()
        question.old = [segment("B", 60)]
        let decider = ClassAnswers(
            reasons: ["B": "split", "B partial": "1"], recipients: ["B": ["X", "Y"]])
        let result = await judge(question, decider)
        #expect(result.verdicts == [
            SegmentReorgVerdict(oldKey: "B", newKey: nil, decision: segmentTransitionDecisionSuccessorReview)
        ])
    }

    @Test func changedBasisSkipsTheReasonQuestion() async {
        var question = question()
        question.old = [segment("B", 60)]
        question.classifyOnly = [segment("C", 40)]
        question.asksBasis = true
        let decider = ClassAnswers(
            reasons: ["B": "split", "C": "ended"], basis: SegmentReorgJev.basisChanged)
        let result = await judge(question, decider)
        #expect(result.basis == segmentTransitionDecisionBasisChanged)
        #expect(result.verdicts == [
            SegmentReorgVerdict(
                oldKey: "B", newKey: nil, decision: segmentTransitionDecisionSuccessorReview,
                classified: true),
            SegmentReorgVerdict(
                oldKey: "C", newKey: nil, decision: segmentTransitionDecisionSuccessorReview,
                classified: true),
        ])
        let asked = await decider.asked
        #expect(asked.first == "basis")
        #expect(!asked.contains { $0.hasPrefix("reason") })
        // 切り方の質問が届かない年は、理由を次の回に回す。
        let failed = await judge(question, ClassAnswers(basis: "FAIL"))
        #expect(failed.verdicts == [
            SegmentReorgVerdict(oldKey: "B", newKey: nil, decision: segmentTransitionDecisionSuccessorReview)
        ])
    }

    @Test func classifyOnlySkipsTheDestinationQuestion() async {
        var question = question()
        question.old = []
        question.classifyOnly = [segment("C", 40)]
        let decider = ClassAnswers(destinations: ["C": "X"], reasons: ["C": "ended"])
        let result = await judge(question, decider)
        #expect(result.verdicts.first?.decision == segmentTransitionDecisionSuccessorNone)
        let asked = await decider.asked
        #expect(asked.allSatisfy { $0 == "reason C" })
    }

    @Test func basisIsAskedOnceAndFailuresAreNotStored() async {
        var question = question()
        question.old = []
        question.asksBasis = true
        let changed = await judge(question, ClassAnswers(basis: SegmentReorgJev.basisChanged))
        #expect(changed.basis == segmentTransitionDecisionBasisChanged)
        let unknown = await judge(question, ClassAnswers())
        #expect(unknown.basis == segmentTransitionDecisionBasisReview)
        let failed = await judge(question, ClassAnswers(basis: "FAIL"))
        #expect(failed.isEmpty)
    }
}

@Suite struct SegmentReorgClassificationWaterfallTests {
    private func row(_ key: String, _ label: String, _ value: Double) -> BreakdownRowPayload {
        var row = BreakdownRowPayload(
            labelRaw: label, label: label, amount: value, profit: nil, rowKind: "segment")
        row.segmentKey = key
        row.externalSales = BreakdownMetricCellPayload(
            value: value, basis: breakdownSourceXbrlFacts, source: "Sales", decimals: -6)
        return row
    }

    private func payload(_ rows: [BreakdownRowPayload]) -> BreakdownSnapshotPayload {
        BreakdownSnapshotPayload(
            axis: breakdownAxisSegment, denominator: 1, denominatorTag: "Sales",
            rows: rows, sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
    }

    private func newest(_ transitions: [SegmentTransitionDraft]) throws -> [String: Any] {
        let years = [
            (fyEnd: "2024-08-31", docID: "A", payload: payload([
                row("TEL", "通信事業", 100), row("BIZ", "業務用システム事業", 50), row("OLD", "海外事業", 70),
            ])),
            (fyEnd: "2025-08-31", docID: "B", payload: payload([
                row("TE", "通信・エネルギー事業", 200), row("SHOP", "店舗・施設事業", 15), row("FIN", "金融事業", 5),
            ])),
        ]
        let json = SegmentWaterfall.jsonObject(
            code: "9418", metric: segmentWaterfallMetricExternalSales, years: years,
            transitions: transitions)
        return try #require((json["years"] as? [[String: Any]])?.first)
    }

    private func draft(_ decision: String, _ from: String?, _ to: String?) -> SegmentTransitionDraft {
        SegmentTransitionDraft(
            oldKey: from, newKey: to, fyEnd: "2025-08-31", decision: decision,
            basis: segmentTransitionBasisJev, matched: segmentTransitionMatchedReorgClassified)
    }

    @Test func addsNewKeysWithoutChangingPriorLineCutOrGroups() throws {
        let plain = try newest([])
        let year = try newest([
            draft(segmentTransitionDecisionSuccessorNone, "OLD", nil),
            draft(segmentTransitionDecisionSuccessorSplit, "BIZ", "SHOP"),
            draft(segmentTransitionDecisionSuccessorSplit, "BIZ", "FIN"),
            draft(segmentTransitionDecisionBasisChanged, nil, nil),
        ])
        let ends = try #require(year[segmentWaterfallReorgEndsKey] as? [[String: String]])
        #expect(ends == [["from": "OLD", "basis": "jev"]])
        let splits = try #require(year[segmentWaterfallReorgSplitsKey] as? [[String: Any]])
        #expect(splits.count == 1)
        #expect(splits[0]["from"] as? String == "BIZ")
        #expect(splits[0]["to"] as? [String] == ["FIN", "SHOP"])
        #expect(year[segmentWaterfallReorgBasisChangedKey] as? Bool == true)
        func stripped(_ object: [String: Any]) throws -> Data {
            var copy = object
            for key in [
                segmentWaterfallReorgEndsKey, segmentWaterfallReorgSplitsKey,
                segmentWaterfallReorgBasisChangedKey, segmentWaterfallReorgLinksKey,
                segmentWaterfallReorgFlowsKey,
            ] { copy.removeValue(forKey: key) }
            return try JSONSerialization.data(withJSONObject: copy, options: [.sortedKeys])
        }
        #expect(try stripped(plain) == stripped(year))
    }

    // 今仙 7266: 事業別から地域別へ変えた年は、モデルの対応を線にしない。名称の対応は残す。
    @Test func changedBasisYearsHideModelLinksButKeepNameLinks() throws {
        let judged = [draft(segmentTransitionDecisionSuccessor, "BIZ", "SHOP")]
        func links(_ year: [String: Any]) -> [String] {
            (year[segmentWaterfallReorgLinksKey] as? [[String: String]] ?? []).map {
                "\($0["from"] ?? "")>\($0["to"] ?? ""):\($0["basis"] ?? "")"
            }
        }
        #expect(try links(newest(judged)) == ["TEL>TE:name", "BIZ>SHOP:jev"])
        let changed = try newest(judged + [draft(segmentTransitionDecisionBasisChanged, nil, nil)])
        #expect(links(changed) == ["TEL>TE:name"])
    }

    @Test func endedAndSplitOldSegmentsDropTheirNameLinks() throws {
        func linkedFrom(_ year: [String: Any]) -> [String] {
            (year[segmentWaterfallReorgLinksKey] as? [[String: String]] ?? []).compactMap { $0["from"] }
        }
        #expect(try linkedFrom(newest([])) == ["TEL"])
        #expect(try linkedFrom(newest([draft(segmentTransitionDecisionSuccessorSplit, "TEL", nil)])) == [])
        #expect(try linkedFrom(newest([draft(segmentTransitionDecisionSuccessorNone, "TEL", nil)])) == [])
        // 決められないは名称の対応を残す。
        #expect(try linkedFrom(newest([draft(segmentTransitionDecisionSuccessorReview, "TEL", nil)])) == ["TEL"])
        // 同じ切り方・分からないは何も足さない。
        let unchanged = try newest([draft(segmentTransitionDecisionBasisUnchanged, nil, nil)])
        #expect(unchanged[segmentWaterfallReorgBasisChangedKey] == nil)
    }
}

/// 質問キーごとに「受け継いだ」を返し、送った本文を控える。
private actor RecipientClient: DecisionsCompleting {
    private(set) var bodies: [[String: Any]] = []
    private(set) var questionNames: [String] = []

    func decide(requestJSON: Data) async throws -> Data {
        let body = try JSONSerialization.jsonObject(with: requestJSON) as? [String: Any] ?? [:]
        let questions = body["questions"] as? [String: Any] ?? [:]
        questionNames = questions.keys.sorted()
        let answers = questions.keys.reduce(into: [String: Any]()) { out, name in
            let choice = name.hasSuffix("_0") ? SegmentReorgJev.received : SegmentReorgJev.notReceived
            out[name] = ["type": "choice", "choice": choice, "probabilities": [choice: 0.97]]
        }
        return try JSONSerialization.data(withJSONObject: ["answers": answers])
    }
}

@Suite struct SegmentReorgRecipientRequestTests {
    @Test func asksOneQuestionPerCurrentSegmentAndMapsAnswersBackToKeys() async throws {
        let client = RecipientClient()
        let keys = ["E1:ext:XMember", "E1:ext:YMember"]
        let pair = SegmentReorgPair(
            fyEnd: "2025-03-31", oldLabel: "旧", filedOld: [],
            currentNew: keys.map { SegmentReorgQuestion.Segment(key: $0, label: $0, sales: 1) },
            previousFilingText: "前", currentFilingText: "当")
        let answered = await OpenRouterSegmentReorgDecider(client: client)
            .chooseRecipients(pair, options: keys, model: "m")
        let samples = try #require(answered)
        #expect(await client.questionNames == ["segment_reorg_recipient_0", "segment_reorg_recipient_1"])
        #expect(samples[keys[0]]?.selected == SegmentReorgJev.received)
        #expect(samples[keys[1]]?.selected == SegmentReorgJev.notReceived)
        #expect(samples[keys[0]]?.probability == 0.97)
    }
}

// ソニー 6758: 2026 年 3 月期に金融だけが消え、残る区分の前年の値は前年の開示のまま。
@Suite struct SegmentDeterministicEndTests {
    private func row(_ key: String, _ value: Double, prior: Double? = nil) -> BreakdownRowPayload {
        var row = BreakdownRowPayload(
            labelRaw: key, label: key, amount: value, profit: nil, rowKind: "segment")
        row.segmentKey = key
        row.externalSales = BreakdownMetricCellPayload(
            value: value, basis: breakdownSourceXbrlFacts, source: "Sales", decimals: -6)
        if let prior {
            row.priorYearExternalSales = BreakdownMetricCellPayload(
                value: prior, basis: breakdownSourceXbrlFacts, source: "Sales", decimals: -6)
        }
        return row
    }

    private func newest(_ current: [BreakdownRowPayload]) throws -> [String: Any] {
        func payload(_ rows: [BreakdownRowPayload]) -> BreakdownSnapshotPayload {
            BreakdownSnapshotPayload(
                axis: breakdownAxisSegment, denominator: 1, denominatorTag: "Sales",
                rows: rows, sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        }
        let json = SegmentWaterfall.jsonObject(
            code: "6758", metric: segmentWaterfallMetricExternalSales,
            years: [
                (fyEnd: "2025-03-31", docID: "A", payload: payload([
                    row("GAME", 4_543_571_000_000), row("MUSIC", 1_820_263_000_000),
                    row("FIN", 922_147_000_000),
                ])),
                (fyEnd: "2026-03-31", docID: "B", payload: payload(current)),
            ],
            transitions: [])
        return try #require((json["years"] as? [[String: Any]])?.first)
    }

    @Test func onlyDisappearedSegmentWithUnchangedPriorsIsEnded() throws {
        let year = try newest([
            row("GAME", 4_570_053_000_000, prior: 4_543_571_000_000),
            row("MUSIC", 2_090_534_000_000, prior: 1_820_263_000_000),
        ])
        #expect(year[segmentWaterfallReorgEndsKey] as? [[String: String]] == [
            ["from": "FIN", "basis": "deterministic"]
        ])
        #expect(year[segmentWaterfallLineCutKey] as? Bool == true)
    }

    // 3326: 前年の連結計が消えた区分を含んでいても、当年の合計が合えば終了。当年の合計が合わなければ判定しない。
    @Test func currentTotalGuardsAgainstDroppedRows() throws {
        func total(_ value: Double) -> BreakdownRowPayload {
            var row = row("TOTAL", value, prior: 9_999_000_000_000)
            row.rowKind = breakdownRowKindEntityTotal
            return row
        }
        let current = [
            row("GAME", 4_570_000_000_000, prior: 4_543_571_000_000),
            row("MUSIC", 2_090_000_000_000, prior: 1_820_263_000_000),
        ]
        let matched = try newest(current + [total(6_660_000_000_000)])
        #expect(matched[segmentWaterfallReorgEndsKey] != nil)
        let dropped = try newest(current + [total(7_660_000_000_000)])
        #expect(dropped[segmentWaterfallReorgEndsKey] == nil)
    }

    @Test func oneReceiverTakingTheWholeAmountIsAbsorbed() throws {
        func flows(_ year: [String: Any]) -> [String] {
            (year[segmentWaterfallReorgFlowsKey] as? [[String: String]] ?? []).filter {
                $0["kind"] == "absorbed"
            }.map { "\($0["from"] ?? "")>\($0["to"] ?? "")" }
        }
        let absorbed = try newest([
            row("GAME", 4_570_000_000_000, prior: 4_543_571_000_000),
            row("MUSIC", 3_000_000_000_000, prior: 2_742_410_000_000),
        ])
        #expect(flows(absorbed) == ["FIN>MUSIC"])
        #expect(absorbed[segmentWaterfallReorgEndsKey] == nil)
        // 2 区分が変わる年と、増えた額が合わない年は判定しない。
        let two = try newest([
            row("GAME", 4_570_000_000_000, prior: 4_600_000_000_000),
            row("MUSIC", 3_000_000_000_000, prior: 2_742_410_000_000),
        ])
        #expect(flows(two) == [])
        let short = try newest([
            row("GAME", 4_570_000_000_000, prior: 4_543_571_000_000),
            row("MUSIC", 3_000_000_000_000, prior: 2_300_000_000_000),
        ])
        #expect(flows(short) == [])
        #expect(short[segmentWaterfallReorgEndsKey] == nil)
    }

    @Test func movedOrUnverifiablePriorsAreNotEnded() throws {
        // 音楽の前年の値が増えた（消えた区分の事業が移った可能性）。
        let moved = try newest([
            row("GAME", 4_570_053_000_000, prior: 4_543_571_000_000),
            row("MUSIC", 2_090_534_000_000, prior: 2_742_410_000_000),
        ])
        #expect(moved[segmentWaterfallReorgEndsKey] == nil)
        let missing = try newest([
            row("GAME", 4_570_053_000_000, prior: 4_543_571_000_000), row("MUSIC", 2_090_534_000_000),
        ])
        #expect(missing[segmentWaterfallReorgEndsKey] == nil)
    }
}
