import Testing
import Foundation
@testable import BlueTickerCore

/// 設備投資等の概要: 本文の文章にだけある「その他」「全社」の金額を補うゲート（残差の一致・丸め幅・文の種別）。
@Suite struct CapexOverviewProseRemainderFillTests {
    private static let tag = "CapitalExpendituresOverviewOfCapitalExpendituresEtc"

    /// 百万円表示。A 600 / B 233 はタグ付き、合計 1,000。残差 167。
    private static let base = BreakdownSnapshot(
        axis: breakdownAxisCapitalExpendituresOverview, denominator: 1_000_000_000,
        denominatorTag: tag,
        rows: [
            BreakdownRow(labelRaw: "AMember", label: "A事業", amount: 600_000_000, share: 0.6, profit: nil, rowKind: "segment"),
            BreakdownRow(labelRaw: "BMember", label: "B事業", amount: 233_000_000, share: 0.233, profit: nil, rowKind: "segment"),
            BreakdownRow(labelRaw: Xbrl.entityTotalMemberName, label: nil, amount: 1_000_000_000, share: 1, profit: nil, rowKind: "subtotal"),
        ],
        sourceKind: "xbrl_facts", needsReview: true,
        warnings: ["capital_expenditures_overview_segment_sum_far_from_total"])

    private static func text(other: String) -> String {
        "当連結会計年度の設備投資の総額は1,000百万円であります。A事業の設備投資は600百万円であります。全社（共通）の設備投資は\(other)百万円であります。"
    }

    /// 各数値を表示単位で丸めたずれ（残差 167 に対し本文 166）の中で一致する文だけを候補にする。
    /// 合計そのもの・タグ付き行と同額の文は候補にしない。
    @Test func sentenceMatchingResidualWithinRoundingIsTheOnlyCandidate() throws {
        let found = try #require(CapexOverviewProseRemainderFill.match(snapshot: Self.base, plainText: Self.text(other: "166")))
        #expect(found.yen == 166_000_000)
        #expect(found.sentence.contains("全社（共通）"))
    }

    @Test func residualMismatchBeyondRoundingAddsNothing() {
        #expect(CapexOverviewProseRemainderFill.match(snapshot: Self.base, plainText: Self.text(other: "150")) == nil)
    }

    @Test func acceptedRoleAddsReconcilingRowAndClearsWarning() throws {
        let found = try #require(CapexOverviewProseRemainderFill.match(snapshot: Self.base, plainText: Self.text(other: "166")))
        for role in [CapexRemainderRole.unallocatedRemainder, CapexRemainderRole.segmentAmount] {
            let filled = try #require(CapexOverviewProseRemainderFill.apply(snapshot: Self.base, candidate: found, role: role))
            let added = try #require(filled.rows.last)
            #expect(added.amount == 166_000_000)
            #expect(added.rowKind == "reconciling")
            #expect(added.labelRaw == "全社（共通）の設備投資")
            #expect(filled.warnings.isEmpty)
            #expect(filled.needsReview == false)
        }
        for role in [CapexRemainderRole.priorPeriod, CapexRemainderRole.unrelated] {
            #expect(CapexOverviewProseRemainderFill.apply(snapshot: Self.base, candidate: found, role: role) == nil)
        }
    }

    @Test func noDeciderLeavesSnapshotUnchanged() async {
        let result = await CapexOverviewProseRemainderFill.fill(
            snapshot: Self.base, plainText: Self.text(other: "166"), decider: nil, docID: "TEST")
        #expect(result.snapshot == Self.base)
        #expect(result.audit == nil)
    }

    @Test func rowLabelDropsLeadingItemNumber() {
        #expect(CapexOverviewProseRemainderFill.rowLabel(in: "(3) その他地域の設備投資は10,146百万円であります。") == "その他地域の設備投資")
        #expect(CapexOverviewProseRemainderFill.roundingUnit([66_844_000_000, 10_146_000_000]) == 1_000_000)
        #expect(CapexOverviewProseRemainderFill.roundingUnit([76_295_000]) == 1_000)
    }
}
