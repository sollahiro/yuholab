import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct GeographyOmissionDeciderTests {
    private struct FakeClient: DecisionsCompleting {
        var choice: String
        var probability: Double
        func decide(requestJSON: Data) async throws -> Data {
            Data(#"{"answers":{"omission_reason":{"type":"choice","choice":"\#(choice)","probabilities":{"\#(choice)":\#(probability)}}}}"#.utf8)
        }
    }

    @Test("確率が低い答えと「どれでもない」は採らない")
    func adoptsOnlyConfidentReasons() async {
        func classify(_ choice: String, _ probability: Double) async -> String? {
            await OpenRouterGeographyOmissionDecider(client: FakeClient(choice: choice, probability: probability))
                .classify(sentences: ["本邦の外部顧客への売上高が大部分のため、記載を省略しております。"], docID: "S")
        }
        #expect(await classify("domestic_dominant_90pct", 0.98) == "domestic_dominant_90pct")
        #expect(await classify("domestic_dominant_90pct", 0.5) == nil)
        #expect(await classify("none_of_these", 0.99) == nil)
    }

    @Test("10%以上の相手がいないという省略は日本90%超と読む（431A）")
    func readsNoOverseasCounterpartyAsDomesticDominant() {
        #expect(BreakdownExtractor.classifyGeographyOmission(sentences: [
            "本邦以外の外部顧客への売上高のうち、損益計算書の売上高の10％以上を占める相手がいないため、記載を省略しております。"
        ]) == breakdownNotApplicableDomesticDominant90pct)
        #expect(BreakdownExtractor.classifyGeographyOmission(sentences: [
            "本邦以外の外部顧客への売上高のうち、一国に係る金額が連結損益計算書の売上高の10％を超える国はないため、記載を省略しております。"
        ]) != breakdownNotApplicableDomesticDominant90pct)
    }

    @Test("当期の地域の省略文だけをモデルに渡す")
    func picksCurrentPeriodGeographySentences() {
        let sales = "売上高はその90％超が日本国内の売上高であるため、記載を省略しております。"
        let candidates = BreakdownExtractor.geographyOmissionCandidates(blocks: [
            (["本邦の外部顧客への売上高が90%を超えるため、記載を省略しております。"], true),
            ([sales, "本邦の有形固定資産が90％を超えるため、記載を省略しております。", "単一セグメントのため、記載を省略しております。"], false),
        ])
        #expect(candidates == [sales])
    }
}
