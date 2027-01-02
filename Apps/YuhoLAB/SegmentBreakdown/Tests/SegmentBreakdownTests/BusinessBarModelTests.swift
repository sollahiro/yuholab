import Foundation
import Testing

@testable import SegmentBreakdown

@Suite struct BusinessBarModelTests {
    private func row(
        _ label: String, _ sales: Double?, prior: Double? = nil, kind: String = "segment",
        basis: String? = "business", profit: Double? = nil
    ) -> BreakdownResponse.Row {
        BreakdownResponse.Row(
            label: label, rowKind: kind, segmentKey: label, segmentBasis: basis, amount: nil,
            externalSales: sales.map { .init(value: $0) }, profit: profit.map { .init(value: $0) },
            priorYearExternalSales: prior.map { .init(value: $0) })
    }

    @Test func slicesAreSortedBySalesWithShareAndYoY() throws {
        let model = try #require(
            BusinessBar.build(rows: [row("B", 30, prior: 20), row("A", 70, prior: 100)]))
        #expect(model.slices.map(\.label) == ["A", "B"])
        #expect(model.total == 100)
        #expect(model.slices[0].share == 0.7)
        #expect(abs((model.slices[0].yoy ?? 0) - (-0.3)) < 1e-9)
        #expect(abs((model.slices[1].yoy ?? 0) - 0.5) < 1e-9)
        #expect(model.slices.map(\.colorIndex) == [0, 1])
    }

    @Test func segmentMissingFromPriorColumnIsNewWhenPriorIsKnown() throws {
        let model = try #require(BusinessBar.build(rows: [row("A", 70, prior: 60), row("N", 30)]))
        #expect(model.slices[1].prior == .newSegment)
        #expect(model.slices[1].yoy == nil)
    }

    @Test func oldRowsWithoutAnyPriorShowNothing() throws {
        let model = try #require(BusinessBar.build(rows: [row("A", 70), row("B", 30)]))
        #expect(model.slices.allSatisfy { $0.prior == .unavailable && $0.yoy == nil })
    }

    @Test func zeroPriorHasNoYoY() throws {
        let model = try #require(BusinessBar.build(rows: [row("A", 70, prior: 0), row("B", 30, prior: 10)]))
        #expect(model.slices[0].yoy == nil)
        #expect(model.slices[0].prior == .value(0))
    }

    @Test func nonSegmentGeographicAndEmptyRowsAreIgnored() throws {
        let model = try #require(
            BusinessBar.build(rows: [
                row("A", 70), row("B", 30), row("調整額", -5, kind: "reconciling"),
                row("小計", 100, kind: "subtotal"), row("日本", 50, basis: "geographic"), row("空", nil),
            ]))
        #expect(model.slices.map(\.label) == ["A", "B"])
    }

    @Test func marginIsProfitOverExternalSalesAndNilWithoutProfit() throws {
        let model = try #require(BusinessBar.build(rows: [row("A", 80, profit: 8), row("B", 20, profit: -2), row("C", 10)]))
        #expect(model.slices[0].margin == 0.1)
        #expect(model.slices[1].margin == -0.1)
        #expect(model.slices[2].margin == nil)
    }

    @Test func fewerThanTwoSegmentsGivesNoBar() {
        #expect(BusinessBar.build(rows: [row("A", 100)]) == nil)
        #expect(BusinessBar.build(rows: []) == nil)
    }
}

struct SegmentRowsColumnTests {
    @Test func geographicSegmentsBecomeOneColumnOfExternalSales() throws {
        let json = """
            {"doc_id":"D1","breakdown":{"sales_basis":"bank","rows":[
              {"label":"日本","row_kind":"segment","segment_key":"jp","segment_basis":"geographic","external_sales":{"value":700}},
              {"label":"米国","row_kind":"segment","segment_basis":"geographic","external_sales":{"value":300}},
              {"label":"欧州","row_kind":"segment","segment_basis":"geographic"}]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        #expect(response.breakdown?.salesBasis == "bank")
        let column = BreakdownBuilder.segmentRowsColumn(label: "FY2026", rows: response.breakdown?.rows ?? [])
        #expect(column.label == "FY2026")
        #expect(column.items.map(\.key) == ["jp", "米国"])
        #expect(column.items.map(\.value) == [700, 300])
    }
}

struct GeoLinkColumnsTests {
    private let json = """
        {"years":[
          {"fy_end":"2026-03-31","fiscal_year":2026,"source":"segment",
           "segment_rows":[{"label":"日本","value":500},{"label":"米国","value":300},{"label":"カナダ","value":100}],
           "geo_links":[{"from":"日本","to":"日本","kind":"same"},
                        {"from":"北米","to":"米国","kind":"overlap"},
                        {"from":"北米","to":"カナダ","kind":"overlap"}]},
          {"fy_end":"2025-03-31","fiscal_year":2025,"source":"segment",
           "segment_rows":[{"label":"日本","value":450},{"label":"北米","value":400}]}]}
        """

    @Test func columnsFollowGeoLinksAndBranchesAreSplitBands() throws {
        let response = try JSONDecoder().decode(GeographyWaterfallResponse.self, from: Data(json.utf8))
        let columns = BreakdownBuilder.geographyColumns(response) { $0.fyEnd ?? "" }
        #expect(columns.map(\.label) == ["2025-03-31", "2026-03-31"])
        #expect(columns[0].flows.isEmpty)
        let latest = columns[1]
        #expect(latest.items.map(\.key) == ["日本", "米国", "カナダ"])
        // 日本は 1 対 1 の実線。北米は米国・カナダに枝分かれ（枝の帯）。
        #expect(latest.flows.contains(BreakdownFlow(fromKey: "日本", toKey: "日本", style: .solid)))
        #expect(latest.flows.contains(BreakdownFlow(fromKey: "北米", toKey: "米国", style: .split)))
        #expect(latest.flows.contains(BreakdownFlow(fromKey: "北米", toKey: "カナダ", style: .split)))
        #expect(latest.items[1].link == .connect("北米"))
    }
}

struct GeoLinkSupplementTests {
    @Test func sameRegionCodeInTheSameGroupFillsMissingGeoLinks() throws {
        let json = """
            {"years":[
              {"fy_end":"2026-03-31","comparable_group":0,"source":"segment",
               "regions":[{"label":"日本","region":"japan","value":500},{"label":"欧州","region":"europe","value":100}],
               "segment_rows":[{"label":"日本","value":500},{"label":"欧州","value":100}],
               "geo_links":[{"from":"日本","to":"日本","kind":"same"}]},
              {"fy_end":"2025-03-31","comparable_group":0,"source":"segment",
               "regions":[{"label":"日本","region":"japan","value":450},{"label":"欧州","region":"europe","value":120}],
               "segment_rows":[{"label":"日本","value":450},{"label":"欧州","value":120}]}]}
            """
        let response = try JSONDecoder().decode(GeographyWaterfallResponse.self, from: Data(json.utf8))
        let latest = try #require(BreakdownBuilder.geographyColumns(response) { $0.fyEnd ?? "" }.last)
        #expect(latest.flows.contains(BreakdownFlow(fromKey: "欧州", toKey: "欧州", style: .solid)))
        #expect(latest.items[1].link == .connect("欧州"))
    }
}
