import Foundation
import Testing

@testable import BltCore

/// 地理タグ（docs/decisions/geo-tags.md）の解釈規則。受け入れ基準に対応する。
@Suite struct GeoTagTests {
    private func resolve(_ label: String) -> GeoResolution { GeoTags.resolve(label) }

    @Test func seedLoads() {
        // 生成物が壊れていると全ラベルが解けない。
        #expect(resolve("日本") == .keys(["JP"]))
        #expect(GeoTags.entityType(of: "R:ASIA") == "REGION")
    }

    @Test func embeddedSeedMatchesAssets() throws {
        // assets/geo が正本。変えたら python3 -I scripts/geo/generate_swift_seed.py で再生成する。
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let master = try String(contentsOf: root.appendingPathComponent("assets/geo/master.json"), encoding: .utf8)
        let aliases = try String(contentsOf: root.appendingPathComponent("assets/geo/aliases.json"), encoding: .utf8)
        #expect(GeoTagSeed.masterJSON == master.trimmingCharacters(in: .newlines))
        #expect(GeoTagSeed.aliasesJSON == aliases.trimmingCharacters(in: .newlines))
    }

    @Test func spellingVariantsShareOneKey() {
        for label in ["米国", "アメリカ", "アメリカ合衆国"] { #expect(resolve(label) == .keys(["US"])) }
        for label in ["欧州", "ヨーロッパ", "ヨーロッバ"] { #expect(resolve(label) == .keys(["R:EUROPE"])) }
        for label in ["中国", "中華人民共和国", "中国大陸"] { #expect(resolve(label) == .keys(["CN"])) }
        for label in ["台湾", "中華民国(台湾)", "中華民國"] { #expect(resolve(label) == .keys(["TW"])) }
        #expect(resolve("日,本") == .keys(["JP"]))
        #expect(resolve("ＥＭＥＡ") == .keys(["G:EMEA"]))
    }

    @Test func parentChildKeepsChildAsKey() {
        // 「子(親)」は子がキー、親は文脈。補足の括弧を和集合にしない。
        #expect(resolve("中国(アジア)") == .keys(["CN"], parent: "R:ASIA"))
        #expect(resolve("中国（アジア）") == .keys(["CN"], parent: "R:ASIA"))
        #expect(resolve("タイ(アジア)") == .keys(["TH"], parent: "R:ASIA"))
        #expect(resolve("東アジア/中国") == .keys(["CN"], parent: "R:EAST_ASIA"))
        #expect(resolve("米国(米州)") == .keys(["US"], parent: "R:AMERICAS"))
        // 親と子が同じキーなら親は付けない。
        #expect(resolve("Americas(米州)") == .keys(["R:AMERICAS"]))
    }

    @Test func exclusionIsDifferenceNotArray() {
        let expected = GeoResolution(kind: .difference, base: ["R:ASIA"], except: ["CN"])
        for label in ["アジア(中国除く)", "アジア（中国を除く）", "アジア(除く中国)", "中国を除くアジア"] {
            #expect(resolve(label) == expected)
        }
        #expect(
            resolve("アジア(中国、タイ除く)")
                == GeoResolution(kind: .difference, base: ["R:ASIA"], except: ["CN", "TH"]))
        // 辞書にない言い回しも構造規則で解く。
        #expect(
            resolve("アジア(インドを除く)")
                == GeoResolution(kind: .difference, base: ["R:ASIA"], except: ["IN"]))
    }

    @Test func inclusionIsUnionOnlyWhenStated() {
        #expect(resolve("中国(香港含む)") == .keys(["CN", "HK"]))
        #expect(resolve("中国") == .keys(["CN"]))  // 明記がなければ中国のみ
        #expect(resolve("中国・台湾") == .keys(["CN", "TW"]))
    }

    @Test func residualIsOthersWithParent() {
        #expect(resolve("その他") == GeoResolution(kind: .others, parent: "R:WORLD"))
        #expect(resolve("その他(アジア)") == GeoResolution(kind: .others, parent: "R:ASIA"))
        #expect(resolve("その他アジア") == GeoResolution(kind: .others, parent: "R:ASIA"))
        #expect(resolve("米州その他") == GeoResolution(kind: .others, parent: "R:AMERICAS"))
        // 「X他」「X・その他」は成分 + その他（親の残りではない）。
        #expect(resolve("欧州他") == .keys(["R:EUROPE", "OTHERS"]))
        #expect(resolve("アジア・その他") == .keys(["R:ASIA", "OTHERS"]))
        #expect(resolve("その他海外") == GeoResolution(kind: .others, parent: "OVERSEAS"))
    }

    @Test func relativeAndNonGeo() {
        for label in ["国内", "国内(日本)", "本邦", "日本向け"] {
            #expect(resolve(label) == GeoResolution(kind: .relative, keys: ["DOMESTIC"]))
        }
        for label in ["海外", "海外事業", "日本以外", "日本以外向け"] {
            #expect(resolve(label) == GeoResolution(kind: .relative, keys: ["OVERSEAS"]))
        }
        for label in ["セグメント区分", "丸亀製麺", "直接輸出"] { #expect(resolve(label).kind == .nonGeo) }
    }

    @Test func unknownLabelsAreNotForced() {
        #expect(resolve("環インド洋").kind == .unresolved)
        #expect(resolve("まったく新しい表記").kind == .unresolved)
        #expect(resolve("").kind == .unresolved)
    }

    @Test func footnoteMarkersAreDropped() {
        #expect(resolve("北米（注）2") == .keys(["R:NORTH_AMERICA"]))
        #expect(resolve("米国※1") == .keys(["US"]))
    }

    @Test func compositeRegionsKeepDisclosedRange() {
        #expect(resolve("アジア・オセアニア") == .keys(["R:ASIA_OCEANIA"]))
        #expect(resolve("欧米") == .keys(["G:EURO_AMERICA"]))
        #expect(resolve("NWE(北欧・西欧)") == .keys(["R:NORTHERN_EUROPE", "R:WESTERN_EUROPE"]))
    }

    @Test func mapOnlyCountriesArePaintedButNotReadFromLabels() {
        let table = GeoTags.regionExpansion()
        // 下位の地域に足した国は上位にも入る。
        #expect(table["R:AFRICA"]?.contains("LY") == true && table["R:AFRICA"]?.contains("ML") == true)
        #expect(table["R:EUROPE"]?.contains("UA") == true && table["G:EMEA"]?.contains("UA") == true)
        #expect(table["R:ASIA"]?.contains("AF") == true)
        #expect(resolve("リビア").kind == .unresolved)
    }

    /// 国の一覧だけの変更では版が変わらない。ラベルの読み方を変えたら、この期待値を更新する（全行の付け直しが走る）。
    @Test func versionIsKeptForStoredTags() {
        #expect(GeoTags.seedFingerprint == "c7837859")
    }

    @Test func expansionToCountries() {
        #expect(GeoTags.countries(of: "JP") == ["JP"])
        #expect(GeoTags.countries(of: "R:EAST_ASIA").isSuperset(of: ["JP", "CN", "KR", "TW"]))
        // アジアはオセアニアも中東も含まない。
        let asia = GeoTags.countries(of: "R:ASIA")
        #expect(asia.contains("TH") && !asia.contains("AU") && !asia.contains("AE"))
        // 北米はメキシコを含み、中南米とメキシコで重なる。
        #expect(GeoTags.countries(of: "R:NORTH_AMERICA") == ["US", "CA", "MX", "BM"])
        #expect(GeoTags.countries(of: "R:LATIN_AMERICA").contains("MX"))
        // 欧州はロシアを含まずトルコを含む。EMEA はロシアを含む。
        #expect(!GeoTags.countries(of: "R:EUROPE").contains("RU") && GeoTags.countries(of: "R:EUROPE").contains("TR"))
        #expect(GeoTags.countries(of: "G:EMEA").contains("RU"))
        #expect(GeoTags.countries(of: "OTHERS").isEmpty)
    }
}

/// `GeographyRegion` は地理タグ経由に切り替えたが、既存の区分コードの出力は変えない。
@Suite struct GeographyRegionGeoTagTests {
    @Test func relativeLabelsNoLongerMatchBySubstring() {
        // 従来は「日本」を含むため japan になっていた。
        #expect(GeographyRegion.normalize(label: "日本以外").region == "overseas")
        #expect(GeographyRegion.normalize(label: "日本向け").region == "japan")
        #expect(GeographyRegion.normalize(label: "海外事業").region == "overseas")
    }

    @Test func compositeAndDifferenceKeepLegacyCodes() {
        #expect(GeographyRegion.normalize(label: "アジア(日本除く)").region == "asia")
        #expect(GeographyRegion.normalize(label: "中国(香港含む)").region == "china")
        #expect(GeographyRegion.normalize(label: "その他(米州)").region == "americas")
        #expect(GeographyRegion.normalize(label: "欧米").region == "north_america+europe")
        #expect(GeographyRegion.normalize(label: "EMEA").region == "europe+middle_east+africa")
        #expect(GeographyRegion.normalize(label: "南北アメリカ").region == "americas")
    }

    @Test func unresolvedFallsBackToLegacyDictionary() {
        // 地理タグでは解けない（または区分コードが無い）ものは従来の辞書。
        #expect(GeographyRegion.normalize(label: "アジアタイ").region == "asia")
        #expect(GeographyRegion.normalize(label: "インド").region == nil)
        #expect(GeographyRegion.normalize(label: "タイ（アジア）").region == nil)
    }
}
