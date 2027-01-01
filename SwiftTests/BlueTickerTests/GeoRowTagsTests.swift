// 行ごとの地理タグ（GeoRowTagging）の仕様。docs/decisions/geo-tag-storage.md。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct GeoRowTagsTests {
    private func row(
        _ label: String, kind: String = "segment", basis: String? = nil,
        group: String? = nil, category: String? = nil
    ) -> BreakdownRowPayload {
        var r = BreakdownRowPayload(
            labelRaw: label, label: label, amount: 100, profit: nil, rowKind: kind,
            categoryGroup: group, category: category, segmentBasis: basis)
        r.segmentBasis = basis
        return r
    }

    private func payload(_ axis: String, _ rows: [BreakdownRowPayload]) -> BreakdownSnapshotPayload {
        BreakdownSnapshotPayload(
            axis: axis, denominator: 1000, denominatorTag: "Sales", rows: rows,
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
    }

    @Test func geographyRowsGetKeysAndOnlySegmentRowsAreTagged() throws {
        let rows = [
            row("日本"), row("米国"), row("アジア(中国除く)"), row("海外計", kind: "subtotal"),
            row("調整額", kind: "reconciling"),
        ]
        let tags = try #require(GeoRowTagging.tags(for: payload(breakdownAxisGeography, rows)))
        #expect(tags.map(\.rowIndex) == [0, 1, 2])
        #expect(tags[0].kind == "KEYS" && tags[0].keys == ["JP"])
        #expect(tags[1].keys == ["US"])
        #expect(tags[2].kind == "DIFFERENCE" && tags[2].except == ["CN"])
    }

    @Test func unresolvedAndNonGeoKeepTheirKindWithoutForcedKeys() throws {
        let rows = [row("丸亀製麺"), row("環インド洋")]
        let tags = try #require(GeoRowTagging.tags(for: payload(breakdownAxisGeography, rows)))
        #expect(tags[0].kind == "NON_GEO" && tags[0].keys.isEmpty)
        #expect(tags[1].kind == "UNRESOLVED" && tags[1].reason != nil)
    }

    @Test func segmentAxisIsTaggedOnlyForGeographicRows() throws {
        let rows = [row("日本", basis: "geographic"), row("自動車", basis: "business")]
        let tags = try #require(GeoRowTagging.tags(for: payload(breakdownAxisSegment, rows)))
        #expect(tags.map(\.rowIndex) == [0])
        // 事業の報告セグメントだけの書類は対象外（NULL のまま）。
        #expect(GeoRowTagging.tags(for: payload(breakdownAxisSegment, [row("自動車", basis: "business")])) == nil)
        // 他の軸は対象外。
        #expect(GeoRowTagging.tags(for: payload("employees", [row("日本")])) == nil)
    }

    /// 2813: `UsaReportableSegmentMember` は member 名のキーワードに無く `business` になる。
    @Test func regionSegmentationTagsRowsWhoseBasisIsBusiness() throws {
        let rows = [
            row("日本", basis: "geographic"), row("米国", basis: "business"), row("その他", basis: "business"),
        ]
        let tags = try #require(GeoRowTagging.tags(for: payload(breakdownAxisSegment, rows)))
        #expect(tags.map(\.kind) == ["KEYS", "KEYS", "OTHERS"])
        #expect(tags[1].keys == ["US"])
        // 事業名が 1 つでも混ざる書類は、地域の行だけ。
        let mixed = [row("日本", basis: "geographic"), row("米国", basis: "business"), row("自動車", basis: "business")]
        #expect(GeoRowTagging.tags(for: payload(breakdownAxisSegment, mixed))?.map(\.rowIndex) == [0])
    }

    @Test func xbrlMemberLabelFallsBackToDisplayLabel() throws {
        var r = row("日本", basis: "geographic")
        r.labelRaw = "JapanReportableSegmentsMember"
        let tags = try #require(GeoRowTagging.tags(for: payload(breakdownAxisSegment, [r])))
        #expect(tags[0].kind == "KEYS" && tags[0].keys == ["JP"])
    }

    @Test func nestedRowUsesTheChildAndTheGroupHeadingAsParent() throws {
        let rows = [row("タイ", group: "アジア", category: "タイ")]
        let tags = try #require(GeoRowTagging.tags(for: payload(breakdownAxisGeography, rows)))
        #expect(tags[0].keys == ["TH"])
        #expect(tags[0].parent == "R:ASIA")
    }

    @Test func geoObjectsAreAttachedOnlyWhenLabelRawStillMatches() {
        let rows = [row("日本"), row("米国")]
        let tags = [
            GeoRowTag(rowIndex: 0, labelRaw: "日本", kind: "KEYS", keys: ["JP"]),
            GeoRowTag(rowIndex: 1, labelRaw: "アメリカ", kind: "KEYS", keys: ["US"]),  // 行が変わった
            GeoRowTag(rowIndex: 5, labelRaw: "x", kind: "KEYS", keys: ["US"]),  // 範囲外
        ]
        let geo = GeoRowTagging.geoObjects(rowCount: rows.count, rows: rows, tags: tags)
        #expect(Set(geo.keys) == [0])
        #expect(geo[0]?["kind"] as? String == "KEYS")
        #expect(geo[0]?["keys"] as? [String] == ["JP"])
        #expect(geo[0]?["row_index"] == nil)
    }

    @Test func responseReturnsASingleBaseAsStringAndSeveralAsArray() {
        let one = GeoRowTag(rowIndex: 0, labelRaw: "x", kind: "DIFFERENCE", base: ["R:ASIA"], except: ["JP"])
        #expect(one.geoJSONObject()["base"] as? String == "R:ASIA")
        let two = GeoRowTag(
            rowIndex: 0, labelRaw: "x", kind: "DIFFERENCE",
            base: ["R:NORTH_AMERICA", "R:SOUTH_AMERICA"], except: ["BR"])
        #expect(two.geoJSONObject()["base"] as? [String] == ["R:NORTH_AMERICA", "R:SOUTH_AMERICA"])
    }

    @Test func codableRoundTripOmitsEmptyFieldsAndVersionTracksTheSeed() throws {
        let tag = GeoRowTag(rowIndex: 2, labelRaw: "米国", kind: "KEYS", keys: ["US"], parent: "R:NORTH_AMERICA")
        let data = try JSONEncoder().encode(tag)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("except") && !text.contains("base") && !text.contains("reason"))
        #expect(try JSONDecoder().decode(GeoRowTag.self, from: data) == tag)
        #expect(GeoRowTagging.version == GeoRowTagging.parserVersion + "." + GeoTags.seedFingerprint)
        #expect(GeoTags.seedFingerprint.count == 8)
    }

    // MARK: - 包含関係の並記・「他」・極東（2026-12 決定）

    @Test func containedItemsInAListAreDroppedAndOnlyTheParentRemains() throws {
        let tags = try #require(GeoRowTagging.tags(for: payload(breakdownAxisGeography, [
            row("中国・アジア"), row("中国・東アジア"), row("中国・アジア・大洋州"),
        ])))
        #expect(tags[0].kind == "KEYS" && tags[0].keys == ["R:ASIA"])
        #expect(tags[1].keys == ["R:EAST_ASIA"])
        // アジア・大洋州の並記は、アジアとオセアニアの 2 キーのまま（中国だけが落ちる）。
        #expect(Set(tags[2].keys) == ["R:ASIA", "R:OCEANIA"])
    }

    @Test func parentWithOthersDependsOnWhetherTheChildIsListedSeparately() throws {
        // 中国の行が別にある → アジアから中国を除く。
        let withChina = try #require(GeoRowTagging.tags(for: payload(breakdownAxisGeography, [
            row("日本"), row("中国"), row("アジア・中国他"),
        ])))
        #expect(withChina[2].kind == "DIFFERENCE")
        #expect(withChina[2].base == ["R:ASIA"] && withChina[2].except == ["CN"])
        // 中国の行が無い → アジア（中国を含む）。
        let without = try #require(GeoRowTagging.tags(for: payload(breakdownAxisGeography, [
            row("日本"), row("アジア・中国他"),
        ])))
        #expect(without[1].kind == "KEYS" && without[1].keys == ["R:ASIA"])
        // 同じ並記は「中国・アジア」でも同じ（中国が別にあれば除く）。
        let plain = try #require(GeoRowTagging.tags(for: payload(breakdownAxisGeography, [
            row("中国"), row("中国・アジア"),
        ])))
        #expect(plain[1].kind == "DIFFERENCE" && plain[1].except == ["CN"])
    }

    @Test func farEastIsEastAsiaAndStillResolvesInsideAList() throws {
        #expect(GeoTags.resolve("極東").keys == ["R:EAST_ASIA"])
        let r = GeoTags.resolve("東南アジア・極東")
        #expect(r.kind == .keys && Set(r.keys) == ["R:SOUTHEAST_ASIA", "R:EAST_ASIA"])
    }

    @Test func listWithoutContainmentKeepsAllItemsAndOthersIsAdded() {
        #expect(Set(GeoTags.resolve("中国・韓国").keys) == ["CN", "KR"])
        let r = GeoTags.resolve("中国・韓国他")
        #expect(r.kind == .keys && Set(r.keys) == ["CN", "KR", "OTHERS"])
    }
}

