import Foundation
import Testing

@testable import BlueTickerCore

/// どの質問にも、同じ確率で 1 つ目の候補（理由は終了）を返す。
private actor FixedProbability: SegmentReorgDeciding {
    let probability: Double
    init(_ probability: Double) { self.probability = probability }

    private func sample(_ selected: String, _ options: [String], _ model: String) -> JevChoiceAggregate.Sample {
        JevChoiceAggregate.Sample(
            selected: selected, probability: probability, options: options, model: model)
    }

    func chooseDestination(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> JevChoiceAggregate.Sample
    { sample(options[0], options, model) }

    func chooseReason(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> JevChoiceAggregate.Sample
    { sample(SegmentReorgJev.split, options, model) }

    func chooseRecipients(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> [String: JevChoiceAggregate.Sample]?
    { nil }

    func chooseBasis(_ pair: SegmentReorgPair, options: [String], model: String) async
        -> JevChoiceAggregate.Sample
    { sample(SegmentReorgJev.basisChanged, options, model) }
}

@Suite struct SegmentReorgThresholdTests {
    private var question: SegmentReorgQuestion {
        SegmentReorgQuestion(
            fyEnd: "2025-03-31", old: [SegmentReorgQuestion.Segment(key: "A", label: "A", sales: 10)],
            new: [
                SegmentReorgQuestion.Segment(key: "X", label: "X", sales: 8),
                SegmentReorgQuestion.Segment(key: "Y", label: "Y", sales: 2),
            ])
    }

    private func judge(_ probability: Double, asksBasis: Bool = false) async -> SegmentReorgJudgement {
        var question = question
        question.asksBasis = asksBasis
        return await SegmentReorgJev.judge(
            question, previousFilingText: "前", currentFilingText: "当",
            decider: FixedProbability(probability))
    }

    @Test func destinationIsAdoptedFrom085() async {
        let adopted = await judge(0.85)
        #expect(adopted.verdicts == [
            SegmentReorgVerdict(oldKey: "A", newKey: "X", decision: segmentTransitionDecisionSuccessor)
        ])
        let rejected = await judge(0.84)
        #expect(rejected.verdicts.first?.decision == segmentTransitionDecisionSuccessorReview)
    }

    @Test func reasonAndBasisStillNeed09() async {
        // 0.84 では移り先が決まらず、理由（分割）も切り方の変更も採らない。
        let result = await judge(0.84, asksBasis: true)
        #expect(result.basis == segmentTransitionDecisionBasisReview)
        #expect(result.verdicts.first?.decision == segmentTransitionDecisionSuccessorReview)
        let basis = await judge(0.89, asksBasis: true)
        #expect(basis.basis == segmentTransitionDecisionBasisReview)
    }
}
