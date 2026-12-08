// SPEC_ORACLE / SPEC_INVARIANT: capex マトリクスの組み立て。
// 書類単位のフロー選択、EntityTotal、欠測 null、HTML ラベル非結合。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct CapexNormalizerTests {
    private func fact(
        tag: String, member: String?, value: Double, instant: Bool = false
    ) -> BreakdownFact {
        let period = instant ? "CurrentYearInstant" : "CurrentYearDuration"
        let context: String
        let dimensions: [String: String]
        if let member {
            context = "\(period)_\(member)"
            dimensions = ["OperatingSegmentsAxis": member]
        } else {
            context = period
            dimensions = [:]
        }
        return BreakdownFact(
            tag: tag, contextRef: context, dimensions: dimensions, value: value,
            label: nil, unitRef: "JPY", decimals: "0")
    }

    @Test func prefersCapitalExpendituresOverNoncurrentAdditionsAtDocumentLevel() {
        #expect(
            CapexNormalizer.flowMetric(
                capitalExpendituresPresent: true, noncurrentAssetAdditionsPresent: true)
                == capexFlowMetricCapitalExpenditures)
        #expect(
            CapexNormalizer.flowMetric(
                capitalExpendituresPresent: false, noncurrentAssetAdditionsPresent: true)
                == capexFlowMetricNoncurrentAssetAdditions)
        #expect(
            CapexNormalizer.flowMetric(
                capitalExpendituresPresent: false, noncurrentAssetAdditionsPresent: false) == nil)
    }

    @Test func doesNotMixCapitalExpendituresAndAdditionsOnTheSameFiling() throws {
        let facts = [
            fact(tag: "CapitalExpendituresIFRS", member: "SegAMember", value: 10),
            fact(tag: "AdditionsToNoncurrentAssetsIFRS", member: "SegAMember", value: 999),
            fact(tag: "CapitalExpendituresIFRS", member: nil, value: 10),
        ]
        let snapshot = try #require(
            CapexNormalizer.normalize(
                facts: facts, capitalExpendituresPresent: true,
                noncurrentAssetAdditionsPresent: true))
        #expect(snapshot.axis == breakdownAxisCapex)
        #expect(snapshot.flowMetric == capexFlowMetricCapitalExpenditures)
        #expect(snapshot.flow?.denominator == 10)
        #expect(snapshot.flow?.denominatorTag == "CapitalExpendituresIFRS")
        let segment = try #require(snapshot.rows.first { $0.rowKind == "segment" })
        #expect(segment.flow == 10)
        #expect(segment.flow != 999)
        let json = snapshot.jsonObject()
        #expect(json["amount"] == nil)
        #expect(json["denominator"] == nil)
        #expect(json["flow_metric"] as? String == capexFlowMetricCapitalExpenditures)
        let rows = try #require(json["rows"] as? [[String: Any]])
        #expect(rows.first?["amount"] == nil)
        #expect(rows.first?[capexCellFlow] as? Double == 10)
    }

    @Test func usesNoncurrentAdditionsWhenCapitalExpendituresAreAbsent() throws {
        let facts = [
            fact(tag: "AdditionsToNoncurrentAssetsIFRS", member: "SegAMember", value: 20),
            fact(tag: "AdditionsToNoncurrentAssetsIFRS", member: nil, value: 20),
        ]
        let snapshot = try #require(
            CapexNormalizer.normalize(
                facts: facts, capitalExpendituresPresent: false,
                noncurrentAssetAdditionsPresent: true))
        #expect(snapshot.flowMetric == capexFlowMetricNoncurrentAssetAdditions)
        #expect(snapshot.flow?.denominator == 20)
    }

    @Test func keepsHtmlOverviewRowsUnjoinedFromXbrlMembers() throws {
        let facts = [
            fact(tag: "CapitalExpendituresIFRS", member: "HealthcareReportableSegmentsMember", value: 10),
            fact(tag: "CapitalExpendituresIFRS", member: nil, value: 10),
        ]
        let html = try #require(
            BreakdownNormalizer.normalizeCapitalExpendituresOverview(
                segments: [
                    CapexSegmentPayload(
                        segmentName: "ヘルスケア", investmentAmount: 5, yoyPercent: nil,
                        description: "工場")
                ]))
        let snapshot = try #require(
            CapexNormalizer.normalize(
                facts: facts, capitalExpendituresPresent: true,
                noncurrentAssetAdditionsPresent: false, overviewHTML: html))
        let assetRow = try #require(
            snapshot.rows.first { $0.labelRaw == "HealthcareReportableSegmentsMember" })
        #expect(assetRow.flow == 10)
        #expect(assetRow.capitalExpendituresOverview == nil)
        let htmlRow = try #require(snapshot.rows.first { $0.labelRaw == "ヘルスケア" })
        #expect(htmlRow.capitalExpendituresOverview == 5)
        #expect(htmlRow.flow == nil)
        #expect(htmlRow.description == "工場")
        #expect(snapshot.capitalExpendituresOverview == nil)
    }

    @Test func returnsNilWhenNothingIsDisclosed() {
        #expect(
            CapexNormalizer.normalize(
                facts: [], capitalExpendituresPresent: false,
                noncurrentAssetAdditionsPresent: false) == nil)
    }

    @Test func companyTotalOnlyFlowKeepsEntityTotalRow() throws {
        let snapshot = try #require(
            CapexNormalizer.normalize(
                facts: [], capitalExpendituresPresent: true,
                noncurrentAssetAdditionsPresent: false,
                flowCompanyTotal: (50, "CapitalExpendituresIFRS")))
        let entity = try #require(
            snapshot.rows.first { $0.labelRaw == Xbrl.entityTotalMemberName })
        #expect(entity.rowKind == breakdownRowKindEntityTotal)
        #expect(entity.flow == 50)
        #expect(snapshot.flow?.denominator == 50)
        #expect(snapshot.flowMetric == capexFlowMetricCapitalExpenditures)
    }

    @Test func usesEntityTotalAsFlowDenominatorWhenSegmentSumDiffersByRounding() throws {
        let facts = [
            fact(tag: "CapitalExpendituresIFRS", member: "SegAMember", value: 80),
            fact(tag: "CapitalExpendituresIFRS", member: "ReconcilingItemsMember", value: 18),
            fact(tag: "CapitalExpendituresIFRS", member: nil, value: 100),
        ]
        let snapshot = try #require(
            CapexNormalizer.normalize(
                facts: facts, capitalExpendituresPresent: true,
                noncurrentAssetAdditionsPresent: false))
        #expect(snapshot.flow?.denominator == 100)
        #expect(snapshot.needsReview == false)
        let additive = snapshot.rows
            .filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
            .compactMap(\.flow).reduce(0, +)
        #expect(additive == 98)
        #expect(additive != snapshot.flow?.denominator)
    }

    @Test func doesNotUseAdditiveSumAsFlowDenominatorWhenEntityTotalIsMissing() throws {
        let facts = [
            fact(tag: "CapitalExpendituresIFRS", member: "SegAMember", value: 80),
            fact(tag: "CapitalExpendituresIFRS", member: "ReconcilingItemsMember", value: 20),
        ]
        let snapshot = try #require(
            CapexNormalizer.normalize(
                facts: facts, capitalExpendituresPresent: true,
                noncurrentAssetAdditionsPresent: false))
        #expect(snapshot.flow == nil)
        #expect(snapshot.rows.contains { $0.rowKind == "segment" && $0.flow == 80 })
        #expect(snapshot.needsReview == false)
    }

    @Test func overlaysUndimensionedCompanyTotalWhenEntityTotalMemberIsMissing() throws {
        let facts = [
            fact(tag: "CapitalExpendituresIFRS", member: "SegAMember", value: 80),
        ]
        let snapshot = try #require(
            CapexNormalizer.normalize(
                facts: facts, capitalExpendituresPresent: true,
                noncurrentAssetAdditionsPresent: false,
                flowCompanyTotal: (100, "CapitalExpendituresIFRS")))
        #expect(snapshot.flow?.denominator == 100)
        #expect(snapshot.needsReview == true)
        #expect(snapshot.warnings.contains("capital_expenditures_segment_sum_far_from_total"))
        #expect(snapshot.rows.contains { $0.rowKind == "segment" && $0.flow == 80 })
    }
}
