// 損益計算書（Duration コンテキスト）から売上総利益を抽出するロジックを検証する。
// 抽出戦略: 直接法（販管費の直上が営業総利益ならそちら。イオンは事業利益＝営業利益）
// → 営業総利益 → 営業収益−営業費用+販管費 → 銀行業務粗利益 → 計算法（売上−原価。原価欠測は null）

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct GrossProfitExtractorTests {

    private func extract(in dir: URL) -> GrossProfitResult {
        let (fs, std) = XBRLTestSupport.durationFieldSet(in: dir)
        return GrossProfitExtractor.extract(fieldSet: fs, accountingStandard: std, xbrlDir: dir)
    }

    // MARK: - 直接法

    @Test func testDirectTagJgaap() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">120000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">110000000000</jppfs_cor:GrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.accountingStandard == "J-GAAP")
            #expect(result.grossProfit == 120_000_000_000)
            #expect(result.grossProfitPrior == 110_000_000_000)
        }
    }

    @Test func testDirectTagIfrs() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:GrossProfitIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">550764000000</jpifrs_cor:GrossProfitIFRS>
            <jpifrs_cor:GrossProfitIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">520000000000</jpifrs_cor:GrossProfitIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.accountingStandard == "IFRS")
            #expect(result.grossProfit == 550_764_000_000)
            #expect(result.grossProfitPrior == 520_000_000_000)
        }
    }

    // MARK: - 計算法

    @Test func testComputedJgaapNetsalesCostofsales() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:NetSales contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">300000000000</jppfs_cor:NetSales>
            <jppfs_cor:NetSales contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">280000000000</jppfs_cor:NetSales>
            <jppfs_cor:CostOfSales contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">180000000000</jppfs_cor:CostOfSales>
            <jppfs_cor:CostOfSales contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">170000000000</jppfs_cor:CostOfSales>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed")
            #expect(result.accountingStandard == "J-GAAP")
            #expect(result.grossProfit == 120_000_000_000)
            #expect(result.grossProfitPrior == 110_000_000_000)
        }
    }

    @Test func testDirectJgaapOperatingGrossProfit() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingRevenue1 contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">27840047000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingRevenue1 contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">26512364000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingGrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">3320406000</jppfs_cor:OperatingGrossProfit>
            <jppfs_cor:OperatingGrossProfit contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">2932980000</jppfs_cor:OperatingGrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "operating_gross_profit")
            #expect(result.grossProfit == 3_320_406_000)
            #expect(result.grossProfitPrior == 2_932_980_000)
            #expect(result.grossProfitLabel == "営業総利益")
        }
    }

    @Test func testOperatingGrossProfitBeatsOpexPlusSga() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingRevenue1 contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">27840047000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">24519641000</jppfs_cor:OperatingExpenses>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1000000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
            <jppfs_cor:OperatingGrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">3320406000</jppfs_cor:OperatingGrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "operating_gross_profit")
            #expect(result.grossProfit == 3_320_406_000)
        }
    }

    @Test func testOperatingGrossProfitBeatsMerchandiseWhenItIsSgaParent() {
        // イオン 26/02。営業総利益 − 販管費 ＝ 営業利益。
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">2649178000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">2515596000000</jppfs_cor:GrossProfit>
            <jppfs_cor:OperatingGrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">3910376000000</jppfs_cor:OperatingGrossProfit>
            <jppfs_cor:OperatingGrossProfit contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">3755736000000</jppfs_cor:OperatingGrossProfit>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">3639916000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">3516989000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
            <jppfs_cor:OperatingIncome contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">270459000000</jppfs_cor:OperatingIncome>
            <jppfs_cor:OperatingIncome contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">237747000000</jppfs_cor:OperatingIncome>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "operating_gross_profit")
            #expect(result.grossProfitLabel == "営業総利益")
            #expect(result.grossProfit == 3_910_376_000_000)
            #expect(result.grossProfitPrior == 3_755_736_000_000)
        }
    }

    @Test func testMerchandiseGrossProfitBeatsOperatingWhenCloserToOpPlusSga() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:OperatingGrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">50000000000</jppfs_cor:OperatingGrossProfit>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">20000000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
            <jppfs_cor:OperatingIncome contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">80000000000</jppfs_cor:OperatingIncome>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == 100_000_000_000)
            #expect(result.grossProfitLabel == nil)
        }
    }

    @Test func testKeepsMerchandiseGrossProfitWhenOperatingProfitIsMissing() {
        // OP 欠測時に営業総利益へ寄せると、OP 抽出器の GrossProfit−SGA と符号が食い違う。
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:OperatingGrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">150000000000</jppfs_cor:OperatingGrossProfit>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">120000000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == 100_000_000_000)
            #expect(result.grossProfitLabel == nil)
        }
    }

    @Test func testOperatingRevenueMinusOpexPlusSgaBeatsBankFeeFragment() {
        // イオンFS 23/02 相当の合成。実ファイル回帰は RealXbrlGrossProfitExtractorTests
        // （S100QTUM）。役務タグがあっても本表の営業収益/営業費用/販管費を使う。
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingRevenue1 contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">451767000000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingRevenue1 contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">470657000000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">392907000000</jppfs_cor:OperatingExpenses>
            <jppfs_cor:OperatingExpenses contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">411804000000</jppfs_cor:OperatingExpenses>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">342034000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">347766000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
            <jppfs_cor:FeesAndCommissionsOIBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">62178000000</jppfs_cor:FeesAndCommissionsOIBNK>
            <jppfs_cor:FeesAndCommissionsPaymentsOEBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">11345000000</jppfs_cor:FeesAndCommissionsPaymentsOEBNK>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "operating_revenue_minus_opex_plus_sga")
            #expect(result.grossProfitLabel == "販管費控除前営業利益")
            #expect(result.grossProfit == 400_894_000_000)
            #expect(result.grossProfitPrior == 406_619_000_000)
        }
    }

    @Test func testOperatingRevenueMinusOpexPlusSgaRejectsSgaAboveOpex() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingRevenue1 contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">40000000000</jppfs_cor:OperatingExpenses>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">50000000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
            <jppfs_cor:FeesAndCommissionsOIBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">8000000000</jppfs_cor:FeesAndCommissionsOIBNK>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "business_gross_profit")
            #expect(result.grossProfit == 8_000_000_000)
        }
    }

    @Test func testComputedJgaapOperatingRevenueOperatingCost() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingRevenue1 contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">27840047000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingCost contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">24519640000</jppfs_cor:OperatingCost>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed")
            #expect(result.grossProfit == 3_320_407_000)
        }
    }

    @Test func testComputedIfrsRevenueCostofsales() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:NetSalesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">500000000000</jpifrs_cor:NetSalesIFRS>
            <jpifrs_cor:NetSalesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">460000000000</jpifrs_cor:NetSalesIFRS>
            <jpifrs_cor:CostOfSalesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">300000000000</jpifrs_cor:CostOfSalesIFRS>
            <jpifrs_cor:CostOfSalesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">280000000000</jpifrs_cor:CostOfSalesIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed")
            #expect(result.accountingStandard == "IFRS")
            #expect(result.grossProfit == 200_000_000_000)
            #expect(result.grossProfitPrior == 180_000_000_000)
        }
    }

    @Test func testInsuranceRevenueIfrsDoesNotComputeGrossProfit() {
        // 保険収益は売上だが原価0の粗利益（粗利率100%）にしてはいけない
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:InsuranceRevenueIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">7693560000000</jpifrs_cor:InsuranceRevenueIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
            #expect(result.grossProfitPrior == nil)
        }
    }

    @Test func testInsuranceDirectGrossProfitTagIsStillNull() {
        // 保険 filing では GrossProfitIFRS があっても粗利益は出さない
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:InsuranceRevenueIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">7693560000000</jpifrs_cor:InsuranceRevenueIFRS>
            <jpifrs_cor:GrossProfitIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">200000000000</jpifrs_cor:GrossProfitIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
        }
    }

    @Test func testInsuranceFilingDoesNotUseOpexPlusSga() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:InsuranceRevenueIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">7693560000000</jpifrs_cor:InsuranceRevenueIFRS>
            <jppfs_cor:OperatingRevenue1 contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">451767000000</jppfs_cor:OperatingRevenue1>
            <jppfs_cor:OperatingExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">392907000000</jppfs_cor:OperatingExpenses>
            <jppfs_cor:SellingGeneralAndAdministrativeExpenses contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">342034000000</jppfs_cor:SellingGeneralAndAdministrativeExpenses>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
        }
    }

    @Test func testOperatingIncomeINSDoesNotComputeGrossProfit() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OperatingIncomeINS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">5625758000000</jppfs_cor:OperatingIncomeINS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
        }
    }

    @Test func testPriorOnlyInsuranceRevenueIsNotInsuranceFiling() {
        // エアトリ 6191 S100V0TI の形。提出者拡張の InsuranceRevenueIFRS が前期だけ値を持つ
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpcrp_cor:InsuranceRevenueIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">69000000</jpcrp_cor:InsuranceRevenueIFRS>
            <jpcrp_cor:InsuranceRevenueIFRS contextRef="CurrentYearDuration"
                xsi:nil="true" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"/>
            <jpifrs_cor:GrossProfitIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">15530000000</jpifrs_cor:GrossProfitIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == 15_530_000_000)
        }
    }

    @Test func testComputedNoCogsLeavesGrossProfitNil() {
        // 売上原価タグが無いときは売上高を粗利益にしない（粗利率 100% を発明しない）
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:NetSales contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:NetSales>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
            #expect(result.grossProfitPrior == nil)
        }
    }

    @Test func testIfrsOperatingRevenuesWithoutGrossProfitIsNil() {
        // NTT S100YCP3: OperatingRevenuesIFRS と営業利益はあるが、売上総利益タグも売上原価も無い。
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:BorrowingsCLIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">10000000000</jpifrs_cor:BorrowingsCLIFRS>
            <jpifrs_cor:OperatingRevenuesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">14409121000000</jpifrs_cor:OperatingRevenuesIFRS>
            <jpifrs_cor:OperatingRevenuesIFRS contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">13704727000000</jpifrs_cor:OperatingRevenuesIFRS>
            <jpifrs_cor:OperatingProfitLossIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1706221000000</jpifrs_cor:OperatingProfitLossIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.accountingStandard == "IFRS")
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
            #expect(result.grossProfitPrior == nil)
        }
    }

    @Test func testComputedDisclosedZeroCogsStillComputes() {
        // 売上原価タグが 0 として開示されているときは計算する（欠測とは違う）
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:NetSales contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:NetSales>
            <jppfs_cor:CostOfSales contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">0</jppfs_cor:CostOfSales>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed")
            #expect(result.grossProfit == 100_000_000_000)
        }
    }

    // MARK: - 銀行業務粗利益

    @Test func testComputedBankBusinessGrossProfit() {
        // 三菱UFJ 2025年3月期相当
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:OrdinaryIncomeBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">13629997000000</jppfs_cor:OrdinaryIncomeBNK>
            <jppfs_cor:OrdinaryIncomeBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">11890350000000</jppfs_cor:OrdinaryIncomeBNK>
            <jppfs_cor:InterestIncomeOIBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">8467719000000</jppfs_cor:InterestIncomeOIBNK>
            <jppfs_cor:InterestIncomeOIBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">7468679000000</jppfs_cor:InterestIncomeOIBNK>
            <jppfs_cor:InterestExpensesOEBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">5591266000000</jppfs_cor:InterestExpensesOEBNK>
            <jppfs_cor:InterestExpensesOEBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">5011105000000</jppfs_cor:InterestExpensesOEBNK>
            <jppfs_cor:TrustFeesBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">144395000000</jppfs_cor:TrustFeesBNK>
            <jppfs_cor:TrustFeesBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">139363000000</jppfs_cor:TrustFeesBNK>
            <jppfs_cor:FeesAndCommissionsOIBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">2360111000000</jppfs_cor:FeesAndCommissionsOIBNK>
            <jppfs_cor:FeesAndCommissionsOIBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">2047232000000</jppfs_cor:FeesAndCommissionsOIBNK>
            <jppfs_cor:FeesAndCommissionsPaymentsOEBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">414289000000</jppfs_cor:FeesAndCommissionsPaymentsOEBNK>
            <jppfs_cor:FeesAndCommissionsPaymentsOEBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">365940000000</jppfs_cor:FeesAndCommissionsPaymentsOEBNK>
            <jppfs_cor:TradingIncomeOIBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">454258000000</jppfs_cor:TradingIncomeOIBNK>
            <jppfs_cor:TradingIncomeOIBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">368172000000</jppfs_cor:TradingIncomeOIBNK>
            <jppfs_cor:OtherOrdinaryIncomeOIBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">505980000000</jppfs_cor:OtherOrdinaryIncomeOIBNK>
            <jppfs_cor:OtherOrdinaryIncomeOIBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">679329000000</jppfs_cor:OtherOrdinaryIncomeOIBNK>
            <jppfs_cor:OtherOrdinaryExpensesOEBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1107697000000</jppfs_cor:OtherOrdinaryExpensesOEBNK>
            <jppfs_cor:OtherOrdinaryExpensesOEBNK contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">593515000000</jppfs_cor:OtherOrdinaryExpensesOEBNK>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "business_gross_profit")
            #expect(result.grossProfit == 4_819_211_000_000)
            #expect(result.grossProfitPrior == 4_732_215_000_000)
            #expect(result.grossProfitLabel == "連結業務粗利益")
        }
    }

    @Test func testBankBusinessGrossProfitAllowsTradingIncomeWithoutExpense() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:TradingIncomeOIBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">454258000000</jppfs_cor:TradingIncomeOIBNK>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "business_gross_profit")
            #expect(result.grossProfit == 454_258_000_000)
        }
    }

    @Test func testBankBusinessGrossProfitAllowsTradingExpenseWithoutIncome() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:TradingExpensesOEBNK contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">12000000000</jppfs_cor:TradingExpensesOEBNK>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "business_gross_profit")
            #expect(result.grossProfit == -12_000_000_000)
        }
    }

    // MARK: - 連結優先

    @Test func testConsolidatedOverNonconsolidated() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">200000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration_NonConsolidatedMember"
                unitRef="JPY" decimals="-6">50000000000</jppfs_cor:GrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == 200_000_000_000)
        }
    }

    @Test func testPureContextOverSegmentContext() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">200000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">50000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">180000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="Prior1YearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">45000000000</jppfs_cor:GrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == 200_000_000_000)
            #expect(result.grossProfitPrior == 180_000_000_000)
        }
    }

    @Test func testSingleEntityUsesPlainContext() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">50000000000</jppfs_cor:GrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == 50_000_000_000)
        }
    }

    @Test func testSingleEntityPureContextOverSegmentContext() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">50000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="CurrentYearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">10000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">45000000000</jppfs_cor:GrossProfit>
            <jppfs_cor:GrossProfit contextRef="Prior1YearDuration_SomeSegmentMember"
                unitRef="JPY" decimals="-6">9000000000</jppfs_cor:GrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == 50_000_000_000)
            #expect(result.grossProfitPrior == 45_000_000_000)
        }
    }

    // MARK: - not_found

    @Test func testNotFoundEmptyDir() {
        XBRLTestSupport.withXbrlDir(nil) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
            #expect(result.grossProfitPrior == nil)
        }
    }

    @Test func testNotFoundNoMatchingTags() {
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:TotalAssets contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">999000000000</jppfs_cor:TotalAssets>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
        }
    }

    @Test func testUsgaapHtmlGrossProfit() {
        // US-GAAP: 連結損益計算書 HTML から売上総利益を抽出する
        let html = """
        <html><body><table>
          <tr><th></th><th>前連結会計年度</th><th>当連結会計年度</th></tr>
          <tr><td>売上総利益</td><td>1,033,224</td><td>1,137,928</td></tr>
        </table></body></html>
        """
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpcrp_cor:CashAndCashEquivalentsUSGAAPSummaryOfBusinessResults
                contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">1000000</jpcrp_cor:CashAndCashEquivalentsUSGAAPSummaryOfBusinessResults>
        """)
        XBRLTestSupport.withXbrlDir(xml, extraFiles: ["0105010.htm": html]) { dir in
            let result = extract(in: dir)
            #expect(result.method == "usgaap_html")
            #expect(result.accountingStandard == "US-GAAP")
            #expect(result.grossProfit == 1_137_928 * Financial.millionYen)
            #expect(result.grossProfitPrior == 1_033_224 * Financial.millionYen)
        }
    }

    @Test func testIfrsTextblockFallbackWhenNoCogsTag() {
        // IFRS Summary型: 売上原価タグが存在しない場合、PL TextBlock から粗利益を抽出する
        // （売上高のみの computed で過大値を返さない）
        let tableHtml = "&lt;table&gt;"
            + "&lt;tr&gt;&lt;td&gt;売上原価&lt;/td&gt;&lt;td&gt;300,000&lt;/td&gt;&lt;td&gt;320,000&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;売上総利益&lt;/td&gt;&lt;td&gt;180,000&lt;/td&gt;&lt;td&gt;200,000&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jpifrs_cor:NetSalesIFRS contextRef="CurrentYearDuration"
                unitRef="JPY" decimals="-6">520000000000</jpifrs_cor:NetSalesIFRS>
            <jpcrp_cor:ConsolidatedStatementOfIncomeIFRSTextBlock
                contextRef="CurrentYearDuration">\(tableHtml)</jpcrp_cor:ConsolidatedStatementOfIncomeIFRSTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "ifrs_textblock")
            #expect(result.accountingStandard == "IFRS")
            #expect(result.grossProfit == 200_000 * Financial.millionYen)
            #expect(result.grossProfitPrior == 180_000 * Financial.millionYen)
        }
    }

    @Test func testDirectMethodReturnsNilCurrentWhenOnlyPriorYearPresent() {
        // 前期値のみ存在する場合も direct で返す
        let xml = XBRLTestSupport.makeXbrlDuration("""
            <jppfs_cor:GrossProfit contextRef="Prior1YearDuration"
                unitRef="JPY" decimals="-6">100000000000</jppfs_cor:GrossProfit>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "direct")
            #expect(result.grossProfit == nil)
            #expect(result.grossProfitPrior == 100_000_000_000)
        }
    }

    @Test func testBusinessRevenueDoesNotComputeGrossProfitWithoutCogs() {
        let fs = makeFieldSet(("BusinessRevenue", 91_140_000.0, nil))
        let result = GrossProfitExtractor.extract(fieldSet: fs, accountingStandard: "J-GAAP")
        #expect(result.method == "not_found")
        #expect(result.grossProfit == nil)
    }

    @Test func testOperatingRevenueSPFDoesNotComputeGrossProfitWithoutCogs() {
        let fs = makeFieldSet(("OperatingRevenueSPF", 337_709_000_000.0, nil))
        let result = GrossProfitExtractor.extract(fieldSet: fs, accountingStandard: "J-GAAP")
        #expect(result.method == "not_found")
        #expect(result.grossProfit == nil)
    }

    @Test func testShippingRevenueDoesNotComputeGrossProfitWithoutCogs() {
        let fs = makeFieldSet(
            ("ShippingBusinessRevenueAndOtherOperatingRevenueWAT", 1_018_364_000_000.0, nil)
        )
        let result = GrossProfitExtractor.extract(fieldSet: fs, accountingStandard: "J-GAAP")
        #expect(result.method == "not_found")
        #expect(result.grossProfit == nil)
    }

    @Test func testGrossOperatingRevenueDoesNotComputeGrossProfitWithoutCogs() {
        let fs = makeFieldSet(("GrossOperatingRevenue", 91_788_000_000.0, nil))
        let result = GrossProfitExtractor.extract(fieldSet: fs, accountingStandard: "J-GAAP")
        #expect(result.method == "not_found")
        #expect(result.grossProfit == nil)
    }

    @Test func testOperatingRevenuesIFRSDoesNotComputeGrossProfitWithoutCogs() {
        let fs = makeFieldSet(("OperatingRevenuesIFRS", 14_409_121_000_000.0, 13_704_727_000_000.0))
        let result = GrossProfitExtractor.extract(fieldSet: fs, accountingStandard: "IFRS")
        #expect(result.method == "not_found")
        #expect(result.grossProfit == nil)
        #expect(result.grossProfitPrior == nil)
    }

    // MARK: - 売上・売上原価・販管費が営業利益と一致する計算法

    private func duration(_ ns: String, _ tag: String, _ current: Int, _ prior: Int) -> String {
        """
        <\(ns):\(tag) contextRef="CurrentYearDuration" unitRef="JPY" decimals="-3">\(current)</\(ns):\(tag)>
        <\(ns):\(tag) contextRef="Prior1YearDuration" unitRef="JPY" decimals="-3">\(prior)</\(ns):\(tag)>
        """
    }

    /// 鉄道（297A）: 営業収益 − 運輸業等営業費及び売上原価 − 販管費 = 営業利益。
    @Test func testConsistentSalesCostSgaRailway() {
        let xml = XBRLTestSupport.makeXbrlDuration([
            duration("jppfs_cor", "OperatingRevenueRWY", 107_422_042_000, 100_000_000_000),
            duration("jppfs_cor", "OperatingExpensesAndCostOfSalesOfTransportationRWY", 74_420_453_000, 70_000_000_000),
            duration("jppfs_cor", "SellingGeneralAndAdministrativeExpenses", 29_087_540_000, 27_000_000_000),
            duration("jppfs_cor", "OperatingIncome", 3_914_049_000, 3_000_000_000),
        ].joined(separator: "\n"))
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed_consistent")
            // 取り込み時の単位換算で Double の末尾が揺れるため、完全一致ではなく誤差つきで比べる。
            #expect(abs((result.grossProfit ?? 0) - (107_422_042_000 - 74_420_453_000)) < 1)
            #expect(abs((result.grossProfitPrior ?? 0) - 30_000_000_000) < 1)
        }
    }

    /// 創薬（4263）: 事業収益 − 事業原価 − 販管費 = 営業利益。
    @Test func testConsistentSalesCostSgaBusinessRevenue() {
        let xml = XBRLTestSupport.makeXbrlDuration([
            duration("jppfs_cor", "BusinessRevenue", 1_000_000_000, 900_000_000),
            duration("jppfs_cor", "CostOfBusinessRevenue", 200_000_000, 180_000_000),
            duration("jppfs_cor", "SellingGeneralAndAdministrativeExpenses", 900_000_000, 850_000_000),
            duration("jppfs_cor", "OperatingIncome", -100_000_000, -130_000_000),
        ].joined(separator: "\n"))
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "computed_consistent")
            #expect(result.grossProfit == 800_000_000)
            #expect(result.grossProfitPrior == 720_000_000)
        }
    }

    /// 研究開発費など販管費の外に費用があり、営業利益と一致しないときは作らない。
    @Test func testConsistentSalesCostSgaRejectsMismatch() {
        let xml = XBRLTestSupport.makeXbrlDuration([
            duration("jppfs_cor", "BusinessRevenue", 497_211_000, 400_000_000),
            duration("jppfs_cor", "CostOfBusinessRevenue", 17_387_000, 15_000_000),
            duration("jppfs_cor", "SellingGeneralAndAdministrativeExpenses", 562_525_000, 500_000_000),
            duration("jppfs_cor", "OperatingIncome", -330_161_000, -300_000_000),
        ].joined(separator: "\n"))
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.grossProfit == nil)
        }
    }

    /// 売上原価がない会社（NTT 型）は、販管費と営業利益があっても作らない。
    @Test func testConsistentSalesCostSgaNeedsCost() {
        let xml = XBRLTestSupport.makeXbrlDuration([
            duration("jppfs_cor", "BusinessRevenue", 1_000_000_000, 900_000_000),
            duration("jppfs_cor", "SellingGeneralAndAdministrativeExpenses", 900_000_000, 850_000_000),
            duration("jppfs_cor", "OperatingIncome", 100_000_000, 50_000_000),
        ].joined(separator: "\n"))
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(extract(in: dir).method == "not_found")
        }
    }
}
