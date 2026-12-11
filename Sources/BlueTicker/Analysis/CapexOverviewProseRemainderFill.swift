// 設備投資等の概要（capex の Overview セル）: 「その他」「全社（共通）」の金額が表にもタグにも無く、
// 本文の文章にだけ書かれている会社（4680 S100YJKU「その他地域」・9336 S100YKY3「全社（共通）」等）の行を補う。
//
// 金額は本文の1文の金額そのまま。1文に金額が複数並ぶ内訳の文（「日本において…14,167百万円、米国に
// おいて…42,530百万円、その他地域において…10,146百万円」）は、金額ごとに前の金額の後ろから区切った
// 句を1つの候補にする。合計（分母）− タグ付き segment / reconciling 行の残差と、各数値の
// 表示単位の丸め幅の中で一致する文が1つだけのときに限る（差額で埋めない）。文の意味は設備投資の
// 本文判定（`CapexProseTotalDecision` の残差の問い、Jev 3 回一致・0.9）で決め、「報告セグメントに
// 配分されない残り」か「報告セグメント以外の事業・地域の金額」のときだけ reconciling 行として足す
// （タグ付きの報告セグメントと同額の文は候補にしない）。前期・無関係・合意できないときは足さない。

import Foundation

enum CapexOverviewProseRemainderFill {
    static let acceptedRoles: Set<String> = [
        CapexRemainderRole.unallocatedRemainder, CapexRemainderRole.segmentAmount,
    ]
    private static let roundingUnits: [Double] = [
        100_000_000, 10_000_000, 1_000_000, 100_000, 10_000, 1_000, 1,
    ]

    /// 本文の候補。`sentence` は分類にかける文（金額が1つの文、または内訳の文の1句）。
    struct Candidate: Equatable, Sendable {
        var sentence: String
        var yen: Double
        var label: String
    }

    struct FillResult: Equatable, Sendable {
        var snapshot: BreakdownSnapshot
        var audit: SegmentNoteJevAuditPayload?
    }

    /// 純関数。残差に丸め幅の中で一致する本文の文（1つだけのとき）。
    static func match(snapshot: BreakdownSnapshot, plainText: String) -> Candidate? {
        guard Xbrl.capexOverviewTags.contains(snapshot.denominatorTag), snapshot.denominator > 0
        else { return nil }
        let amounts = additiveAmounts(snapshot)
        guard !amounts.isEmpty else { return nil }
        let gap = snapshot.denominator - amounts.reduce(0, +)
        let matches = candidates(in: plainText).filter { candidate in
            let unit = roundingUnit([snapshot.denominator, candidate.yen] + amounts)
            let tolerance = roundingTolerance(figures: amounts.count + 2, unit: unit)
            // 丸めだけの差は埋めない。合計そのもの・タグ付き行と同額の文は残りではない。
            guard gap > tolerance, abs(candidate.yen - gap) <= tolerance else { return false }
            if abs(candidate.yen - snapshot.denominator) <= unit / 2 { return false }
            return !amounts.contains { abs($0 - candidate.yen) <= unit / 2 }
        }
        guard Set(matches.map(\.sentence)).count == 1 else { return nil }
        return matches.first
    }

    static func fill(
        snapshot: BreakdownSnapshot, plainText: String?, decider: (any CapexProseDeciding)?,
        code: String = "", docID: String
    ) async -> FillResult {
        let unchanged = FillResult(snapshot: snapshot, audit: nil)
        guard let decider, let plainText, let found = match(snapshot: snapshot, plainText: plainText)
        else { return unchanged }
        let policy = CapexProseTotalDecision.remainderPolicy
        let result = await JevDecisionSampler.decide(
            policy: policy, options: CapexRemainderRole.optionKeys, sentences: [found.sentence]
        ) {
            let choice = await decider.classifyRemainder(sentence: found.sentence)
            return JevChoiceAggregate.Sample(selected: choice.selected, probability: choice.probability)
        }
        guard let role = result.selectedKey, let filled = apply(snapshot: snapshot, candidate: found, role: role)
        else { return unchanged }
        return FillResult(
            snapshot: filled,
            audit: BreakdownProseToolkit.appliedSentenceAudit(
                code: code, docID: docID, axis: breakdownAxisCapex,
                result: result, sentence: found.sentence, policy: policy))
    }

