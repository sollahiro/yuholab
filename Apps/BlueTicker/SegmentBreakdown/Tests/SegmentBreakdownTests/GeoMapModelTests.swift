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
        parent: String? = nil, base: String? = nil, except: [String] = []) -> GeoRowInput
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
        let m = try model([row("アジア(中国除く)", 30, "DIFFERENCE", base: "R:ASIA", except: ["CN"])])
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
}