@Suite struct GeoBusinessLabelTests {
    /// 「事業」付き・複合の地域表記も地図の範囲に解ける。
    @Test func businessSuffixedAndCompoundRegionLabelsResolve() {
        #expect(GeoTags.resolve("国内事業", siblings: []).keys == [GeoTags.domestic])
        #expect(GeoTags.resolve("国際事業", siblings: []).keys == [GeoTags.overseas])
        #expect(GeoTags.resolve("中国地域", siblings: []).keys == ["CN"])
        #expect(GeoTags.resolve("北・中南米", siblings: []).keys == ["R:NORTH_AMERICA", "R:LATIN_AMERICA"])
        #expect(GeoTags.resolve("南・西アジア", siblings: []).keys == ["R:SOUTH_ASIA", "R:MIDDLE_EAST"])
        #expect(GeoTags.resolve("東南／南アジア", siblings: []).keys == ["R:SOUTHEAST_ASIA", "R:SOUTH_ASIA"])
    }

    /// 「国内〜」の事業と国内のその他は国内とする。「国内外」は国内にしない。
    @Test func domesticPrefixedRowsAreDomestic() {
        func row(_ raw: String, _ label: String) -> BreakdownRowPayload {
            BreakdownRowPayload(labelRaw: raw, label: label, amount: 100, profit: nil, rowKind: "segment")
        }
        let payload = BreakdownSnapshotPayload(
            axis: breakdownAxisGeography, denominator: 300, denominatorTag: "Sales",
            rows: [row("国内食品事業", "国内食品事業"), row("OtherDomesticMember", "その他"), row("国内外事業", "国内外事業")],
            sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
        let tags = GeoRowTagging.tags(for: payload) ?? []
        #expect(tags.map(\.kind) == ["RELATIVE", "OTHERS", "UNRESOLVED"])
        #expect(tags.map(\.parent) == [nil, GeoTags.domestic, nil])
    }
}
