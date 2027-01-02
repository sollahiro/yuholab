import Foundation
import Testing

@testable import BltCore

/// Statement 公開契約（Statement 取り込み 骨組み）のバージョニング・Codable 往復の仕様を検証する。
@Suite struct StatementContractTests {
    @Test func cacheVersionNumberParsesStatementVN() {
        #expect(statementCacheVersionNumber("statement-v1") == 1)
        #expect(statementCacheVersionNumber("statement-v2") == 2)
        #expect(statementCacheVersionNumber("statement-v10") == 10)
        #expect(statementCacheVersionNumber("statement-v") == nil)
        #expect(statementCacheVersionNumber("0.0.0") == nil)
        #expect(statementCacheVersionNumber("statement-v2b") == nil)
    }

    @Test func isServableUsesNumericFloorNotLexicographicOrder() throws {
        #expect(statementMinServableVersion == 1)
        #expect(isServableStatementCacheVersion("statement-v1") == true)
        #expect(isServableStatementCacheVersion("statement-v10") == true)
        #expect(isServableStatementCacheVersion("0.0.0") == false)
        // 数値比較であることの直接確認（文字列辞書順だと "v9" > "v10" になってしまう）。
        let v9 = try #require(statementCacheVersionNumber("statement-v9"))
        let v10 = try #require(statementCacheVersionNumber("statement-v10"))
        #expect(v10 > v9)
        // 現行版番号は床以上（不変条件）。
        let current = try #require(statementCacheVersionNumber(statementCacheVersion))
        #expect(current >= statementMinServableVersion)
    }

    @Test func responseRoundTripsThroughSnakeCaseJson() throws {
        let response = StatementResponse(
            schemaVersion: 1, code: "7203", name: "トヨタ自動車", sector: "輸送用機器",
            market: "プライム",
            years: [
                StatementYear(
                    fyEnd: "2024-03", financialPeriod: "FY", docId: "S100XXXX",
                    balanceSheet: [
                        StatementLineItem(
                            tag: "CashAndDeposits", label: "現金及び預金", value: 1_000_000,
                            unit: "JPY", order: nil)
                    ],
                    incomeStatement: [
                        StatementLineItem(
                            tag: "NetSales", label: "売上高", value: 5_000_000, unit: "JPY",
                            order: nil)
                    ],
                    cashFlow: [])
            ])

        let json = try JSONEncoder().encode(response)
        let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(object["schema_version"] as? Int == 1)
        let years = try #require(object["years"] as? [[String: Any]])
        #expect(years.first?["fy_end"] as? String == "2024-03")
        #expect(years.first?["doc_id"] as? String == "S100XXXX")
        let balanceSheet = try #require(years.first?["balance_sheet"] as? [[String: Any]])
        #expect(balanceSheet.first?["tag"] as? String == "CashAndDeposits")
        let changesInEquity = try #require(years.first?["changes_in_equity"] as? [[String: Any]])
        #expect(changesInEquity.isEmpty)

        let decoded = try JSONDecoder().decode(StatementResponse.self, from: json)
        #expect(decoded.code == "7203")
        #expect(decoded.years.first?.balanceSheet.first?.value == 1_000_000)
        #expect(decoded.years.first?.changesInEquity.isEmpty == true)
    }

    @Test func groupSectionRoundTripsAsJsonString() throws {
        let item = StatementLineItem(
            tag: "jpcrp_cor:ConsolidatedStatementOfEquityUSGAAPTextBlock",
            label: "期末残高", value: 594_493, unit: "JPY", order: 0,
            section: .group("資本金"), isTotal: false)
        let json = try JSONEncoder().encode(item)
        let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(object["section"] as? String == "資本金")
        #expect(object["label"] as? String == "期末残高")
        let decoded = try JSONDecoder().decode(StatementLineItem.self, from: json)
        #expect(decoded.section == .group("資本金"))
        #expect(decoded.label == "期末残高")

        let assets = StatementLineItem(
            tag: "Assets", label: "資産合計", value: 1, unit: "JPY", order: 0,
            section: .assets, isTotal: true)
        let assetsJSON = try JSONEncoder().encode(assets)
        let assetsObject = try #require(try JSONSerialization.jsonObject(with: assetsJSON) as? [String: Any])
        #expect(assetsObject["section"] as? String == "assets")
        let decodedAssets = try JSONDecoder().decode(StatementLineItem.self, from: assetsJSON)
        #expect(decodedAssets.section == .assets)
    }

    @Test func decodesStatementYearJsonMissingChangesInEquityKeyAsEmpty() throws {
        // 回帰: SS 追加前の格納行は `changes_in_equity` キーを持たない。
        let json = Data(
            """
            {"fy_end": "2024-03", "financial_period": "FY", "doc_id": "S100XXXX",
             "balance_sheet": [], "income_statement": [], "cash_flow": []}
            """.utf8)
        let year = try JSONDecoder().decode(StatementYear.self, from: json)
        #expect(year.changesInEquity.isEmpty)
        #expect(year.docId == "S100XXXX")
    }

    @Test func notApplicablePlaceholderHasEmptyYears() {
        let placeholder = StatementResponse.notApplicablePlaceholder(code: "9999")
        #expect(placeholder.code == "9999")
        #expect(placeholder.years.isEmpty)
    }

