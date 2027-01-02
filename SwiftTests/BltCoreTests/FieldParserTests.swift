// resolveItem / resolveItemPreferCurrent / resolveAggregate / deriveSubtraction /
// fieldSetFromDuration / fieldSetFromInstant を検証する。

import Testing
import Foundation
@testable import BltCore

@Suite struct FieldParserTests {

    // MARK: - resolveItem

    @Test func testResolveItemReturnsFirstMatchingTag() {
        let fs = makeFieldSet(("TagA", 100.0, 90.0), ("TagB", 200.0, 180.0))
        let result = resolveItem(fs, tags: ["TagA", "TagB"])
        #expect(result.tag == "TagA")
        #expect(result.current == 100.0)
        #expect(result.prior == 90.0)
    }

    @Test func testResolveItemSkipsTagWithBothNil() {
        let fs = makeFieldSet(("TagA", nil, nil), ("TagB", 200.0, nil))
        let result = resolveItem(fs, tags: ["TagA", "TagB"])
        #expect(result.tag == "TagB")
        #expect(result.current == 200.0)
    }

    @Test func testResolveItemReturnsTagWithOnlyPrior() {
        let fs = makeFieldSet(("TagA", nil, 90.0))
        let result = resolveItem(fs, tags: ["TagA"])
        #expect(result.tag == "TagA")
        #expect(result.current == nil)
        #expect(result.prior == 90.0)
    }

    @Test func testResolveItemNotFoundReturnsNilTag() {
        let fs = makeFieldSet(("TagX", nil, nil))
        let result = resolveItem(fs, tags: ["TagA", "TagB"])
        #expect(result.tag == nil)
        #expect(result.current == nil)
        #expect(result.prior == nil)
    }

    @Test func testResolveItemEmptyCandidates() {
        let fs = makeFieldSet(("TagA", 100.0, nil))
        let result = resolveItem(fs, tags: [])
        #expect(result.tag == nil)
    }

    // MARK: - resolveItemPreferCurrent

    @Test func testPreferCurrentPrefersTagWithCurrentValue() {
        let fs = makeFieldSet(("TagA", nil, 90.0), ("TagB", 200.0, nil))
        let result = resolveItemPreferCurrent(fs, tags: ["TagA", "TagB"])
        #expect(result.tag == "TagB")
        #expect(result.current == 200.0)
    }

    @Test func testPreferCurrentFallsBackToPriorOnly() {
        let fs = makeFieldSet(("TagA", nil, 90.0))
        let result = resolveItemPreferCurrent(fs, tags: ["TagA"])
        #expect(result.tag == "TagA")
        #expect(result.current == nil)
        #expect(result.prior == 90.0)
    }

    @Test func testPreferCurrentReturnsFirstCurrentAmongCandidates() {
        let fs = makeFieldSet(("TagA", 100.0, nil), ("TagB", 200.0, nil))
        let result = resolveItemPreferCurrent(fs, tags: ["TagA", "TagB"])
        #expect(result.tag == "TagA")
    }

    @Test func testPreferCurrentNotFoundReturnsNilTag() {
        let result = resolveItemPreferCurrent([:], tags: ["TagA"])
        #expect(result.tag == nil)
    }

    // MARK: - resolveNetSales

