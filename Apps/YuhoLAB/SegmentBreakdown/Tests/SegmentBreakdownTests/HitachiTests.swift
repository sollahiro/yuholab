import Foundation
import Testing

@testable import SegmentBreakdown

/// 日立製作所 6501（本番 API 2026-11）: FY2023 に 5 区分 → 3 区分（regroup）、FY2026 に GEM → エナジー＋モビリティ（regroup）。
@Suite struct HitachiTests {
    static let json = """
        {"years":[
         {"fiscal_year":2026,"line_cut":true,"segments":[
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":3000,"prior":{"decision":"break","segment_key":"CI","from":["AUTO","GEM","CI"]}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2756,"prior":{"decision":"connect","segment_key":"DS"}},
          {"label":"エナジー","segment_key":"EN","value":3200,"prior":{"decision":"reorg","from":["AUTO","GEM"]}},
          {"label":"モビリティ","segment_key":"MOB","value":1320,"prior":{"decision":"reorg","from":["AUTO","GEM"]}},
          {"label":"その他","segment_key":"OTH","value":275,"prior":{"decision":"connect","segment_key":"OTH"}}],
          "reorgs":[{"kind":"regroup","from":[{"segment_key":"AUTO","value":0},{"segment_key":"GEM","value":3849},{"segment_key":"CI","value":2969}],
           "to":[{"segment_key":"EN","value":3200},{"segment_key":"MOB","value":1320},{"segment_key":"CI","value":3000}]}]},
         {"fiscal_year":2025,"line_cut":true,"segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":0,"prior":{"decision":"connect","segment_key":"AUTO"}},
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":2969,"prior":{"decision":"connect","segment_key":"CI"}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2653,"prior":{"decision":"connect","segment_key":"DS"}},
          {"label":"グリーンエナジー＆モビリティ","segment_key":"GEM","value":3849,"prior":{"decision":"connect","segment_key":"GEM"}},
          {"label":"その他","segment_key":"OTH","value":270,"prior":{"decision":"connect","segment_key":"OTH"}}]},
         {"fiscal_year":2024,"line_cut":false,"segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":1160,"prior":{"decision":"connect","segment_key":"AUTO"}},
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":2857,"prior":{"decision":"connect","segment_key":"CI"}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2432,"prior":{"decision":"connect","segment_key":"DS"}},
          {"label":"グリーンエナジー＆モビリティ","segment_key":"GEM","value":2980,"prior":{"decision":"connect","segment_key":"GEM"}},
          {"label":"日立建機","segment_key":"CM","value":0,"prior":{"decision":"connect","segment_key":"CM"}},
          {"label":"日立金属","segment_key":"MT","value":0,"prior":{"decision":"connect","segment_key":"MT"}},
          {"label":"その他","segment_key":"OTH","value":267,"prior":{"decision":"connect","segment_key":"OTH"}}]},
         {"fiscal_year":2023,"line_cut":true,"segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":1915,"prior":{"decision":"connect","segment_key":"AUTO"}},
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":2759,"prior":{"decision":"reorg","from":["EG","IT","IND","MOBO","LIFE"]}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2217,"prior":{"decision":"reorg","from":["EG","IT","IND","MOBO","LIFE"]}},
          {"label":"グリーンエナジー＆モビリティ","segment_key":"GEM","value":2432,"prior":{"decision":"reorg","from":["EG","IT","IND","MOBO","LIFE"]}},
          {"label":"日立建機","segment_key":"CM","value":474,"prior":{"decision":"connect","segment_key":"CM"}},
          {"label":"日立金属","segment_key":"MT","value":825,"prior":{"decision":"connect","segment_key":"MT"}},
          {"label":"その他","segment_key":"OTH","value":238,"prior":{"decision":"connect","segment_key":"OTH"}}],
          "reorgs":[{"kind":"regroup","from":[{"segment_key":"EG","value":1388},{"segment_key":"IT","value":1988},{"segment_key":"IND","value":737},{"segment_key":"MOBO","value":1420},{"segment_key":"LIFE","value":966}],
           "to":[{"segment_key":"CI","value":2759},{"segment_key":"DS","value":2217},{"segment_key":"GEM","value":2432}]}]},
         {"fiscal_year":2022,"line_cut":false,"segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":1591},
          {"label":"エネルギー","segment_key":"EG","value":1388},
          {"label":"日立建機","segment_key":"CM","value":1022},
          {"label":"日立金属","segment_key":"MT","value":915},
          {"label":"IT","segment_key":"IT","value":1988},
          {"label":"インダストリー","segment_key":"IND","value":737},
          {"label":"モビリティ","segment_key":"MOBO","value":1420},
          {"label":"その他","segment_key":"OTH","value":223},
          {"label":"ライフ","segment_key":"LIFE","value":966}]}]}
        """