    @Test func decodesLineItemJsonMissingIsTotalKeyAsFalse() throws {
        // 回帰テスト（Opus 監査で発見・修正、2026-07-31）: `is_total`/`components` 追加前に
        // 格納された行（company_statements.payload は JSON カラム）は `is_total` キーを
        // 持たない。合成 `Decodable` のままだと `keyNotFound` で読み取り自体が失敗するため、
        // `isTotal` は非 Optional のまま `decodeIfPresent(default: false)` で読む。
        let json = Data(
            """
            {"tag": "CashAndDeposits", "label": "現金及び預金", "value": 100, "unit": "JPY",
             "order": null, "section": null}
            """.utf8)
        let item = try JSONDecoder().decode(StatementLineItem.self, from: json)
        #expect(item.tag == "CashAndDeposits")
        #expect(item.isTotal == false)
        #expect(item.components == nil)
    }

    @Test func roundTripsIsTotalAndComponentsThroughJson() throws {
        let item = StatementLineItem(
            tag: "AssetsIFRS", label: "資産合計", value: 93_601_350_000_000, unit: "JPY", order: 33,
            section: .assets, isTotal: true,
            components: [
                StatementLineComponent(tag: "CurrentAssetsIFRS", weight: 1),
                StatementLineComponent(tag: "NonCurrentAssetsIFRS", weight: 1),
            ])
        let json = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(StatementLineItem.self, from: json)
        #expect(decoded.isTotal == true)
        #expect(decoded.components?.map(\.tag) == ["CurrentAssetsIFRS", "NonCurrentAssetsIFRS"])
        #expect(decoded.components?.map(\.weight) == [1, 1])
    }

    @Test func capitalExpendituresOverviewIsNotAStatementNoteType() {
        #expect(isKnownStatementNoteType("capital_expenditures_overview") == false)
        #expect(statementNoteCacheVersion(forType: "capital_expenditures_overview").isEmpty)
    }

    @Test func droppedDividendsAndPolicyHoldingNoteTypesAreUnknown() {
        for type in ["dividends", "policy_holding_securities"] {
            #expect(isKnownStatementNoteType(type) == false)
            #expect(!allStatementNoteTypes.contains(type))
            #expect(statementNoteCacheVersion(forType: type).isEmpty)
        }
    }

    @Test func retiredBorrowingsAndLeaseNoteTypesAreUnknownOnPublishedList() {
        for type in retiredStatementNoteTypes {
            #expect(isKnownStatementNoteType(type) == false)
            #expect(!allStatementNoteTypes.contains(type))
            #expect(!statementNoteCacheVersion(forType: type).isEmpty)
        }
        #expect(retiredStatementNoteTypes.contains(statementNoteTypeBorrowingsSchedule))
        #expect(retiredStatementNoteTypes.contains(statementNoteTypeLeaseLiabilities))
        #expect(retiredStatementNoteTypes.contains(statementNoteTypePropertyPlantEquipmentSchedule))
        #expect(retiredStatementNoteTypes.contains(statementNoteTypeGoodwillAndIntangibles))
        #expect(allStatementNoteTypes == [
            statementNoteTypePerShareInformation, statementNoteTypeIssuedSharesAndCapital,
        ])
    }

    @Test func notePayloadKeepsRetiredKeysAsNull() {
        let json = StatementNotePayload(value: 1, unit: "JPY").jsonObject()
        #expect(json["securities"] is NSNull)
        #expect(json["policy_holding_summary"] is NSNull)
        #expect(json["dividend_events"] is NSNull)
    }

    @Test func sgaExpenseBreakdownIsImplementedButUnpublished() {
        // sga_expense_breakdown: resolver / cache_version / smoke·golden はあるが公開一覧・ingest・API 未配線。
        #expect(isKnownStatementNoteType(statementNoteTypeSgaExpenseBreakdown) == false)
        #expect(!allStatementNoteTypes.contains(statementNoteTypeSgaExpenseBreakdown))
        #expect(statementNoteCacheVersion(forType: statementNoteTypeSgaExpenseBreakdown)
            == sgaExpenseBreakdownNoteCacheVersion)
    }

    /// 応答の行 `unit` は単位コード、通貨は年度の `currency`（最初の金額行の unitRef）。
    @Test func statementJsonCarriesUnitCodesAndCurrency() {
        let year = StatementYear(
            fyEnd: "2025-12-31", financialPeriod: "FY", docId: "S100XU6C",
            balanceSheet: [StatementLineItem(tag: "Assets", label: nil, value: 1, unit: "USD", order: nil)],
            incomeStatement: [
                StatementLineItem(tag: "BasicEPS", label: nil, value: 5.28, unit: "USDPerShares", order: nil),
                StatementLineItem(tag: "Ratio", label: nil, value: 0.1, unit: "pure", order: nil),
            ],
            cashFlow: [])
        let json = year.jsonObject()
        #expect(json["currency"] as? String == "USD")
        #expect((json["balance_sheet"] as? [[String: Any]])?.first?["unit"] as? String == "currency_amount")
        let income = json["income_statement"] as? [[String: Any]]
        #expect(income?[0]["unit"] as? String == "currency_per_share")
        #expect(income?[1]["unit"] is NSNull)
        #expect(StatementResponse(
            schemaVersion: 1, code: "6269", name: nil, sector: nil, market: nil, years: []
        ).jsonObject()["schema_version"] as? Int == statementSchemaVersion)
    }
}
