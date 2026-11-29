import Foundation
import Testing

@testable import SegmentBreakdown

@Suite struct RibbonTests {
    private func columns(_ json: String) throws -> [BreakdownColumnInput] {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(json.utf8))
        return BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" }
    }

    // 旧 A(100)・B(60)・C(40)・D(20) → 新 X(130)・Y(70)。A は続き、B は X へ、C は分割、D は終了。
    private let json = """
        {"years":[
         {"fiscal_year":2026,"segments":[
           {"label":"X","segment_key":"X","value":130},{"label":"Y","segment_key":"Y","value":70}],
          "reorgs":[{"kind":"regroup","from":[{"segment_key":"B","value":60},{"segment_key":"C","value":40},{"segment_key":"D","value":20}],
                     "to":[{"segment_key":"Y","value":70}]}],
          "reorg_flows":[{"from":"A","to":"X","kind":"rename"},{"from":"B","to":"X","kind":"successor"},
                         {"from":"C","to":"X","kind":"split"},{"from":"C","to":"Y","kind":"split"},
                         {"from":"A","to":"X","kind":"unknown_kind"}],
          "reorg_ends":[{"from":"D","basis":"jev"}],
          "reorg_splits":[{"from":"C","to":["X","Y"],"basis":"jev"}]},
         {"fiscal_year":2025,"segments":[
           {"label":"A","segment_key":"A","value":100},{"label":"B","segment_key":"B","value":60},
           {"label":"C","segment_key":"C","value":40},{"label":"D","segment_key":"D","value":20}]}]}
        """

    @Test func drawsOnlyServerFlowsAndMarksEndsAndSplits() throws {
        let cols = try columns(json)
        #expect(cols[1].flows.count == 4)
        let layout = StackedLayout.make(columns: cols)
        #expect(layout.ribbons.map(\.id).sorted() == ["0|A|X", "0|B|X", "0|C|X", "0|C|Y"])
        func bar(_ column: Int, _ key: String) throws -> BreakdownBar {
            try #require(layout.bars[column].first { $0.key == key })
        }
        #expect(try bar(0, "D").mark == .closed)
        #expect(try bar(0, "C").mark == .split)
        #expect(try bar(0, "B").mark == BreakdownMark.none)
        #expect(try bar(1, "X").mark == BreakdownMark.none)
        // 同じ行き先に入る 2 本は、右端を旧区分の値の比で分け、重ならず棒の高さを埋める。
        let target = try bar(1, "X")
        let incoming = layout.ribbons.filter { $0.toKey == "X" && $0.style != .split }
            .sorted { $0.rightTop < $1.rightTop }
        #expect(incoming.count == 2)
        #expect(abs(incoming[0].rightTop - target.y) < 1e-9)
        #expect(abs(incoming[0].rightBottom - incoming[1].rightTop) < 1e-9)
        #expect(abs(incoming[1].rightBottom - (target.y + target.height)) < 1e-9)
        // 左端は旧区分の棒の高さ全体。
        let from = try bar(0, "B")
        let b = try #require(layout.ribbons.first { $0.fromKey == "B" })
        #expect(abs(b.leftTop - from.y) < 1e-9 && abs(b.leftBottom - from.y - from.height) < 1e-9)
        // 分割の枝は金額によらず同じ太さ。
        for ribbon in layout.ribbons where ribbon.style == .split {
            #expect(abs((ribbon.leftBottom - ribbon.leftTop) - StackedLayout.splitRibbonHeight) < 1e-9)
            #expect(abs((ribbon.rightBottom - ribbon.rightTop) - StackedLayout.splitRibbonHeight) < 1e-9)
        }
    }

    @Test func oldServersDrawNoRibbons() throws {
        let cols = try columns(
            """
            {"years":[
             {"fiscal_year":2026,"segments":[{"label":"A","segment_key":"A","value":1,"prior":{"decision":"connect","segment_key":"A"}}]},
             {"fiscal_year":2025,"segments":[{"label":"A","segment_key":"A","value":1}]}]}
            """)
        #expect(StackedLayout.make(columns: cols).ribbons.isEmpty)
    }

    // 統合で過去の年を 1 本にまとめた場合、帯はまとめた行から出る。
    @Test func collapsedMergeKeepsOneRibbonPerYear() throws {
        let cols = BreakdownBuilder.collapsingReorgs(
            try columns(
                """
                {"years":[
                 {"fiscal_year":2026,"segments":[{"label":"食品","segment_key":"F","value":300,"prior":{"decision":"reorg","from":["P","M"]}}],
                  "reorgs":[{"kind":"merge","from":[{"segment_key":"P","value":100},{"segment_key":"M","value":50}],"to":[{"segment_key":"F","value":300}]}],
                  "reorg_flows":[{"from":"P","to":"F","kind":"group"},{"from":"M","to":"F","kind":"group"}]},
                 {"fiscal_year":2025,"segments":[{"label":"加工","segment_key":"P","value":100,"prior":{"decision":"connect","segment_key":"P"}},{"label":"水産","segment_key":"M","value":50,"prior":{"decision":"connect","segment_key":"M"}}],
                  "reorg_flows":[{"from":"P","to":"P","kind":"continue"},{"from":"M","to":"M","kind":"continue"}]},
                 {"fiscal_year":2024,"segments":[{"label":"加工","segment_key":"P","value":90},{"label":"水産","segment_key":"M","value":40}]}]}
                """))
        let layout = StackedLayout.make(columns: cols)
        #expect(layout.ribbons.map(\.id).sorted() == ["0|merged|0|F|merged|1|F", "1|merged|1|F|F"])
    }
    // 地域別: 同じ塊の年は、同じキーの地域を帯でつなぐ。塊が変わる年は、同じ構成の地域だけつなぐ。
    @Test func geographyRegionsAreConnectedWithRibbons() throws {
        let response = try JSONDecoder().decode(
            GeographyWaterfallResponse.self,
            from: Data(
                """
                {"years":[
                 {"fy_end":"2026-03-31","comparable_group":0,"comparable_regions":[
                   {"region":"japan","members":["japan"],"value":50},{"region":"asia","members":["asia"],"value":30},
                   {"region":"europe","members":["europe"],"value":20}]},
                 {"fy_end":"2025-03-31","comparable_group":0,"comparable_regions":[
                   {"region":"japan","members":["japan"],"value":45},{"region":"asia","members":["asia"],"value":25},
                   {"region":"europe","members":["europe"],"value":22}]},
                 {"fy_end":"2024-03-31","comparable_group":1,"comparable_regions":[
                   {"region":"japan","members":["japan"],"value":40},{"region":"americas","members":["americas"],"value":35}]}]}
                """.utf8))
        let cols = BreakdownBuilder.geographyColumns(response) { $0.fyEnd ?? "" }
        let layout = StackedLayout.make(columns: cols)
        // 2024→2025 は日本だけ、2025→2026 は全地域。
        #expect(
            layout.ribbons.map(\.id).sorted() == [
                "0|japan|japan", "1|asia|asia", "1|europe|europe", "1|japan|japan",
            ])
    }
}