    private func layout() throws -> BreakdownLayout {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(Self.json.utf8))
        return StackedLayout.make(
            columns: BreakdownBuilder.collapsingReorgs(
                BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" }))
    }

    /// 凡例（最新期）の色は区分ごとに別。系列が多くてパレットを一周しても、同じ列でかぶらない。
    @Test func latestColumnColorsAreDistinct() throws {
        let layout = try layout()
        let colors = layout.bars[4].map(\.colorIndex)
        #expect(Set(colors).count == colors.count)
        // 旧区分が多い FY2022 でも、再編先に寄せた色以外はかぶらない（その他・オートモティブ・建機・金属は別の色）。
        let other = ["OTH", "AUTO", "MT", "CM"].compactMap { key in layout.bars[0].first { $0.key == key }?.colorIndex }
        #expect(Set(other).count == other.count)
        #expect(Set(layout.bars[0].map(\.colorIndex)).count >= 7)
    }

    /// GEM → エナジー・モビリティの血筋は、毎年同じ位置（下端）に積まれ、帯は引かない。
    @Test func latestIsLargestFirstAndPastFollowsIt() throws {
        let layout = try layout()
        func order(_ column: Int) -> [String] { layout.bars[column].sorted { $0.y > $1.y }.map(\.key) }
        // 最新は大きい順に下から。古い年は最新の序列に合わせる（GEM・CI は行き先の位置、終了した区分は上）。
        #expect(order(4) == ["EN", "CI", "DS", "MOB", "OTH"])
        #expect(order(3) == ["GEM", "CI", "DS", "OTH"])
        // 26/03 の再編は GEM・コネクティブインダストリーズ → エナジー・モビリティ・コネクティブインダストリーズ（regroup）。
        // 対応が分からないので帯は引かず、「再編」の印も棒の中には出さない。
        #expect(layout.bars[4].allSatisfy { $0.mark == .none })
    }
}

/// 日立の本番データ（2026-11, get_segment_waterfall）: 旧モビリティ（FY2022）は GEM を経てエナジーの色の組に入るが、
/// FY2026 の新モビリティは同じキー（MOBO）を再利用する。エナジーとモビリティが同じ色になっていた。
@Suite struct HitachiReusedKeyTests {
    static let json = """
        {"years":[
         {"fiscal_year":2026,"line_cut":true,
          "reorg_links":[{"basis":"same_key","from":"CI","to":"CI"},{"basis":"jev","from":"GEM","to":"EN"}],
          "reorg_flows":[{"from":"GEM","kind":"successor","to":"EN"}],
          "segments":[
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":3000,"prior":{"decision":"break","segment_key":"CI","from":["CI"]}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2756,"prior":{"decision":"connect","segment_key":"DS"}},
          {"label":"エナジー","segment_key":"EN","value":3200,"prior":{"decision":"reorg","from":["AUTO","GEM"]}},
          {"label":"モビリティ","segment_key":"MOBO","value":1320,"prior":{"decision":"reorg","from":["AUTO","GEM"]}},
          {"label":"その他","segment_key":"OTH","value":275,"prior":{"decision":"connect","segment_key":"OTH"}}],
          "reorgs":[{"kind":"regroup","balanced":true,"from":[{"segment_key":"AUTO","value":0},{"segment_key":"GEM","value":3849}],
           "to":[{"segment_key":"EN","value":3200},{"segment_key":"MOBO","value":1320}]},
           {"kind":"replace","balanced":true,"from":[{"segment_key":"CI","value":2969}],"to":[{"segment_key":"CI","value":3000}]}]},
         {"fiscal_year":2025,"line_cut":true,"segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":0,"prior":{"decision":"connect","segment_key":"AUTO"}},
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":2969,"prior":{"decision":"connect","segment_key":"CI"}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2653,"prior":{"decision":"connect","segment_key":"DS"}},
          {"label":"グリーンエナジー＆モビリティ","segment_key":"GEM","value":3849,"prior":{"decision":"connect","segment_key":"GEM"}},
          {"label":"その他","segment_key":"OTH","value":270,"prior":{"decision":"connect","segment_key":"OTH"}}]},
         {"fiscal_year":2024,"line_cut":true,"segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":1160,"prior":{"decision":"connect","segment_key":"AUTO"}},
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":2857,"prior":{"decision":"connect","segment_key":"CI"}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2432,"prior":{"decision":"connect","segment_key":"DS"}},
          {"label":"グリーンエナジー＆モビリティ","segment_key":"GEM","value":2980,"prior":{"decision":"break","segment_key":"GEM"}},
          {"label":"その他","segment_key":"OTH","value":267,"prior":{"decision":"break","segment_key":"OTH"}}]},
         {"fiscal_year":2023,"line_cut":true,
          "reorg_links":[{"basis":"name","from":"MOBO","to":"GEM"},{"basis":"jev","from":"EG","to":"GEM"},{"basis":"jev","from":"IT","to":"DS"},
                         {"basis":"jev","from":"IND","to":"CI"},{"basis":"jev","from":"LIFE","to":"CI"}],
          "segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":1915,"prior":{"decision":"connect","segment_key":"AUTO"}},
          {"label":"コネクティブインダストリーズ","segment_key":"CI","value":2759,"prior":{"decision":"reorg","from":["EG","IND","MOBO","LIFE"]}},
          {"label":"デジタルシステム＆サービス","segment_key":"DS","value":2217,"prior":{"decision":"reorg","from":["IT"]}},
          {"label":"グリーンエナジー＆モビリティ","segment_key":"GEM","value":2432,"prior":{"decision":"reorg","from":["EG","IND","MOBO","LIFE"]}},
          {"label":"日立建機","segment_key":"CM","value":474,"prior":{"decision":"connect","segment_key":"CM"}},
          {"label":"日立金属","segment_key":"MT","value":825,"prior":{"decision":"connect","segment_key":"MT"}},
          {"label":"その他","segment_key":"OTH","value":238,"prior":{"decision":"connect","segment_key":"OTH"}}],
          "reorgs":[{"kind":"regroup","balanced":true,
           "from":[{"segment_key":"EG","value":1388},{"segment_key":"IND","value":737},{"segment_key":"MOBO","value":1420},{"segment_key":"LIFE","value":966}],
           "to":[{"segment_key":"CI","value":2759},{"segment_key":"GEM","value":2432}]},
           {"kind":"replace","balanced":true,"from":[{"segment_key":"IT","value":1988}],"to":[{"segment_key":"DS","value":2217}]}]},
         {"fiscal_year":2022,"line_cut":true,"segments":[
          {"label":"オートモティブシステム","segment_key":"AUTO","value":1591},
          {"label":"エネルギー","segment_key":"EG","value":1388},
          {"label":"日立建機","segment_key":"CM","value":1022},
          {"label":"日立金属","segment_key":"MT","value":915},
          {"label":"IT","segment_key":"IT","value":1988},
          {"label":"インダストリー","segment_key":"IND","value":737},
          {"label":"モビリティ","segment_key":"MOBO","value":1420},
          {"label":"その他","segment_key":"OTH","value":223},
          {"label":"ライフ","segment_key":"LIFE","value":966}]}]}
        """

