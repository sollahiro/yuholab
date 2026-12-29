import Foundation
import Testing

@testable import SegmentBreakdown

@Suite struct GeoMapModelTests {
    private let expansion = GeoExpansion(
        countries: ["JP", "CN", "KR", "US", "CA", "MX", "DE", "FR", "BR"],
        regions: [
            "R:ASIA": ["CN", "JP", "KR"],
            "R:EAST_ASIA": ["CN", "JP", "KR"],
            "R:NORTH_AMERICA": ["CA", "MX", "US"],
            "R:EUROPE": ["DE", "FR"],
        ])

    private func row(_ label: String, _ value: Double, _ kind: String = "KEYS", keys: [String] = [],
        parent: String? = nil, base: [String] = [], except: [String] = []) -> GeoRowInput
    {
        GeoRowInput(label: label, value: value, kind: kind, keys: keys, parent: parent, base: base, except: except)
    }

    private func model(_ rows: [GeoRowInput]) throws -> GeoMapModel {
        try GeoMapModel.build(rows: rows, expansion: expansion).get()
    }

    @Test func regionKeysPaintTheirCountries() throws {
        let m = try model([row("日本", 50, keys: ["JP"]), row("北米", 30, keys: ["R:NORTH_AMERICA"])])
        #expect(m.fills["JP"] == 0)
        #expect(m.fills["US"] == 1 && m.fills["CA"] == 1 && m.fills["MX"] == 1)
        #expect(m.fills["DE"] == nil)
    }

    @Test func narrowerRowWinsWhereRowsOverlap() throws {
        let m = try model([row("アジア", 40, keys: ["R:ASIA"]), row("日本", 50, keys: ["JP"])])
        #expect(m.fills["JP"] == 1)
        #expect(m.fills["CN"] == 0)
    }

    @Test func othersWithoutParentIsTheWholeUnpaintedArea() throws {
        let m = try model([row("日本", 50, keys: ["JP"]), row("その他", 10, "OTHERS")])
        #expect(m.fills["JP"] == 0)
        #expect(m.fills["US"] == 1 && m.fills["DE"] == 1 && m.fills["BR"] == 1)
        #expect(m.fills["JP"] != 1)
    }

    @Test func othersWithParentIsTheUnpaintedPartOfTheParent() throws {
        let m = try model([
            row("日本", 50, keys: ["JP"]), row("中国", 20, keys: ["CN"]),
            row("その他アジア", 5, "OTHERS", parent: "R:ASIA"),
        ])
        #expect(m.fills["KR"] == 2)
        #expect(m.fills["US"] == nil)
    }

    @Test func differenceRemovesTheExcludedCountries() throws {
        let m = try model([row("アジア(中国除く)", 30, "DIFFERENCE", base: ["R:ASIA"], except: ["CN"])])
        #expect(m.fills["JP"] == 0 && m.fills["KR"] == 0)
        #expect(m.fills["CN"] == nil)
    }

    @Test func unpaintableRowsMakeTheMapUnavailable() {
        for kind in ["RELATIVE", "NON_GEO", "UNRESOLVED"] {
            let result = GeoMapModel.build(
                rows: [row("日本", 50, keys: ["JP"]), row("海外", 50, kind)], expansion: expansion)
            #expect(result == .failure(.unpaintableRows))
        }
    }

    @Test func unknownKeysMakeTheMapUnavailable() {
        let result = GeoMapModel.build(rows: [row("X", 10, keys: ["R:NOPE"])], expansion: expansion)
        #expect(result == .failure(.unpaintableRows))
    }

    @Test func zeroValueRowsAreIgnoredAndEmptyInputHasNothingToPaint() throws {
        let m = try model([row("日本", 50, keys: ["JP"]), row("海外", 0, "RELATIVE")])
        #expect(m.fills == ["JP": 0])
        #expect(GeoMapModel.build(rows: [], expansion: expansion) == .failure(.nothingToPaint))
    }

    @Test func differenceBaseDecodesFromStringOrArray() throws {
        for base in [#""R:ASIA""#, #"["R:ASIA"]"#] {
            let json = """
                {"doc_id":"X","breakdown":{"rows":[
                  {"label":"アジア(日本除く)","row_kind":"segment","amount":10,"geo":{"kind":"DIFFERENCE","base":\(base),"except":["JP"]}}
                ]}}
                """
            let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
            #expect(GeoRowInput.rows(from: response).first?.base == ["R:ASIA"])
        }
    }