    @Test func testResolveNetSalesPrefersTotalOverComponents() {
        let fs = makeFieldSet(
            ("OperatingRevenue1SummaryOfBusinessResults", 86_348.0, nil),
            ("OperatingRevenueOILTelecommunications", 52_291.0, nil),
            ("OperatingRevenueIncidentalELC", 34_057.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "OperatingRevenue1SummaryOfBusinessResults")
        #expect(result.current == 86_348.0)
    }

    @Test func testResolveNetSalesSumsComponentsWhenNoTotal() {
        let fs = makeFieldSet(
            ("OperatingRevenueOILTelecommunications", 52_291.0, 50_695.0),
            ("OperatingRevenueIncidentalELC", 34_057.0, 33_619.0)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "OperatingRevenueOILTelecommunications+OperatingRevenueIncidentalELC")
        #expect(result.current == 86_348.0)
        #expect(result.prior == 84_314.0)
    }

    @Test func testResolveNetSalesSumsShippingAndOtherBusinessWhenNoTotal() {
        let fs = makeFieldSet(
            ("ShippingBusinessRevenueWAT", 4_997_823_000.0, 5_273_015_000.0),
            ("OtherBusinessRevenueWAT", 124_204_000.0, 116_037_000.0)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "ShippingBusinessRevenueWAT+OtherBusinessRevenueWAT")
        #expect(result.current == 5_122_027_000.0)
        #expect(result.prior == 5_389_052_000.0)
    }

    @Test func testResolveNetSalesDoesNotSumSingleShippingComponent() {
        let fs = makeFieldSet(("ShippingBusinessRevenueWAT", 15_509_566_000.0, nil))
        let result = resolveNetSales(fs)
        #expect(result.tag == "ShippingBusinessRevenueWAT")
        #expect(result.current == 15_509_566_000.0)
    }

    @Test func testResolveNetSalesPrefersWatCombinedTotalOverComponents() {
        let fs = makeFieldSet(
            ("ShippingBusinessRevenueAndOtherOperatingRevenueWAT", 1_018_364_000_000.0, nil),
            ("ShippingBusinessRevenueWAT", 900_000_000_000.0, nil),
            ("OtherBusinessRevenueWAT", 118_364_000_000.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "ShippingBusinessRevenueAndOtherOperatingRevenueWAT")
        #expect(result.current == 1_018_364_000_000.0)
    }

    @Test func testResolveNetSalesLeavesNetSalesUnchanged() {
        let fs = makeFieldSet(("NetSales", 1_000.0, 900.0))
        let result = resolveNetSales(fs)
        #expect(result.tag == "NetSales")
        #expect(result.current == 1_000.0)
        #expect(result.prior == 900.0)
    }

    /// 営業収益合計 = 売上高 + 営業収入。合計が内訳の和に一致するとき合計を使う。
    @Test func testResolveNetSalesPrefersOperatingRevenueTotalWhenItEqualsComponents() {
        let fs = makeFieldSet(
            ("NetSales", 8_893_693_000_000.0, 10_342_323_000_000.0),
            ("OperatingRevenue2", 1_536_575_000_000.0, 1_630_439_000_000.0),
            ("OperatingRevenue1", 10_430_269_000_000.0, 11_972_762_000_000.0)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "OperatingRevenue1")
        #expect(result.current == 10_430_269_000_000.0)
        #expect(result.prior == 11_972_762_000_000.0)
    }

    /// 百万円開示の 1 単位丸め（売上高+営業収入が合計と 1 百万円ずれる）でも合計を使う。
    @Test func testResolveNetSalesPrefersOperatingRevenueTotalWithinOneMillionYen() {
        let fs = makeFieldSet(
            ("NetSales", 8_893_693_000_000.0, nil),
            ("OperatingRevenue2", 1_536_575_000_000.0, nil),
            ("OperatingRevenue1", 10_430_269_000_000.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "OperatingRevenue1")
        #expect(result.current == 10_430_269_000_000.0)
    }

    /// 合計が内訳の和と一致しないときは売上高の先勝ちを残す。
    @Test func testResolveNetSalesKeepsNetSalesWhenOperatingRevenueDoesNotEqualComponents() {
        let fs = makeFieldSet(
            ("NetSales", 1_000_000_000.0, nil),
            ("OperatingRevenue2", 200_000_000.0, nil),
            ("OperatingRevenue1", 2_000_000_000.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "NetSales")
        #expect(result.current == 1_000_000_000.0)
    }

    /// 営業収益合計だけが乗っていて内訳が1つのときは先勝ちのまま。
    @Test func testResolveNetSalesDoesNotSwitchWhenOnlyNetSalesAndTotalPresent() {
        let fs = makeFieldSet(
            ("NetSales", 1_000_000_000.0, nil),
            ("OperatingRevenue1", 1_000_000_000.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "NetSales")
        #expect(result.current == 1_000_000_000.0)
    }

    /// 内訳が `OperatingRevenue2` 以外（その他営業収入）でも、和が一致すれば合計。
    @Test func testResolveNetSalesPrefersTotalForOtherOperatingRevenueComponent() {
        let fs = makeFieldSet(
            ("NetSales", 401_958_000_000.0, nil),
            ("OtherOperatingRevenue2RevOA", 90_412_000_000.0, nil),
            ("OperatingRevenue1", 492_370_000_000.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "OperatingRevenue1")
        #expect(result.current == 492_370_000_000.0)
    }

    /// 営業収入合計とその子（不動産賃貸収入）が両方あっても二重計上せず合計を使う。
    @Test func testResolveNetSalesIgnoresNestedOperatingRevenueChildWhenSubsetSums() {
        let fs = makeFieldSet(
            ("NetSales", 7_761_467_000.0, nil),
            ("OperatingRevenue2", 220_981_000.0, nil),
            ("RentIncomeOfRealEstateRevOA", 220_981_000.0, nil),
            ("OperatingRevenue1", 7_982_449_000.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "OperatingRevenue1")
        #expect(result.current == 7_982_449_000.0)
    }

    /// 内訳3つの百万円丸めで合計が 2 百万円ずれても合計を使う。
    @Test func testResolveNetSalesPrefersTotalWhenThreeComponentsRoundByTwoMillionYen() {
        let fs = makeFieldSet(
            ("NetSales", 417_976_000_000.0, nil),
            ("RentIncomeOfRealEstateRevOA", 17_117_000_000.0, nil),
            ("OtherOperatingRevenue2RevOA", 20_915_000_000.0, nil),
            ("OperatingRevenue1", 456_010_000_000.0, nil)
        )
        let result = resolveNetSales(fs)
        #expect(result.tag == "OperatingRevenue1")
        #expect(result.current == 456_010_000_000.0)
    }

    // MARK: - resolveAggregate

    @Test func testAggregateSumsAllComponents() {
        let fs = makeFieldSet(("TagA", 100.0, 90.0), ("TagB", 200.0, 180.0))
        let result = resolveAggregate(fs, componentTagLists: [["TagA"], ["TagB"]])
        #expect(abs((result.current!) - (300.0)) <= (1e-9))
        #expect(abs((result.prior!) - (270.0)) <= (1e-9))
    }

    @Test func testAggregatePartialComponentsStillAggregate() {
        let fs = makeFieldSet(("TagA", 100.0, nil))
        let result = resolveAggregate(fs, componentTagLists: [["TagA"], ["TagB"]])
        #expect(result.current == 100.0)
        #expect(result.prior == nil)
    }

    @Test func testAggregateNoComponentsFound() {
        let result = resolveAggregate([:], componentTagLists: [["TagA"], ["TagB"]])
        #expect(result.tag == nil)
        #expect(result.current == nil)
        #expect(result.prior == nil)
    }

    @Test func testAggregateTagIsJoinedWithPlus() {
        let fs = makeFieldSet(("TagA", 100.0, nil), ("TagB", 200.0, nil))
        let result = resolveAggregate(fs, componentTagLists: [["TagA"], ["TagB"]])
        #expect((result.tag ?? "").contains("TagA"))
        #expect((result.tag ?? "").contains("TagB"))
    }

    // MARK: - deriveSubtraction

    @Test func testDeriveSubtractsValues() {
        let fs = makeFieldSet(("Total", 500.0, 450.0), ("Cost", 200.0, 180.0))
        let result = deriveSubtraction(fs, minuendTags: ["Total"], subtrahendTags: ["Cost"])
        #expect(abs((result.current!) - (300.0)) <= (1e-9))
        #expect(abs((result.prior!) - (270.0)) <= (1e-9))
    }

    @Test func testDeriveNilMinuendReturnsNil() {
        let fs = makeFieldSet(("Total", nil, nil), ("Cost", 200.0, 180.0))
        let result = deriveSubtraction(fs, minuendTags: ["Total"], subtrahendTags: ["Cost"])
        #expect(result.current == nil)
        #expect(result.prior == nil)
    }

    @Test func testDeriveNilSubtrahendReturnsNil() {
        let fs = makeFieldSet(("Total", 500.0, 450.0))
        let result = deriveSubtraction(fs, minuendTags: ["Total"], subtrahendTags: ["Cost"])
        #expect(result.current == nil)
        #expect(result.prior == nil)
    }

    @Test func testDeriveTagContainsMinusSeparator() {
        let fs = makeFieldSet(("Total", 500.0, nil), ("Cost", 200.0, nil))
        let result = deriveSubtraction(fs, minuendTags: ["Total"], subtrahendTags: ["Cost"])
        #expect((result.tag ?? "").contains("-"))
    }

    // MARK: - fieldSetFromDuration

    @Test func testDurationExactCurrentYearDuration() {
        let tagElements: XbrlTagElements = [
            "Sales": [
                "CurrentYearDuration": 1000.0,
                "Prior1YearDuration": 900.0,
            ]
        ]
        let fs = fieldSetFromDuration(tagElements)
        #expect(fs["Sales"]?.current == 1000.0)
        #expect(fs["Sales"]?.prior == 900.0)
    }

    @Test func testDurationConsolidatedMemberSuffixExcluded() {
        // Member 末尾はセグメント軸として連結コンテキストに認識されない
        // （存在記録として current=nil のマーカーにはなる）
        let tagElements: XbrlTagElements = [
            "Sales": ["CurrentYearDuration_ConsolidatedMember": 1000.0]
        ]
        let fs = fieldSetFromDuration(tagElements)
        #expect(fs["Sales"]?.current ?? nil == nil)
    }

    @Test func testDurationNonMemberSuffixAccepted() {
        // Member で終わらない連結コンテキストはフォールバックで拾われる
        let tagElements: XbrlTagElements = [
            "Sales": ["CurrentYearDuration_SomeSegment": 1000.0]
        ]
        let fs = fieldSetFromDuration(tagElements)
        #expect(fs["Sales"]?.current == 1000.0)
    }

    @Test func testDurationEmptyInputReturnsEmpty() {
        #expect(fieldSetFromDuration([:]).isEmpty)
    }

    @Test func testDurationIncludesInstantOnlyTagsAsMarkers() {
        // Instant のみのタグは存在記録として current=nil で含まれる
        let tagElements: XbrlTagElements = [
            "SomeMarker": ["CurrentYearInstant": 1.0]
        ]
        let fs = fieldSetFromDuration(tagElements)
        #expect(fs["SomeMarker"] != nil)
        #expect(fs["SomeMarker"]?.current ?? nil == nil)
    }

    // MARK: - fieldSetFromInstant

    @Test func testInstantExactCurrentYearInstant() {
        let tagElements: XbrlTagElements = [
            "Assets": [
                "CurrentYearInstant": 5000.0,
                "Prior1YearInstant": 4500.0,
            ]
        ]
        let fs = fieldSetFromInstant(tagElements)
        #expect(fs["Assets"]?.current == 5000.0)
        #expect(fs["Assets"]?.prior == 4500.0)
    }

    @Test func testInstantPrefersCurrentYearInstantOverFilingDateInstantDeterministically() {
        let tagElements: XbrlTagElements = [
            "Employees": [
                "FilingDateInstant": 100.0,
                "CurrentYearInstant": 200.0,
            ]
        ]
        let fs = fieldSetFromInstant(tagElements)
        #expect(fs["Employees"]?.current == 200.0)
    }

    @Test func testInstantEmptyInputReturnsEmpty() {
        #expect(fieldSetFromInstant([:]).isEmpty)
    }
}