    @Test func reusedKeyDoesNotShareColorWithEnergy() throws {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(Self.json.utf8))
        let layout = StackedLayout.make(
            columns: BreakdownBuilder.collapsingReorgs(
                BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" }))
        let latest = layout.bars[layout.bars.count - 1].map(\.colorIndex)
        #expect(Set(latest).count == latest.count)
    }
}

@Suite struct NormalizedLayoutTests {
    @Test func everyColumnFillsTheSameHeight() throws {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(HitachiReusedKeyTests.json.utf8))
        let columns = BreakdownBuilder.collapsingReorgs(
            BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" })
        let layout = StackedLayout.make(columns: columns, normalized: true)
        #expect(layout.isNormalized)
        #expect(layout.axisMax == 1)
        let heights = layout.bars.map { $0.reduce(0) { $0 + $1.height } }
        for height in heights { #expect(abs(height - heights[0]) < 1e-9) }
        #expect(!StackedLayout.make(columns: columns).isNormalized)
    }
}

@Suite struct AxisZeroTests {
    /// 縦軸の下端が -0.0 だと、軸の目盛りが「-0.0」と描かれる。
    @Test func axisMinIsPositiveZeroWithoutNegatives() throws {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(HitachiReusedKeyTests.json.utf8))
        let columns = BreakdownBuilder.collapsingReorgs(
            BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" })
        let layout = StackedLayout.make(columns: columns)
        #expect(layout.axisMin == 0)
        #expect(layout.axisMin.sign == .plus)
    }
}

/// トリプルアイズ 5026（本番 API 2026-11）: FY2024 に GPU サーバー事業が増え、旧の AI ソリューション（98%）は同じキーで続く。
/// 旧 3 区分を GPU（オレンジ）の 1 本にまとめず、AI ソリューションの色のまま続ける。
@Suite struct TripleIZETests {
    static let json = """
        {"years":[
         {"fiscal_year":2026,"line_cut":true,"segments":[
          {"label":"AIソリューション事業","segment_key":"AI","value":4810,"prior":{"decision":"connect","segment_key":"AI"}},
          {"label":"GPUサーバー事業","segment_key":"GPU","value":912,"prior":{"decision":"break","segment_key":"GPU"}}]},
         {"fiscal_year":2025,"line_cut":false,"segments":[
          {"label":"AIソリューション事業","segment_key":"AI","value":4613,"prior":{"decision":"connect","segment_key":"AI"}},
          {"label":"GPUサーバー事業","segment_key":"GPU","value":1101,"prior":{"decision":"connect","segment_key":"GPU"}}]},
         {"fiscal_year":2024,"line_cut":true,
          "reorg_links":[{"basis":"same_key","from":"AI","to":"AI"}],
          "reorg_flows":[{"from":"AI","kind":"restated","to":"AI"}],
          "segments":[
          {"label":"AIソリューション事業","segment_key":"AI","value":3029,"prior":{"decision":"break","from":["OTH","TRN","AI"],"segment_key":"AI"}},
          {"label":"GPUサーバー事業","segment_key":"GPU","value":1381,"prior":{"decision":"reorg","from":["OTH","TRN","AI"]}}],
          "reorgs":[{"kind":"regroup","from":[{"segment_key":"OTH","value":8},{"segment_key":"TRN","value":36},{"segment_key":"AI","value":2301}],
           "to":[{"segment_key":"GPU","value":1381},{"segment_key":"AI","value":3029}]}]},
         {"fiscal_year":2023,"line_cut":false,"segments":[
          {"label":"AIソリューション事業","segment_key":"AI","value":2301,"prior":{"decision":"connect","segment_key":"AI"}},
          {"label":"その他","segment_key":"OTH","value":8,"prior":{"decision":"connect","segment_key":"OTH"}},
          {"label":"研修事業","segment_key":"TRN","value":36,"prior":{"decision":"connect","segment_key":"TRN"}}]},
         {"fiscal_year":2022,"line_cut":false,"segments":[
          {"label":"AIソリューション事業","segment_key":"AI","value":2382},
          {"label":"その他","segment_key":"OTH","value":9},
          {"label":"研修事業","segment_key":"TRN","value":32}]}]}
        """