    @Test func rowsFromGeographyResponseUseGeoTagsAndIgnoreOtherRows() throws {
        let json = """
            {"doc_id":"X","breakdown":{"rows":[
              {"label":"日本","row_kind":"segment","amount":50,"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"北米","row_kind":"segment","amount":30,"geo":{"kind":"KEYS","keys":["R:NORTH_AMERICA"]}},
              {"label":"アジア（中国除く）","row_kind":"segment","amount":10,"geo":{"kind":"DIFFERENCE","base":"R:ASIA","except":["CN"]}},
              {"label":"その他","row_kind":"segment","amount":5,"geo":{"kind":"OTHERS"}},
              {"label":"タグなし","row_kind":"segment","amount":4},
              {"label":"合計","row_kind":"total","amount":99},
              {"label":"ゼロ","row_kind":"segment","amount":0}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let rows = GeoRowInput.rows(from: response)
        #expect(rows.map(\.label) == ["日本", "北米", "アジア（中国除く）", "その他", "タグなし"])
        #expect(rows[0].kind == "KEYS" && rows[0].keys == ["JP"])
        #expect(rows[2].base == ["R:ASIA"] && rows[2].except == ["CN"])
        #expect(rows[4].kind == "UNRESOLVED")
        // タグなしの行があると地図は出さない。
        #expect(GeoMapModel.build(rows: rows, expansion: expansion) == .failure(.unpaintableRows))
    }

    @Test func geoRegionsResponseDecodes() throws {
        let json = #"{"version":"2b9a1aa8","countries":["JP","US"],"regions":{"R:ASIA":["JP"]}}"#
        let response = try JSONDecoder().decode(GeoRegionsResponse.self, from: Data(json.utf8))
        let expansion = GeoExpansion(response)
        #expect(expansion.expand("R:ASIA") == ["JP"] && expansion.expand("US") == ["US"])
    }

    @Test func regionMapModelRanksRowsBySalesAndKeepsColorsInStep() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"北米","row_kind":"segment","amount":30,"geo":{"kind":"KEYS","keys":["R:NORTH_AMERICA"]}},
              {"label":"日本","row_kind":"segment","amount":50,"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"その他","row_kind":"segment","amount":20,"geo":{"kind":"OTHERS"}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        #expect(map.items.map(\.label) == ["日本", "北米", "その他"])
        #expect(map.items.map(\.share) == [0.5, 0.3, 0.2])
        #expect(map.fills["JP"] == 0 && map.fills["US"] == 1)
        // 「その他」は塗らない。一覧には出し、行に印を付ける。
        #expect(map.fills["DE"] == nil && map.fills["BR"] == nil)
        #expect(map.items.map(\.isOthers) == [false, false, true])
    }

    @Test func othersWithAParentRegionArePaintedInsideThatRegion() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"日本","row_kind":"segment","amount":50,"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"その他（アジア）","row_kind":"segment","amount":20,"geo":{"kind":"OTHERS","parent":"R:ASIA"}},
              {"label":"その他","row_kind":"segment","amount":5,"geo":{"kind":"OTHERS"}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        #expect(map.items.map(\.label) == ["日本", "その他（アジア）", "その他"])
        // アジアの中の塗られていない国（中国・韓国）だけを塗る。範囲の無い「その他」は塗らない。
        #expect(map.fills["JP"] == 0 && map.fills["CN"] == 1 && map.fills["KR"] == 1)
        #expect(map.fills["US"] == nil && map.fills["DE"] == nil)
        #expect(map.items.map(\.isOthers) == [false, false, true])
    }

    @Test func reportingSegmentsThatAreRegionsPaintFromExternalSales() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"日本","row_kind":"segment","segment_basis":"geographic","external_sales":{"value":60},"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"北米","row_kind":"segment","segment_basis":"geographic","external_sales":{"value":40},"geo":{"kind":"KEYS","keys":["R:NORTH_AMERICA"]}},
              {"label":"調整額","row_kind":"reconciling","external_sales":{"value":-5}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        #expect(map.items.map(\.label) == ["日本", "北米"])
        #expect(map.fills["JP"] == 0 && map.fills["US"] == 1)
    }

    @Test func othersWhoseParentIsTheWholeWorldStayUnpainted() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"日本","row_kind":"segment","amount":80,"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"その他","row_kind":"segment","amount":20,"geo":{"kind":"OTHERS","parent":"R:WORLD"}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        #expect(map.fills["JP"] == 0 && map.fills["US"] == nil && map.fills["DE"] == nil)
        #expect(map.items.map(\.isOthers) == [false, true])
    }

    @Test func domesticAndOverseasOnlyPaintsJapanAndFitsToIt() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"日本","row_kind":"segment","amount":75,"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"海外","row_kind":"segment","amount":25,"geo":{"kind":"RELATIVE","keys":["OVERSEAS"]}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        #expect(map.fit == "JP" && map.fills == ["JP": 0])
        #expect(map.items.map(\.label) == ["日本", "海外"] && map.items.map(\.isOthers) == [false, true])
    }

    @Test func japanAndOthersOnlyAlsoFitsToJapan() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"日本","row_kind":"segment","amount":87,"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"その他","row_kind":"segment","amount":13,"geo":{"kind":"OTHERS","parent":"R:WORLD"}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        #expect(map.fit == "JP" && map.fills == ["JP": 0])
    }

    @Test func domesticOnlyIsNilWhenOtherRowsExist() {
        let rows = [
            row("日本", 50, keys: ["JP"]), row("海外", 30, "RELATIVE", keys: ["OVERSEAS"]),
            row("不明", 20, "UNRESOLVED"),
        ]
        #expect(RegionMapModel.domesticOnly(rows: rows) == nil)
    }

    @Test func japanIsPaintedWhenOtherRowsCannotBe() throws {
        let rows = [
            row("日本", 50, keys: ["JP"]), row("米国", 30, keys: ["US"]), row("不明", 20, "UNRESOLVED"),
        ]
        let map = try #require(RegionMapModel.japanKnown(rows: rows))
        #expect(map.fit == "JP" && map.fills == ["JP": 0])
        #expect(map.items.map(\.isOthers) == [false, true, true])
        #expect(RegionMapModel.japanKnown(rows: [row("不明", 20, "UNRESOLVED")]) == nil)
    }

    @Test func domesticRelativeIsPaintedAsJapanAmongRegions() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"国内","row_kind":"segment","amount":39,"geo":{"kind":"RELATIVE","keys":["DOMESTIC"]}},
              {"label":"米国","row_kind":"segment","amount":23,"geo":{"kind":"KEYS","keys":["US"]}},
              {"label":"海外その他","row_kind":"segment","amount":38,"geo":{"kind":"OTHERS","parent":"OVERSEAS"}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        // 大きい順: 国内, 海外その他, 米国
        #expect(map.fills["JP"] == 0 && map.fills["US"] == 2)
        #expect(map.items.map(\.isOthers) == [false, true, false])
    }

    @Test func rowsThatRoundToZeroPercentAreNotShown() throws {
        let json = """
            {"breakdown":{"rows":[
              {"label":"日本","row_kind":"segment","amount":28013,"geo":{"kind":"KEYS","keys":["JP"]}},
              {"label":"米国","row_kind":"segment","amount":12,"geo":{"kind":"KEYS","keys":["US"]}},
              {"label":"その他","row_kind":"segment","amount":79,"geo":{"kind":"OTHERS","parent":"R:WORLD"}}
            ]}}
            """
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(
            version: "v", countries: expansion.countries, regions: expansion.regions)
        let map = try #require(RegionMapModel.make(response: response, regions: regions))
        // 米国は 0.04% なので消え、日本とその他だけの表示（日本に固定）になる。
        #expect(map.items.map(\.label) == ["日本", "その他"])
        #expect(map.fit == "JP" && map.fills == ["JP": 0])
    }

    @Test func domesticDominantShowsFixedShareTexts() {
        let over = RegionMapModel.domesticDominant(over90: true)
        #expect(over.items.map(\.shareText) == ["90%+", "<10%"] && over.fit == "JP" && over.fills == ["JP": 0])
        let all = RegionMapModel.domesticDominant(over90: false)
        #expect(all.items.map(\.shareText) == ["100%"])
        let immaterial = RegionMapModel.domesticDominant(share: .upTo100)
        #expect(immaterial.items.map(\.shareText) == ["≤100%"] && immaterial.fills == ["JP": 0])
    }

    @Test func regionMapModelIsNilWhenARowCannotBePainted() throws {
        let json = #"{"breakdown":{"rows":[{"label":"海外","row_kind":"segment","amount":5,"geo":{"kind":"RELATIVE"}}]}}"#
        let response = try JSONDecoder().decode(BreakdownResponse.self, from: Data(json.utf8))
        let regions = GeoRegionsResponse(version: "v", countries: ["JP"], regions: [:])
        #expect(RegionMapModel.make(response: response, regions: regions) == nil)
    }
}
