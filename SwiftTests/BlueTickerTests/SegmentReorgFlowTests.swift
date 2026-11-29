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

    // 帝人 3401: ITが消えた再編の年。名前が完全に同じ区分はキーが変わっても続きとして帯を引く（前年の値が組み替えられていれば restated）。
    @Test func identicalLabelsAreFlowsButSimilarNamesAreNot() throws {
        func named(
            _ key: String, _ label: String, _ value: Double, prior: Double? = nil
        ) -> BreakdownRowPayload {
            var named = row(key, value, prior: prior)
            named.label = label
            return named
        }
        let old = [
            named("OLDFIBER", "繊維・製品", 321_000_000_000), named("OLDHEALTH", "ヘルスケア", 145_000_000_000),
            named("OLDIT", "IT", 72_000_000_000), named("OLDHV", "ヒューマンヘルスケア", 50_000_000_000),
        ]
        let new = [
            // 繊維・製品は前年の値が組み替えられた（321 → 330 十億円）、ヘルスケアは前年の開示と一致。
            named("NEWFIBER", "繊維・製品", 352_000_000_000, prior: 330_000_000_000), named("NEWHEALTH", "ヘルスケア", 137_000_000_000, prior: 145_000_000_000),
            named("NEWBEAUTY", "ヘルス＆ビューティ", 200_000_000_000),
            named("NEWNOPRIOR", "前年の値なし", 10_000_000_000),
        ]
        let flows = try flows(old, new)
        #expect(flows.contains("OLDFIBER>NEWFIBER:restated"))
        #expect(flows.contains("OLDHEALTH>NEWHEALTH:rename"))
        // 名前が似ているだけ（ヒューマンヘルスケア → ヘルス＆ビューティ）や、対応する名前が無い IT は引かない。
        #expect(!flows.contains { $0.hasPrefix("OLDHV>") || $0.hasPrefix("OLDIT>") })
        // 当年の有報に前年の値が無い区分へは、同じ名前でも引かない（レゾナック2022のその他）。
        let noPrior = try self.flows(
            old + [named("OLDNP", "前年の値なし", 20_000_000_000)], new)
        #expect(!noPrior.contains { $0.hasPrefix("OLDNP>") })
        // モデルの判定がある旧区分は、同じ名前でも判定に従う（終了なら引かない）。
        let ended = try self.flows(old, new, [draft(segmentTransitionDecisionSuccessorNone, "OLDFIBER", nil)])
        #expect(!ended.contains { $0.hasPrefix("OLDFIBER>") })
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
