// ApiSkills カタログの契約: ID 一意・REST パラメータ投影。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct ApiSkillsTests {
    @Test func catalogIdsAreUniqueAndStable() {
        let ids = apiSkillsCatalog().map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.contains("search-companies"))
        #expect(ids.contains("get-overview"))
        #expect(ids.contains("get-breakdown"))
        #expect(ids.contains("get-segment-waterfall"))
        #expect(ids.contains("get-geography-waterfall"))
        #expect(!ids.contains("get-segment-transitions"))
        #expect(ids.contains("get-statement"))
        #expect(ids.contains("get-feed-updates"))
        // 検索トレンドは廃止した。
        #expect(!ids.contains("get-feed-trend"))
        let relations = apiSkillsCatalog().first { $0.id == "get-relations" }
        #expect(relations?.path == "/v1/companies/{code}/relations")
    }

    @Test func searchCompaniesQueryIsOptionalOnRest() throws {
        let skill = try #require(apiSkill(id: "search-companies"))
        let q = try #require(skill.parameters.first { $0.name == "q" })
        // Routes が q 省略を空文字で受ける事実に合わせる。
        #expect(q.required == false)
    }

    @Test func listAndDetailJSONIncludeSchemaVersion() throws {
        let list = apiSkillsListJSON()
        #expect(list["schema_version"] as? Int == apiSkillsSchemaVersion)
        let skill = try #require(apiSkill(id: "get-filings"))
        let detail = apiSkillDetailJSON(skill)
        #expect(detail["schema_version"] as? Int == apiSkillsSchemaVersion)
        #expect(detail["instructions"] is String)
        #expect(detail["parameters"] is [[String: Any]])
    }

    /// REST /v1/skills の description に、未取り込みと非開示の
    /// 区別（reason 有無とコード意味）が載っていること（チャットボットが読み方を知る契約）。
    @Test func sharesDescriptionDocumentsReasonSemantics() throws {
        let skill = try #require(apiSkill(id: "get-shares"))
        #expect(skill.description.contains("reason"))
        #expect(skill.description.contains("未取り込み"))
        #expect(skill.description.contains("404"))
        for reason in allSharesNotApplicableReasons {
            #expect(
                skill.description.contains(reason) || skill.instructions.contains(reason),
                "missing reason \(reason)")
        }
    }

    /// get-shares は株式の指標（history）だけ。旧 notes の note_type・資本金・推移の表をカタログに載せない。
    @Test func sharesCatalogListsKeysAndOmitsRetiredNotes() throws {
        let skill = try #require(apiSkill(id: "get-shares"))
        #expect(skill.path == "/v1/companies/{code}/shares")
        #expect(!skill.parameters.contains { $0.name == "note_type" })
        for key in ["eps", "diluted_eps", "bps", "issued_shares"] {
            #expect(skill.description.contains(key), "missing key \(key)")
        }
        let surfaces = [skill.description, skill.instructions]
        for text in surfaces {
            #expect(!text.contains("sga_expense_breakdown"))
            #expect(!text.contains("issued_shares_and_capital"))
            #expect(!text.contains("per_share_information"))
            #expect(!text.contains("資本準備金"))
            #expect(!text.contains("borrowings_schedule"))
        }
        #expect(apiSkill(id: "get-statement-notes") == nil)
    }

    @Test func breakdownCatalogListsCapexAndOmitsRetiredAxes() throws {
        let skill = try #require(apiSkill(id: "get-breakdown"))
        let axis = try #require(skill.parameters.first { $0.name == "axis" })
        #expect(axis.description.contains("segment"))
        #expect(!axis.description.contains("product_service"))
        #expect(!axis.description.contains("capex"))
        #expect(!axis.description.contains("business"))
        #expect(axis.description.contains("segment"))
        #expect(!axis.description.contains("capital_expenditures_overview"))
        #expect(skill.description.contains("external_sales"))
        #expect(skill.description.contains("rounding_gaps"))
        // 廃止した軸は「旧 axis=product_service は廃止（404）」の1か所だけで触れる。
        #expect(skill.description.contains("旧 axis=product_service は廃止"))
        #expect(!skill.description.contains("axis=business"))
        #expect(skill.description.contains("needs_review"))
        #expect(skill.description.contains("interest_bearing_debt_lease_denominator_from_notes"))
        #expect(apiSkillsSchemaVersion == 28)
        #expect(!skill.description.contains("capital_expenditures / noncurrent_asset_additions。"))
        let waterfall = try #require(apiSkill(id: "get-segment-waterfall"))
        #expect(waterfall.path == "/v1/companies/{code}/waterfall/segment")
        #expect(waterfall.parameters.contains { $0.name == "years" })
        #expect(waterfall.parameters.contains { $0.name == "fiscal_year" })
        #expect(waterfall.parameters.contains { $0.name == "key" })
        #expect(waterfall.description.contains("line_cut"))
        #expect(waterfall.description.contains("connect"))
        #expect(apiSkill(id: "get-segment-transitions") == nil)
        #expect(!axis.description.contains("goodwill_amortization"))
        #expect(!skill.description.contains("goodwill_amortization"))
        #expect(skill.description.contains("amortization"))
        #expect(retiredBreakdownAxes.contains(breakdownAxisGoodwillAmortization))
        #expect(skill.description.contains("segment_basis"))
        #expect(skill.description.contains("dominant_90pct"))
    }

    @Test func breakdownCatalogOmitsRetiredFixedAssetsAxis() throws {
        let skill = try #require(apiSkill(id: "get-breakdown"))
        let axis = try #require(skill.parameters.first { $0.name == "axis" })
        #expect(!axis.description.contains(breakdownAxisFixedAssets))
        #expect(retiredBreakdownAxes.contains(breakdownAxisFixedAssets))
        #expect(!isSupportedBreakdownAxis(breakdownAxisFixedAssets))
    }
}
