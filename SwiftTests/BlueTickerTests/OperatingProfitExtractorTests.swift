// 営業利益の直接取得・GP−SGA 計算・経常利益フォールバック・連結優先を検証する。

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct OperatingProfitExtractorTests {

    private func extract(in dir: URL) -> OperatingProfitResult {
        let (fs, std) = XBRLTestSupport.durationFieldSet(in: dir)
        return OperatingProfitExtractor.extract(fieldSet: fs, accountingStandard: std)
    }

    // MARK: - 保険判定

    @Test func testPriorOnlyInsuranceRevenueStillReturnsOperatingProfit() {
        // エアトリ 6191 の形。前期だけの InsuranceRevenueIFRS は保険とみなさない
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:InsuranceRevenueIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">69000000</jpifrs_cor:InsuranceRevenueIFRS>
            <jpifrs_cor:OperatingProfitLossIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">2368000000</jpifrs_cor:OperatingProfitLossIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.operatingProfit == 2_368_000_000)
        }
    }

    @Test func testCurrentInsuranceRevenueSuppressesOperatingProfit() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:InsuranceRevenueIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">7693560000000</jpifrs_cor:InsuranceRevenueIFRS>
            <jpifrs_cor:OperatingProfitLossIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">200000000000</jpifrs_cor:OperatingProfitLossIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.operatingProfit == nil)
        }
    }

    // MARK: - 直接法

    @Test func testJgaapDirectTagReturnsCurrentAndPriorOperatingProfit() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">500000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">450000000000</jppfs_cor:OperatingIncomeLoss>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.label == "営業利益")
            #expect(result.accountingStandard == "J-GAAP")
            #expect(result.operatingProfit == 500_000_000_000)
            #expect(result.operatingProfitPrior == 450_000_000_000)
        }
    }

    @Test func testIfrsDirectTagReturnsCurrentAndPriorOperatingProfit() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:OperatingProfitLossIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">755816000000</jpifrs_cor:OperatingProfitLossIFRS>
            <jpifrs_cor:OperatingProfitLossIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">696000000000</jpifrs_cor:OperatingProfitLossIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.accountingStandard == "IFRS")
            #expect(result.operatingProfit == 755_816_000_000)
            #expect(result.operatingProfitPrior == 696_000_000_000)
        }
    }

    // MARK: - 計算法（GP − SGA）

    @Test func testComputedIfrsGpMinusSga() {
        let gpCurrent = 2_607_357_000_000.0
        let gpPrior = 2_434_185_000_000.0
        let sgaCurrent = 1_851_541_000_000.0
        let sgaPrior = 1_686_041_000_000.0

        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:GrossProfitIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">\(Int(gpCurrent))</jpifrs_cor:GrossProfitIFRS>
            <jpifrs_cor:GrossProfitIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">\(Int(gpPrior))</jpifrs_cor:GrossProfitIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">\(Int(sgaCurrent))</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">\(Int(sgaPrior))</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed")
            #expect(result.label == "営業利益")
            #expect(result.accountingStandard == "IFRS")
            #expect(result.operatingProfit == gpCurrent - sgaCurrent)
            #expect(result.operatingProfitPrior == gpPrior - sgaPrior)
            #expect(result.sga == sgaCurrent)
            #expect(result.sgaPrior == sgaPrior)
        }
    }

    @Test func testComputedIfrsPriorOnly() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:GrossProfitIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">2000000000000</jpifrs_cor:GrossProfitIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">1500000000000</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed")
            #expect(result.operatingProfit == nil)
            #expect(result.operatingProfitPrior == 500_000_000_000)
        }
    }

    @Test func testComputedPrefersDirectOverGpSga() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:OperatingProfitLossIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">800000000000</jpifrs_cor:OperatingProfitLossIFRS>
            <jpifrs_cor:GrossProfitIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">2000000000000</jpifrs_cor:GrossProfitIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1500000000000</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.operatingProfit == 800_000_000_000)
            #expect(result.sga == 1_500_000_000_000)
        }
    }

    // MARK: - フォールバック

    @Test func testInsuranceJgaapDoesNotFallbackToOrdinaryIncomeAndKeepsSGA() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeINS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">5625758000000</jppfs_cor:OperatingIncomeINS>
            <jppfs_cor:OrdinaryIncome contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">271946000000</jppfs_cor:OrdinaryIncome>
            <jppfs_cor:ProjectExpensesINS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">413370000000</jppfs_cor:ProjectExpensesINS>
            <jppfs_cor:ProjectExpensesINS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">400000000000</jppfs_cor:ProjectExpensesINS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.operatingProfit == nil)
            #expect(result.operatingProfitPrior == nil)
            #expect(result.sga == 413_370_000_000)
            #expect(result.sgaPrior == 400_000_000_000)
        }
    }

    @Test func testInsuranceJgaapPicksSalesAndAdministrativeExpenses() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeINS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">8440114000000</jppfs_cor:OperatingIncomeINS>
            <jppfs_cor:OrdinaryIncome contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1460007000000</jppfs_cor:OrdinaryIncome>
            <jppfs_cor:SalesAndAdministrativeExpensesOEINS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1401394000000</jppfs_cor:SalesAndAdministrativeExpensesOEINS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.operatingProfit == nil)
            #expect(result.sga == 1_401_394_000_000)
        }
    }

    @Test func testInsuranceIfrsDoesNotComputeOperatingProfitAndKeepsGA() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:InsuranceRevenueIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">7693560000000</jpifrs_cor:InsuranceRevenueIFRS>
            <jpifrs_cor:GeneralAndAdministrativeExpensesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">723908000000</jpifrs_cor:GeneralAndAdministrativeExpensesIFRS>
            <jpifrs_cor:GeneralAndAdministrativeExpensesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">700000000000</jpifrs_cor:GeneralAndAdministrativeExpensesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.operatingProfit == nil)
            #expect(result.sga == 723_908_000_000)
            #expect(result.sgaPrior == 700_000_000_000)
        }
    }

    @Test func testOrdinaryIncomeFallback() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OrdinaryIncomeSummaryOfBusinessResults contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1200000000000</jppfs_cor:OrdinaryIncomeSummaryOfBusinessResults>
            <jppfs_cor:OrdinaryIncomeSummaryOfBusinessResults contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">1000000000000</jppfs_cor:OrdinaryIncomeSummaryOfBusinessResults>
            <jppfs_cor:OrdinaryIncome contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">300000000000</jppfs_cor:OrdinaryIncome>
            <jppfs_cor:OrdinaryIncome contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">280000000000</jppfs_cor:OrdinaryIncome>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "ordinary_income")
            #expect(result.label == "経常利益")
            #expect(result.operatingProfit == 300_000_000_000)
        }
    }

    @Test func testConsolidatedPreferredOverNonconsolidated() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">900000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration_NonConsolidatedMember"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:OperatingIncomeLoss>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.operatingProfit == 900_000_000_000)
        }
    }

    @Test func testPureContextOverSegmentContext() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">900000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">850000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="Prior1YearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">90000000000</jppfs_cor:OperatingIncomeLoss>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.operatingProfit == 900_000_000_000)
            #expect(result.operatingProfitPrior == 850_000_000_000)
        }
    }

    @Test func testSingleEntityUsesPlainContext() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">150000000000</jppfs_cor:OperatingIncomeLoss>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.operatingProfit == 150_000_000_000)
        }
    }

    @Test func testSingleEntityPureContextOverSegmentContext() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">150000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="CurrentYearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">25000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">140000000000</jppfs_cor:OperatingIncomeLoss>
            <jppfs_cor:OperatingIncomeLoss contextRef="Prior1YearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">20000000000</jppfs_cor:OperatingIncomeLoss>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.operatingProfit == 150_000_000_000)
            #expect(result.operatingProfitPrior == 140_000_000_000)
        }
    }

    // MARK: - 計算法（売上高 − 売上原価 − 販管費。売上総利益・営業利益のタグ行が無い IFRS）

    /// 日本ハム 2282 S100YEEQ（2026年3月期）の PL 形。営業利益の行は無く、売上高・売上原価・販管費だけが並ぶ。
    @Test func testIfrsSalesMinusCostMinusSgaWhenNoGrossProfitOrOperatingProfitTag() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:NetSalesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1457391000000</jpifrs_cor:NetSalesIFRS>
            <jpifrs_cor:NetSalesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">1370553000000</jpifrs_cor:NetSalesIFRS>
            <jpifrs_cor:CostOfSalesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1206807000000</jpifrs_cor:CostOfSalesIFRS>
            <jpifrs_cor:CostOfSalesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">1150170000000</jpifrs_cor:CostOfSalesIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">192984000000</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">184000000000</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed_sales_cost_sga")
            #expect(result.label == "営業利益")
            #expect(result.accountingStandard == "IFRS")
            #expect(result.operatingProfit == 57_600_000_000)
            #expect(result.operatingProfitPrior == 36_383_000_000)
            #expect(result.sga == 192_984_000_000)
            #expect(result.sgaPrior == 184_000_000_000)
        }
    }

    /// 売上原価が無い年は売上を営業利益に見立てない（欠測を 0 にしない）。
    @Test func testIfrsSalesMinusCostMinusSgaNeedsCost() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:NetSalesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1457391000000</jpifrs_cor:NetSalesIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">192984000000</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.operatingProfit == nil)
        }
    }

    /// 本表に売上収益タグが無く、主要な経営指標等の売上だけがある会社（デジタルガレージ形：PL の収益計は
    /// 金融収益・持分法益を含む）では算出しない。
    @Test func testIfrsSalesMinusCostMinusSgaIgnoresSummarySales() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:RevenueIFRSSummaryOfBusinessResults contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">40971000000</jpifrs_cor:RevenueIFRSSummaryOfBusinessResults>
            <jpifrs_cor:CostOfSalesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">13285000000</jpifrs_cor:CostOfSalesIFRS>
            <jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">23492000000</jpifrs_cor:SellingGeneralAndAdministrativeExpensesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.operatingProfit == nil)
        }
    }

    @Test func testNotFound() {
        let xml = XBRLTestSupport.makeXbrlDuration("")
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.operatingProfit == nil)
            #expect(result.operatingProfitPrior == nil)
        }
    }
}