    @Test func continuingSegmentKeepsItsColorAndIsNotMergedIntoTheNewOne() throws {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(Self.json.utf8))
        let layout = StackedLayout.make(
            columns: BreakdownBuilder.collapsingReorgs(
                BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" }))
        func color(_ column: Int, _ label: String) -> Int? {
            layout.bars[column].first { $0.label == label }?.colorIndex
        }
        let ai = color(4, "AIソリューション事業")
        #expect(ai != nil)
        #expect(color(0, "AIソリューション事業") == ai)
        #expect(color(2, "AIソリューション事業") == ai)
        #expect(color(4, "GPUサーバー事業") != ai)
        // 旧 3 区分は 1 本にまとめず、GPU の名前の棒も作らない。
        #expect(layout.bars[0].count == 3)
        #expect(layout.bars[0].allSatisfy { $0.label != "GPUサーバー事業" })
    }
}

/// 日本ペイント 4612（本番 API 2026-12）: FY2022 の再編で 日本 が NIPSEA の色に寄ってしまわない。
@Suite struct NipponPaintTests {
    static let json = """
        {"years":[
         {"fiscal_year":2023,"line_cut":true,"segments":[
          {"label":"米州","segment_key":"AM","value":109,"prior":{"decision":"connect","segment_key":"AM"}},
          {"label":"日本","segment_key":"JP","value":201,"prior":{"decision":"connect","segment_key":"JP"}},
          {"label":"NIPSEA","segment_key":"NS","value":771,"prior":{"decision":"connect","segment_key":"NS"}}]},
         {"fiscal_year":2022,"line_cut":true,
          "reorg_links":[{"basis":"same_key","from":"JP","to":"JP"},{"basis":"jev","from":"AS","to":"NS"}],
          "segments":[
          {"label":"米州","segment_key":"AM","value":99,"prior":{"decision":"connect","segment_key":"AM"}},
          {"label":"日本","segment_key":"JP","value":186,"prior":{"decision":"break","from":["AS","OT","JP"],"segment_key":"JP"}},
          {"label":"NIPSEA","segment_key":"NS","value":708,"prior":{"decision":"reorg","from":["AS","OT","JP"]}}],
          "reorgs":[{"kind":"regroup","balanced":true,
           "from":[{"segment_key":"AS","value":530},{"segment_key":"OT","value":50},{"segment_key":"JP","value":164}],
           "to":[{"segment_key":"NS","value":708},{"segment_key":"JP","value":186}]}]},
         {"fiscal_year":2021,"line_cut":true,"segments":[
          {"label":"米州","segment_key":"AM","value":76},
          {"label":"アジア","segment_key":"AS","value":530},
          {"label":"日本","segment_key":"JP","value":164},
          {"label":"その他","segment_key":"OT","value":50}]}]}
        """

