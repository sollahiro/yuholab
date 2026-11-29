import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct SegmentReorgFlowTests {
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

    private func flows(
        _ old: [BreakdownRowPayload], _ new: [BreakdownRowPayload],
        _ transitions: [SegmentTransitionDraft] = []
    ) throws -> [String] {
        func payload(_ rows: [BreakdownRowPayload]) -> BreakdownSnapshotPayload {
            BreakdownSnapshotPayload(
                axis: breakdownAxisSegment, denominator: 1, denominatorTag: "Sales",
                rows: rows, sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        }
        let json = SegmentWaterfall.jsonObject(
            code: "1234", metric: segmentWaterfallMetricExternalSales,
            years: [
                (fyEnd: "2024-03-31", docID: "A", payload: payload(old)),
                (fyEnd: "2025-03-31", docID: "B", payload: payload(new)),
            ],
            transitions: transitions)
        let year = try #require((json["years"] as? [[String: Any]])?.first)
        return (year[segmentWaterfallReorgFlowsKey] as? [[String: String]] ?? []).map {
            "\($0["from"] ?? "")>\($0["to"] ?? ""):\($0["kind"] ?? "")"
        }
    }

    private func draft(_ decision: String, _ from: String?, _ to: String?) -> SegmentTransitionDraft {
        SegmentTransitionDraft(
            oldKey: from, newKey: to, fyEnd: "2025-03-31", decision: decision,
            basis: segmentTransitionBasisJev, matched: segmentTransitionMatchedReorgClassified)
    }

    @Test func balancedMergeFlowsAndUnbalancedOneDoesNot() throws {
        let old = [row("KEEP", 500), row("A", 100), row("B", 60)]
        #expect(try flows(old, [row("KEEP", 510, prior: 500), row("M", 170, prior: 160)]) == [
            "KEEP>KEEP:continue", "A>M:group", "B>M:group",
        ])
        // 前年の合計が合わない（片方が売却などで消えた形）・前年の値が無い組は帯を引かない。
        #expect(try flows(old, [row("KEEP", 510, prior: 500), row("M", 170, prior: 100)]) == [
            "KEEP>KEEP:continue"
        ])
        #expect(try flows(old, [row("KEEP", 510, prior: 500), row("M", 170)]) == ["KEEP>KEEP:continue"])
    }

    // 石垣食品 2901: 売上 0 の旧区分は、組の合計が合っても帯を引かない。
    @Test func zeroSalesEndsHaveNoFlow() throws {
        let old = [row("A", 12), row("ZERO", 0)]
        #expect(try flows(old, [row("M", 262, prior: 12)]) == ["A>M:group"])
    }

    @Test func restatedSameKeyAndRenameHaveTheirOwnKinds() throws {
        let old = [row("SAME", 500), row("MOVED", 8_000_000_000), row("OLDKEY", 100)]
        let new = [
            row("SAME", 510, prior: 500), row("MOVED", 1_100_000_000, prior: 988_000_000),
            row("NEWKEY", 110),
        ]
        let rename = draft(segmentTransitionDecisionConnect, "OLDKEY", "NEWKEY")
        #expect(try flows(old, new, [rename]) == [
            "MOVED>MOVED:restated", "SAME>SAME:continue", "OLDKEY>NEWKEY:rename",
        ])
        // 東洋製罐 5901: 改称した区分の前年の値が組み替えられていれば restated。
        let moved = [row("SAME", 510, prior: 500), row("NEWKEY", 80_000_000, prior: 60_000_000)]
        #expect(
            try flows([row("SAME", 500), row("OLDKEY", 100_000_000)], moved, [rename]) == [
                "SAME>SAME:continue", "OLDKEY>NEWKEY:restated",
            ])
    }

    // 帝人 3401: IT が抜けた年に、残る区分は名前が同じでキーだけ変わる。
    @Test func sameNameSegmentsWithPriorValuesAreLinked() throws {
        func named(_ key: String, _ label: String, _ value: Double, prior: Double? = nil) -> BreakdownRowPayload {
            var out = row(key, value, prior: prior)
            out.label = label
            return out
        }
        let old = [
            named("A1", "繊維・製品", 321_470_000_000), named("B1", "ヘルスケア", 144_700_000_000),
            named("IT", "ＩＴ", 72_065_000_000), named("C1", "その他事業", 40_000_000_000),
        ]
        let new = [
            named("A2", "繊維製品", 351_923_000_000, prior: 321_695_000_000),
            named("B2", "ヘルスケア", 136_973_000_000, prior: 144_700_000_000),
            named("C2", "その他事業", 115_000_000_000),
        ]
        #expect(try flows(old, new).sorted() == ["A1>A2:restated", "B1>B2:rename"])
        // 同じ名前が複数あれば引かない。
        let twice = new + [named("B3", "ヘルスケア", 1_000_000_000, prior: 1_000_000_000)]
        #expect(try flows(old, twice) == ["A1>A2:restated"])
    }

    @Test func verdictsOverrideTheGroup() throws {
        let old = [row("A", 100), row("B", 60)]
        let new = [row("M", 170, prior: 160)]
        #expect(try flows(old, new, [draft(segmentTransitionDecisionSuccessorNone, "A", nil)]) == [])
        #expect(try flows(old, new, [draft(segmentTransitionDecisionSuccessorReview, "A", nil)]) == [])
        #expect(try flows(old, new, [draft(segmentTransitionDecisionBasisChanged, nil, nil)]) == [])
    }

    @Test func regroupDrawsOnlyModelDestinations() throws {
        let old = [row("A", 100), row("B", 60), row("C", 40)]
        // 金額で組に分けられない regroup。前年の値は無いので組の帯は出ない。
        let new = [row("X", 500), row("Y", 15), row("Z", 5)]
        #expect(try flows(old, new) == [])
        // レゾナック 4004: 再編の組がある年は、前年の値が無い同じキーの区分に続きの帯を引かない。
        #expect(try flows(old + [row("CHEM", 175)], new + [row("CHEM", 527)]) == [])
        #expect(
            try flows(old + [row("CHEM", 175)], new + [row("CHEM", 527, prior: 175)]) == [
                "CHEM>CHEM:continue"
            ])
        #expect(
            try flows(old, new, [
                draft(segmentTransitionDecisionSuccessor, "A", "X"),
                draft(segmentTransitionDecisionSuccessorSplit, "B", "Y"),
                draft(segmentTransitionDecisionSuccessorSplit, "B", "Z"),
                draft(segmentTransitionDecisionSuccessorReview, "C", nil),
            ]) == ["A>X:successor", "B>Y:split", "B>Z:split"])
    }
}
