// 地域別の省略理由のうち、決定論の言い回し辞書で決められない文を意思決定モデルに選ばせる。
// 言い回しは会社ごとに違う（7624「外部顧客への売上高の90％超は本邦におけるもの」、8144「90％超が日本国内の売上高」）。
// 数値は作らせない。選択肢は公開している省略理由と「どれでもない」だけで、確率が低ければ採らない。

import Foundation

protocol GeographyOmissionDeciding: Sendable {
    /// 省略理由（`breakdownNotApplicable*`）。どれでもない・確信が無い・呼び出し失敗は nil。
    func classify(sentences: [String], docID: String) async -> String?
}

struct OpenRouterGeographyOmissionDecider: GeographyOmissionDeciding {
    let client: any DecisionsCompleting
    var model: String = Api.openrouterGeographyOmissionModel

    static let questionKey = "omission_reason"
    static let noneOfThese = "none_of_these"
    /// 選んだ理由の確率がこれ未満なら採らない（`not_found` のまま）。
    static let minimumProbability = 0.8

    static let criteria: [String: String] = [
        breakdownNotApplicableDomesticDominant90pct:
            "日本（本邦・国内）の顧客への売上高が全体の90%を超える（海外が10%以下という書き方を含む）",
        breakdownNotApplicableNoOverseasSales: "日本以外の顧客への売上高が無い",
        breakdownNotApplicableDomesticImmaterialOverseas: "日本以外の売上高はあるが重要性が乏しい。割合の数字は書いていない",
        breakdownNotApplicableNoCountryOver10pct:
            "日本以外の国のうち、単独で売上高の10%以上を占める国が無い。海外の合計の割合は分からない",
        breakdownNotApplicableRegionNotDisclosed: "顧客の所在地が分からないなど、地域ごとの売上高を算定できない",
        noneOfThese: "上のどれでもない。地域ごとの売上高を省略する理由を述べていない",
    ]

    func classify(sentences: [String], docID: String) async -> String? {
        guard !sentences.isEmpty,
            let body = OpenRouterDecisionsCodec.requestJSON(
                model: model,
                state: ["sentences": sentences],
                questions: [
                    Self.questionKey: OpenRouterDecisionsCodec.choiceQuestion(
                        instructions: "有価証券報告書の「地域ごとの情報」の当期の文です。地域ごとの売上高の記載を省略する理由を1つ選んでください。有形固定資産についての文は判断に使わないでください。",
                        criteria: Self.criteria)
                ])
        else { return nil }
        do {
            let data = try await client.decide(requestJSON: body)
            guard let choice = OpenRouterDecisionsCodec.answers(from: data)[Self.questionKey]?.choice,
                choice.selected != Self.noneOfThese, Self.criteria[choice.selected] != nil,
                (choice.probabilities[choice.selected] ?? 0) >= Self.minimumProbability
            else { return nil }
            return choice.selected
        } catch {
            printError("[blue-ticker] 地域別の省略理由の判定に失敗 doc_id=\(docID)\n")
            return nil
        }
    }
}
