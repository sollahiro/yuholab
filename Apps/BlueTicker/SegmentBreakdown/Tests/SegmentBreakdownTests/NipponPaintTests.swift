import Foundation
import Testing

@testable import SegmentBreakdown

/// 日本ペイント 4612（本番 API 2026-12、doc_id S100QGT0）: FY2022 に アジア・その他・日本 → NIPSEA・日本（regroup）。
@Suite struct NipponPaintTests {
    static let json = """
        {"years":[
         {"fiscal_year":2022,"line_cut":true,"segments":[
          {"label":"米州","segment_key":"AM","value":99540,"prior":{"decision":"connect","segment_key":"AM"}},
          {"label":"DuluxGroup","segment_key":"DX","value":314902,"prior":{"decision":"reorg","from":["OC"]}},
          {"label":"日本","segment_key":"JP","value":186062,"prior":{"decision":"break","segment_key":"JP","from":["AS","OTH","JP"]}},
          {"label":"NIPSEA","segment_key":"NP","value":708515,"prior":{"decision":"reorg","from":["AS","OTH","JP"]}}],
          "reorgs":[
           {"kind":"regroup","balanced":true,"from":[{"segment_key":"AS","value":530216},{"segment_key":"OTH","value":50778},{"segment_key":"JP","value":164635}],
            "to":[{"segment_key":"NP","value":708515},{"segment_key":"JP","value":186062}]},
           {"kind":"replace","balanced":true,"from":[{"segment_key":"OC","value":176237}],"to":[{"segment_key":"DX","value":314902}]}],
          "reorg_links":[{"basis":"same_key","from":"JP","to":"JP"},{"basis":"jev","from":"AS","to":"NP"},{"basis":"jev","from":"OC","to":"DX"}],
          "reorg_flows":[{"from":"AM","kind":"continue","to":"AM"},{"from":"JP","kind":"restated","to":"JP"},{"from":"AS","kind":"successor","to":"NP"},{"from":"OC","kind":"successor","to":"DX"}]},
         {"fiscal_year":2021,"line_cut":true,"segments":[
          {"label":"米州","segment_key":"AM","value":76408},
          {"label":"アジア","segment_key":"AS","value":530216},
          {"label":"日本","segment_key":"JP","value":164635},
          {"label":"オセアニア","segment_key":"OC","value":176237},
          {"label":"その他","segment_key":"OTH","value":50778}]}]}
        """

    /// 続く日本は、組の大部分を占める NIPSEA の色に寄せない。
    @Test func continuingSegmentKeepsItsOwnColor() throws {
        let response = try JSONDecoder().decode(SegmentWaterfallResponse.self, from: Data(Self.json.utf8))
        let layout = StackedLayout.make(
            columns: BreakdownBuilder.collapsingReorgs(
                BreakdownBuilder.segmentColumns(response) { "FY\($0.fiscalYear ?? 0)" }))
        let latest = layout.bars[1].map(\.colorIndex)
        #expect(Set(latest).count == latest.count)
        let japan = try #require(layout.bars[1].first { $0.key == "JP" })
        #expect(layout.bars[0].first { $0.key == "JP" }?.colorIndex == japan.colorIndex)
    }

    private func rows(_ pairs: [(String, String)]) -> [BreakdownResponse.Row] {
        pairs.map { BreakdownResponse.Row(label: $0.0, rowKind: "segment", segmentBasis: $0.1) }
    }

    /// 事業名の区分がある会社は地域カードを出す。国・地域とその他だけの会社は出さない（区分名は本番の最新期）。
    @Test func regionCardIsHiddenOnlyWhenEverySegmentIsRegional() {
        let nipponPaint = rows([
            ("日本", "geographic"), ("米州", "geographic"), ("NIPSEA", "business"),
            ("DuluxGroup", "business"), ("AOC", "business"),
        ])
        #expect(!BreakdownBuilder.segmentsAreRegional(nipponPaint))
        let withCountries = rows([
            ("日本", "geographic"), ("中国", "geographic"), ("タイ", "business"), ("その他", "business"),
        ])
        #expect(BreakdownBuilder.segmentsAreRegional(withCountries))
        for name in [
            "中華圏", "東南・南アジア地域", "その他の地域", "北米他", "欧米", "大洋州", "ミクロネシア", "仏国",
            "中国大陸事業", "イーストアジア", "グローバルサウス", "EU事業", "米州地域",
        ] {
            #expect(BreakdownBuilder.isRegionName(name), "\(name)")
        }
        for name in ["タイヤ事業", "サーモス", "物流事業", "トラベルリテール事業", "生産及びOEM事業"] {
            #expect(!BreakdownBuilder.isRegionName(name), "\(name)")
        }
        #expect(!BreakdownBuilder.segmentsAreRegional(rows([("建設", "business"), ("その他", "business")])))
    }
}