    /// 純関数。受け入れる種別なら文の金額を reconciling 行として足す。
    static func apply(
        snapshot: BreakdownSnapshot, candidate: Candidate, role: String
    ) -> BreakdownSnapshot? {
        guard acceptedRoles.contains(role) else { return nil }
        let label = candidate.label
        var filled = snapshot
        filled.rows.append(
            BreakdownRow(
                labelRaw: label, label: label, amount: candidate.yen,
                share: candidate.yen / snapshot.denominator, profit: nil, rowKind: "reconciling"))
        let amounts = additiveAmounts(filled)
        let unit = roundingUnit([snapshot.denominator] + amounts)
        if abs(snapshot.denominator - amounts.reduce(0, +)) <= roundingTolerance(figures: amounts.count + 1, unit: unit) {
            // 行の和が分母と一致したので、行不足による乖離警告は解消する。
            filled.warnings.removeAll { $0.hasSuffix("_segment_sum_far_from_total") }
        }
        filled.needsReview = !filled.warnings.isEmpty
        return filled
    }

    /// 本文の候補。金額が1つの文はそのまま、金額が複数の文は金額ごとの句。
    static func candidates(in plainText: String) -> [Candidate] {
        var found: [Candidate] = []
        for sentence in BreakdownProseToolkit.sentences(in: plainText) {
            let normalized = BreakdownProseToolkit.normalizeAmountText(sentence)
            let amounts = BreakdownProseToolkit.positiveYenMatches(in: normalized)
            if amounts.count == 1 {
                found.append(Candidate(sentence: sentence, yen: amounts[0].yen, label: rowLabel(in: sentence)))
                continue
            }
            let text = normalized as NSString
            var start = 0
            for amount in amounts {
                let end = amount.range.location + amount.range.length
                guard amount.range.location >= start else { continue }
                let clause = text.substring(with: NSRange(location: start, length: end - start))
                let lead = text.substring(with: NSRange(location: start, length: amount.range.location - start))
                start = end
                let trimmed = clause.trimmingCharacters(in: clauseSeparators)
                guard !trimmed.isEmpty else { continue }
                found.append(Candidate(sentence: trimmed, yen: amount.yen, label: clauseLabel(lead)))
            }
        }
        return found
    }

    private static let clauseSeparators = CharacterSet(charactersIn: "、，,。　 ").union(.whitespacesAndNewlines)

    /// 内訳の句の行名。金額の前の語から「において」以降・末尾の助詞・括弧を除いた主語。
    /// 「、その他地域において…等が」→「その他地域」、「（その他）」→「その他」、「全社(共通)」はそのまま。
    static func clauseLabel(_ lead: String) -> String {
        var label = lead.trimmingCharacters(in: clauseSeparators)
        for cue in ["において", "における", "では"] {
            if let range = label.range(of: cue) { label = String(label[..<range.lowerBound]) }
        }
        if let range = label.range(of: "は", options: .backwards) {
            label = String(label[range.upperBound...])
        }
        for prefix in ["その内訳は", "内訳は", "また", "及び", "および"] where label.hasPrefix(prefix) {
            label.removeFirst(prefix.count)
        }
        label = label.trimmingCharacters(in: clauseSeparators)
        while let last = label.last, "がはで：:".contains(last) {
            label.removeLast()
            label = label.trimmingCharacters(in: clauseSeparators)
        }
        if let first = label.first, let last = label.last, "（(".contains(first), "）)".contains(last),
            label.dropFirst().dropLast().allSatisfy({ !"（()）".contains($0) })
        {
            label = String(label.dropFirst().dropLast())
        }
        label = label.trimmingCharacters(in: clauseSeparators)
        if label.count > 40 { label = String(label.prefix(40)) }
        return label.isEmpty ? "その他" : label
    }

    /// 行名。文の主語（「は」の前）から先頭の項番（(3)・（３）・③ 等）を除いたもの。
    static func rowLabel(in sentence: String) -> String {
        var label = BreakdownProseToolkit.remainderLabel(in: sentence, notAllocatableOverrides: true)
        if let regex = try? NSRegularExpression(pattern: #"^\s*(?:[（(][0-9０-９]+[）)]|[①-⑳]|[0-9０-９]+[.．、])\s*"#) {
            label = regex.stringByReplacingMatches(
                in: label, range: NSRange(label.startIndex..., in: label), withTemplate: "")
        }
        label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? "配分不能" : label
    }

    /// 数値がすべて割り切れる最大の表示単位（円）。
    static func roundingUnit(_ values: [Double]) -> Double {
        for unit in roundingUnits where values.allSatisfy({ abs(($0 / unit).rounded() * unit - $0) < 0.5 }) {
            return unit
        }
        return 1
    }

    /// 足し引きした数値それぞれが表示単位の半分までずれ得る幅。円の端数も 0.5 まで許す。
    static func roundingTolerance(figures: Int, unit: Double) -> Double {
        max(0.5, Double(figures) * unit / 2)
    }

    private static func additiveAmounts(_ snapshot: BreakdownSnapshot) -> [Double] {
        snapshot.rows.filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }.map(\.amount)
    }
}
