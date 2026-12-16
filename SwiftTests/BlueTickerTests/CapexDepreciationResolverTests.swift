// financials の capex（CF の固定資産の取得による支出）と depreciation（CF の減価償却費）の行の選び方。
// 行のラベル・タグは本番 company_statements の CF 本表で見た形（2026-12-13）。

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct CapexDepreciationResolverTests {
    private func line(
        _ tag: String, _ label: String, _ value: Double,
        _ section: StatementLineSection?, order: Int = 0, total: Bool = false
    ) -> StatementLineItem {
        StatementLineItem(
            tag: tag, label: label, value: value, unit: "currency_amount", order: order,
            section: section, isTotal: total)
    }

    @Test func capexSumsTangibleAndIntangibleAcquisitions() {
        let rows = [
            line("PurchaseOfPropertyPlantAndEquipmentInvCF", "有形固定資産の取得による支出", -100, .investing),
            line("PurchaseOfIntangibleAssetsInvCF", "無形固定資産の取得による支出", -20, .investing),
            line("ProceedsFromSalesOfPropertyPlantAndEquipmentInvCF", "有形固定資産の売却による収入", 5, .investing),
            line("PaymentsForRetirementOfPropertyPlantAndEquipmentInvCF", "有形固定資産の除却による支出", -3, .investing),
            line("PaymentsOfLongTermPrepaidExpensesInvCF", "長期前払費用の取得による支出", -4, .investing),
            line("NetCashProvidedByUsedInInvestmentActivities", "投資活動によるキャッシュ・フロー", -122, .investing, total: true),
        ]
        #expect(CapexDepreciationResolver.capex(cashFlow: rows) == 120)
    }

    @Test func capexMatchesCompanyLabelsAndOilAndGasAssets() {
        let rows = [
            line("jpcrp_cor:X", "有形固定資産及びその他の無形資産の購入", -50, .investing),
            line("E1", "探鉱・評価資産の取得による支出", -7, .investing),
            line("E2", "開発・生産資産の取得による支出", -30, .investing),
            line("E3", "投資有価証券の取得による支出", -9, .investing),
            line("E4", "子会社株式の取得による支出", -8, .investing),
            line("E5", "使用権資産の取得による支出", -2, .investing),
        ]
        #expect(CapexDepreciationResolver.capex(cashFlow: rows) == 87)
    }

    @Test func capexIncludesRentalAssetsInBothSections() {
        let rows = [
            line("E1", "レンタル資産の取得による支出", -40, .operating),
            line("E2", "賃貸資産の割賦による支出", -6, .operating),
            line("E3", "賃貸資産の購入", -70, .investing),
            line("E4", "有形固定資産の購入＜賃貸資産を除く＞", -10, .investing),
            line("E5", "リース車両の取得による支出", -20, .investing),
            line("E6", "賃貸用建設機械の取得による支出", -5, .investing),
            line("E7", "賃貸資産の売却による収入", 3, .investing),
        ]
        #expect(CapexDepreciationResolver.capex(cashFlow: rows) == 145)
    }

    @Test func capexExcludesFinanceLeaseReceivables() {
        let rows = [
            line("E1", "リース債権の取得による支出", -30, .investing),
            line("E2", "リース投資資産の取得による支出", -8, .investing),
            line("E3", "リース用資産の取得による支出", -4, .investing),
        ]
        #expect(CapexDepreciationResolver.capex(cashFlow: rows) == 4)
    }

    @Test func capexIgnoresParentheticalWordsInLabels() {
        let rows = [
            line("E1", "固定資産の取得による支出（賃貸用資産を含む）", -12, .investing),
        ]
        #expect(CapexDepreciationResolver.capex(cashFlow: rows) == 12)
    }

    @Test func capexIsNilWithoutAcquisitionLines() {
        let rows = [
            line("E1", "投資有価証券の取得による支出", -9, .investing),
        ]
        #expect(CapexDepreciationResolver.capex(cashFlow: rows) == nil)
    }

    @Test func depreciationTakesStandardLineAndSeparateAmortization() {
        let rows = [
            line("IncomeBeforeIncomeTaxes", "税金等調整前当期純利益", 500, .operating, order: 1),
            line("DepreciationAndAmortizationOpeCF", "減価償却費", 80, .operating, order: 2),
            line("E1", "ソフトウエア償却費", 15, .operating, order: 3),
            line("AmortizationOfGoodwillOpeCF", "のれん償却額", 9, .operating, order: 4),
            line("E2", "長期前払費用償却額", 4, .operating, order: 5),
            line("E3", "顧客関連資産償却費", 3, .operating, order: 6),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 95)
    }

    @Test func depreciationDropsExclusionNoteAndAddsLeaseVehicleLine() {
        let rows = [
            line("E1", "減価償却費（リース車両除く）", 300, .operating, order: 1),
            line("E2", "減価償却費（リース車両）", 200, .operating, order: 2),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 500)
    }

    @Test func depreciationSumsRentalAssetLines() {
        let rows = [
            line("E1", "賃貸資産減価償却費", 60, .operating, order: 1),
            line("E2", "その他の営業資産減価償却費", 5, .operating, order: 2),
            line("DepreciationAndAmortizationOpeCF", "減価償却費", 10, .operating, order: 3),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 75)
    }

    @Test func depreciationIsNilWithoutDepreciationLine() {
        let rows = [
            line("AmortizationOfGoodwillOpeCF", "のれん償却額", 9, .operating, order: 1),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == nil)
    }

    // NTT（9432 S100YCP3）: 表示リンクに営業活動の見出しが無く、営業CFの行に区分が付かない。
    @Test func depreciationReadsUnclassifiedOperatingLine() {
        let rows = [
            line("ProfitLossIFRS", "当期利益", 900, nil, order: 1),
            line("DepreciationExpenseOpeCFIFRS", "減価償却費", 1700, nil, order: 2),
            line("AmortizationOfGoodwillOpeCF", "のれん償却額", 9, nil, order: 3),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 1700)
    }

    // ソニー（6758 S100LM4N、米国基準）: 行の名前が資産名で始まる。
    @Test func depreciationReadsAssetPrefixedLine() {
        let rows = [
            line(
                "USGAAP_HTML_CF_1", "有形固定資産の減価償却費及び無形固定資産の 償却費（繰延保険契約費及び契約コストの償却を含む）",
                390, .operating, order: 1),
            line("USGAAP_HTML_CF_2", "繰延映画製作費の償却費", 273, .operating, order: 2),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 390)
    }

    @Test func depreciationAddsIntangibleLineToAssetPrefixedLine() {
        let rows = [
            line("DepreciationOfFixedAssetsOpeCF", "有形固定資産減価償却費", 96, .operating, order: 1),
            line("DepreciationOfIntangibleAssets", "無形固定資産減価償却費", 477, .operating, order: 2),
            line("AmortizationOfGoodwillOpeCF", "のれん償却額", 6, .operating, order: 3),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 573)
    }

    @Test func depreciationKeepsOperatingLinesWhenMainLineIsClassified() {
        let rows = [
            line("DepreciationAndAmortizationOpeCF", "減価償却費", 80, .operating, order: 1),
            line("AmortizationOfIntangibleAssetsOpeCF", "無形固定資産償却費", 15, nil, order: 2),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 80)
    }

    // ニデック（6594 S100Z5CA）: 有形固定資産以外の償却は「その他の償却費」の1行。
    @Test func depreciationAddsOtherAmortizationToTangibleOnlyLine() {
        let rows = [
            line("DepreciationExpenseOpeCFIFRS", "有形固定資産減価償却費", 806, .operating, order: 1),
            line("AmortizationOpeCFIFRS", "その他の償却費", 222, .operating, order: 2),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 1028)
    }

    // リース会社（8593 S100YF4V）: 本体が「賃貸資産…」。除却損の混ざる行は足さない。
    @Test func depreciationReadsLeaseCompanyLines() {
        let rows = [
            line("DepreciationOfLeasedAssetsOpeCFLEA", "賃貸資産減価償却費", 367, .operating, order: 1),
            line("DepreciationOfOtherOperatingAssetsOpeCF", "その他の営業資産減価償却費", 14, .operating, order: 2),
            line("DepreciationAndLossOnRetirementOfOwnUsedAssetsOpeCFLEA", "社用資産減価償却費及び除却損", 10, .operating, order: 3),
            line("OtherDepreciationOpeCFLEA", "その他減価償却費", 4, .operating, order: 4),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: rows) == 385)
    }

    @Test func depreciationReadsAmortizationOnlyAndNumberedLines() {
        let tangibleAndIntangible = [
            line("DepreciationOfTangibleAssetsNotCurrent", "有形固定資産償却費", 75, .operating, order: 1),
            line("DepreciationOfIntangibleAssetsOpeCF", "無形固定資産償却費", 6, .operating, order: 2),
        ]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: tangibleAndIntangible) == 81)
        let software = [line("DepreciationOfSoftwareOpeCF", "ソフトウエア償却費", 12, .operating, order: 1)]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: software) == 12)
        let numbered = [line("USGAAP_HTML_CF_1", "(1) 減価償却費", 123, .operating, order: 1)]
        #expect(CapexDepreciationResolver.depreciation(cashFlow: numbered) == 123)
    }

    @Test func stripBracketedRemovesOnlyMatchingParts() {
        #expect(CapexDepreciationResolver.stripBracketed("減価償却費（リース車両除く）", when: { $0.contains("除") }) == "減価償却費")
        #expect(CapexDepreciationResolver.stripBracketed("減価償却費（リース車両）", when: { $0.contains("除") }) == "減価償却費（リース車両）")
        #expect(CapexDepreciationResolver.stripBracketed("固定資産＜賃貸＞の取得", when: { _ in true }) == "固定資産の取得")
    }
}