    @Test func japanKeepsItsOwnColorAgainstNipsea() throws {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(Self.json.utf8))
        let layout = StackedLayout.make(
            columns: BreakdownBuilder.collapsingReorgs(
                BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" }))
        let latest = layout.bars[layout.bars.count - 1].map(\.colorIndex)
        #expect(Set(latest).count == latest.count)
    }

    @Test func regionalLabelsAreDetectedByName() {
        #expect(BreakdownBuilder.isRegionalLabel("タイ"))
        #expect(BreakdownBuilder.isRegionalLabel("アジア・オセアニア"))
        #expect(BreakdownBuilder.isRegionalLabel("その他"))
        #expect(BreakdownBuilder.isRegionalLabel("アセアン"))
        #expect(BreakdownBuilder.isRegionalLabel("中華圏"))
        #expect(BreakdownBuilder.isRegionalLabel("大洋州"))
        #expect(BreakdownBuilder.isRegionalLabel("仏国"))
        #expect(BreakdownBuilder.isRegionalLabel("日・米・欧"))
        #expect(BreakdownBuilder.isRegionalLabel("南アフリカ"))
        #expect(BreakdownBuilder.isRegionalLabel("ミクロネシア"))
        #expect(BreakdownBuilder.isRegionalLabel("イーストアジア"))
        #expect(BreakdownBuilder.isRegionalLabel("グローバルサウス"))
        #expect(BreakdownBuilder.isRegionalLabel("その他の地域"))
        #expect(BreakdownBuilder.isRegionalLabel("EU事業"))
        #expect(BreakdownBuilder.isRegionalLabel("非継続事業への振替"))
        #expect(!BreakdownBuilder.isRegionalLabel("印刷"))
        #expect(!BreakdownBuilder.isRegionalLabel("米穀"))
        #expect(!BreakdownBuilder.isRegionalLabel("NIPSEA"))
        #expect(!BreakdownBuilder.isRegionalLabel("加工食品"))
        #expect(!BreakdownBuilder.isRegionalLabel("DuluxGroup"))
    }
}