// リース返済（財務CF）。取り方は標準タグ（standard_tag）か会社拡張のラベル（label）。
@Suite struct LeaseRepaymentResolverTests {
    private func line(
        _ tag: String, _ label: String, _ value: Double, _ section: StatementLineSection?, total: Bool = false
    ) -> StatementLineItem {
        StatementLineItem(
            tag: tag, label: label, value: value, unit: "currency_amount", order: 0,
            section: section, isTotal: total)
    }

    @Test func standardTagRowIsTakenAsPositiveOutflow() throws {
        let rows = [
            line("RepaymentsOfLeaseObligationsFinCF", "リース債務の返済による支出", -120, .financing),
            line("RepaymentsOfLongTermLoansPayableFinCF", "長期借入金の返済による支出", -900, .financing),
        ]
        let result = try #require(LeaseRepaymentResolver.resolve(cashFlow: rows))
        #expect(result.amount == 120)
        #expect(result.basis == .standardTag)
    }

    @Test func ifrsTagIsTaken() throws {
        let rows = [line("RepaymentsOfLeaseObligationsFinCFIFRS", "リース負債の返済による支出", -80, .financing)]
        let result = try #require(LeaseRepaymentResolver.resolve(cashFlow: rows))
        #expect(result.amount == 80)
        #expect(result.basis == .standardTag)
    }

    @Test func companyExtensionIsTakenByLabelAndSums() throws {
        let rows = [
            line("jpcrp_cor:A", "リース債務の返済による支出", -30, .financing),
            line("jpcrp_cor:B", "リース負債の返済による支出（子会社）", -5, .financing),
            line("jpcrp_cor:C", "リース負債に係る利息の支払額", -2, .financing),
            line("jpcrp_cor:D", "セール・アンド・リースバックによる収入", 40, .financing),
            line("jpcrp_cor:E", "長期借入金及びリース債務の返済による支出", -300, .financing),
        ]
        let result = try #require(LeaseRepaymentResolver.resolve(cashFlow: rows))
        #expect(result.amount == 35)
        #expect(result.basis == .label)
    }

    @Test func rowsOutsideFinancingOrTotalsAreIgnored() {
        let rows = [
            line("RepaymentsOfLeaseObligationsFinCF", "リース債務の返済による支出", -10, .operating),
            line("jpcrp_cor:A", "リース債務の返済による支出", -10, nil),
            line("NetCashProvidedByUsedInFinancingActivities", "財務活動によるキャッシュ・フロー", -10, .financing, total: true),
        ]
        #expect(LeaseRepaymentResolver.resolve(cashFlow: rows) == nil)
    }
}
