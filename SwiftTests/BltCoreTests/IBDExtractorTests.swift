// IBDExtractor / IFRSLease.extractLeaseLiabilities の動作を検証する。

import Testing
import Foundation
@testable import BltCore

@Suite struct IBDExtractorTests {

    private func extract(in dir: URL) -> IBDResult {
        let (fs, std) = XBRLTestSupport.instantFieldSet(in: dir)
        return IBDExtractor.extract(fieldSet: fs, accountingStandard: std, xbrlDir: dir)
    }

    /// リース注記 TextBlock を含む XBRL を生成する。
    private func makeXbrlWithLeaseTextblock(_ baseElementsXml: String, leaseHtmlRows: String) -> String {
        // 呼び出し側が既に <table> を含む場合はそのまま（複数表テスト用）
        let leaseHtml = leaseHtmlRows.contains("&lt;table")
            ? leaseHtmlRows
            : "&lt;table&gt;\(leaseHtmlRows)&lt;/table&gt;"
        return XBRLTestSupport.makeXbrlInstant(baseElementsXml + """

            <jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsIFRSTextBlock
                contextRef="CurrentYearInstant">\(leaseHtml)</jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsIFRSTextBlock>
        """)
    }

    private let ifrsBorrowingsXml = """
        <jppfs_cor:BorrowingsCLIFRS contextRef="CurrentYearInstant"
            unitRef="JPY">5923000000</jppfs_cor:BorrowingsCLIFRS>
        <jppfs_cor:BondsPayableNCLIFRS contextRef="CurrentYearInstant"
            unitRef="JPY">204412000000</jppfs_cor:BondsPayableNCLIFRS>
        <jppfs_cor:BorrowingsNCLIFRS contextRef="CurrentYearInstant"
            unitRef="JPY">211795000000</jppfs_cor:BorrowingsNCLIFRS>
    """

    // MARK: - 直接タグ

    /// `InterestBearingDebt` は FSA 標準タクソノミに無い（旧 ibdDirectTags。本番 XBRL にも fact 無し）。
    /// 2026-10-11 に削除したので読まない。
    @Test func testRemovedDirectTagIsNotRead() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:InterestBearingDebt contextRef="CurrentYearInstant"
                unitRef="JPY">500000000000</jppfs_cor:InterestBearingDebt>
            <jppfs_cor:InterestBearingDebt contextRef="Prior1YearInstant"
                unitRef="JPY">450000000000</jppfs_cor:InterestBearingDebt>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.total == nil)
        }
    }

    /// statement が無い合成 XBRL では全 Instant タグへフォールバックし、従来 extract と同じ合計になる。
    @Test func extractCanonicalMatchesExtractWhenStatementIsAbsent() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:InterestBearingDebt contextRef="CurrentYearInstant"
                unitRef="JPY">500000000000</jppfs_cor:InterestBearingDebt>
            <jppfs_cor:InterestBearingDebt contextRef="Prior1YearInstant"
                unitRef="JPY">450000000000</jppfs_cor:InterestBearingDebt>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let canonical = IBDExtractor.extractCanonical(xbrlDir: dir)
            let full = extract(in: dir)
            #expect(canonical.total == full.total)
            #expect(canonical.priorTotal == full.priorTotal)
            #expect(canonical.method == full.method)
        }
    }

    // MARK: - J-GAAP コンポーネント積み上げ

    @Test func testJgaapComponentsSumToTotalIBD() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:ShortTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">10000000000</jppfs_cor:ShortTermLoansPayable>
            <jppfs_cor:CommercialPapersLiabilities contextRef="CurrentYearInstant"
                unitRef="JPY">5000000000</jppfs_cor:CommercialPapersLiabilities>
            <jppfs_cor:CurrentPortionOfBonds contextRef="CurrentYearInstant"
                unitRef="JPY">3000000000</jppfs_cor:CurrentPortionOfBonds>
            <jppfs_cor:CurrentPortionOfLongTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">8000000000</jppfs_cor:CurrentPortionOfLongTermLoansPayable>
            <jppfs_cor:BondsPayable contextRef="CurrentYearInstant"
                unitRef="JPY">50000000000</jppfs_cor:BondsPayable>
            <jppfs_cor:LongTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">30000000000</jppfs_cor:LongTermLoansPayable>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "field_parser")
            #expect(result.accountingStandard == "J-GAAP")
            // 合計: 10+5+3+8+50+30 = 106 十億円
            #expect(result.total == 106_000_000_000)
            let labels = result.components.map(\.label)
            #expect(labels.contains("短期借入金"))
            #expect(labels.contains("コマーシャル・ペーパー"))
            #expect(labels.contains("1年内償還予定の社債"))
            #expect(labels.contains("1年内返済予定の長期借入金"))
            #expect(labels.contains("社債"))
            #expect(labels.contains("長期借入金"))
        }
    }

    // MARK: - IFRS コンポーネント

    @Test func testIfrsComponentsSumToTotalIBD() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:BorrowingsCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">5923000000</jppfs_cor:BorrowingsCLIFRS>
            <jppfs_cor:CommercialPapersLiabilities contextRef="CurrentYearInstant"
                unitRef="JPY">10000000000</jppfs_cor:CommercialPapersLiabilities>
            <jppfs_cor:CurrentPortionOfBondsCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">24989000000</jppfs_cor:CurrentPortionOfBondsCLIFRS>
            <jppfs_cor:CurrentPortionOfLongTermBorrowingsCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">8234000000</jppfs_cor:CurrentPortionOfLongTermBorrowingsCLIFRS>
            <jppfs_cor:BondsPayableNCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">204412000000</jppfs_cor:BondsPayableNCLIFRS>
            <jppfs_cor:BorrowingsNCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">211795000000</jppfs_cor:BorrowingsNCLIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "field_parser")
            #expect(result.accountingStandard == "IFRS")
            // 合計: 5923+10000+24989+8234+204412+211795 = 465353 百万円
            #expect(result.total == 465_353_000_000)
        }
    }

    @Test func testIfrsBondsBorrowingsAndLeaseLiabilitiesTags() {
        // 三菱電機形式: 社債、借入金及びリース負債の流動/非流動集約タグを使う
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesCLIFRS contextRef="Prior1YearInstant"
                unitRef="JPY">151698000000</jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesCLIFRS>
            <jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">120889000000</jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesCLIFRS>
            <jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesNCLIFRS contextRef="Prior1YearInstant"
                unitRef="JPY">242938000000</jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesNCLIFRS>
            <jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesNCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">239772000000</jppfs_cor:BondsBorrowingsAndLeaseLiabilitiesNCLIFRS>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "field_parser")
            #expect(result.accountingStandard == "IFRS")
            #expect(result.total == 360_661_000_000)
            #expect(result.priorTotal == 394_636_000_000)
        }
    }

    // MARK: - 連結優先

    @Test func testConsolidatedOverNonconsolidated() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:ShortTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">999000000000</jppfs_cor:ShortTermLoansPayable>
            <jppfs_cor:ShortTermLoansPayable contextRef="CurrentYearInstant_NonConsolidatedMember"
                unitRef="JPY">100000000000</jppfs_cor:ShortTermLoansPayable>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            let comp = result.components.first { $0.label == "短期借入金" }
            #expect(comp?.current == 999_000_000_000)
        }
    }

    @Test func testIfrsTagPreferredOverJgaapNonconsolidated() {
        // IFRS連結タグが J-GAAP 個別タグより優先される。
        // NetAssets を連結・個別両コンテキストに置いて非連結フォールバックを抑止する。
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:BorrowingsCLIFRS contextRef="CurrentYearInstant"
                unitRef="JPY">5923000000</jppfs_cor:BorrowingsCLIFRS>
            <jppfs_cor:ShortTermLoansPayable contextRef="CurrentYearInstant_NonConsolidatedMember"
                unitRef="JPY">116294000000</jppfs_cor:ShortTermLoansPayable>
            <jppfs_cor:NetAssets contextRef="CurrentYearInstant"
                unitRef="JPY">1000000000000</jppfs_cor:NetAssets>
            <jppfs_cor:NetAssets contextRef="CurrentYearInstant_NonConsolidatedMember"
                unitRef="JPY">800000000000</jppfs_cor:NetAssets>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            let comp = result.components.first { $0.label == "短期借入金" }
            #expect(comp?.current == 5_923_000_000)
        }
    }

    // MARK: - 銀行（預金は有利子負債に含めない）

    @Test func testBankExcludesDepositsAndNegotiableCDs() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:DepositsLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">900000000000</jppfs_cor:DepositsLiabilitiesBNK>
            <jppfs_cor:NegotiableCertificatesOfDepositLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">50000000000</jppfs_cor:NegotiableCertificatesOfDepositLiabilitiesBNK>
            <jppfs_cor:BorrowedMoneyLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">30000000000</jppfs_cor:BorrowedMoneyLiabilitiesBNK>
            <jppfs_cor:BondsPayable contextRef="CurrentYearInstant"
                unitRef="JPY">20000000000</jppfs_cor:BondsPayable>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method.hasPrefix("bank_components"))
            #expect(result.total == 50_000_000_000)
            #expect(!result.components.contains { $0.label.contains("預金") })
        }
    }

    /// HSホールディングス 8699 S100YJQ6 型: 預金（銀行判定）に加えて一般事業会社の借入金タグ。
    /// 預金は入れず、短期借入金 13 + 1年内返済予定の長期借入金 253 + 長期借入金 1,960 = 2,226。
    @Test func testBankHoldingCountsOrdinaryBorrowingTags() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:DepositsLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">9475000000</jppfs_cor:DepositsLiabilitiesBNK>
            <jppfs_cor:DepositsLiabilitiesBNK contextRef="Prior1YearInstant"
                unitRef="JPY">10241000000</jppfs_cor:DepositsLiabilitiesBNK>
            <jppfs_cor:ShortTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">13000000</jppfs_cor:ShortTermLoansPayable>
            <jppfs_cor:CurrentPortionOfLongTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">253000000</jppfs_cor:CurrentPortionOfLongTermLoansPayable>
            <jppfs_cor:CurrentPortionOfLongTermLoansPayable contextRef="Prior1YearInstant"
                unitRef="JPY">79000000</jppfs_cor:CurrentPortionOfLongTermLoansPayable>
            <jppfs_cor:LongTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">1960000000</jppfs_cor:LongTermLoansPayable>
            <jppfs_cor:LongTermLoansPayable contextRef="Prior1YearInstant"
                unitRef="JPY">1235000000</jppfs_cor:LongTermLoansPayable>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method.hasPrefix("bank_components"))
            #expect(result.total == 2_226_000_000)
            #expect(result.priorTotal == 1_314_000_000)
            #expect(!result.components.contains { $0.label.contains("預金") })
        }
    }

    /// 銀行の社債（BondsPayable）は一般事業会社のタグと共通。1回だけ数える。
    @Test func testBankBondsPayableCountedOnce() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:DepositsLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">900000000000</jppfs_cor:DepositsLiabilitiesBNK>
            <jppfs_cor:BorrowedMoneyLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">30000000000</jppfs_cor:BorrowedMoneyLiabilitiesBNK>
            <jppfs_cor:BondsPayable contextRef="CurrentYearInstant"
                unitRef="JPY">20000000000</jppfs_cor:BondsPayable>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(extract(in: dir).total == 50_000_000_000)
        }
    }

    @Test func testBankWithDepositsOnlyIsZeroDebt() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:DepositsLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">900000000000</jppfs_cor:DepositsLiabilitiesBNK>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method.hasPrefix("bank_components"))
            #expect(result.total == 0)
            #expect(result.components.isEmpty)
        }
    }

    /// 宮崎太陽銀行 S100YG72 型: 借入金等明細表は「該当事項はありません」。リース注記は借手側が文章だけで、
    /// 表は貸手側（リース料債権部分の金額・回収予定額）だけ。貸手の表をリース債務として読まない → 0。
    @Test func testBankLeaseFallbackIgnoresLessorSideLeaseNote() {
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let header = tr(["", "前連結会計年度", "当連結会計年度"])
        let html = "&lt;p&gt;（借手側）&lt;/p&gt;&lt;p&gt;リース資産の内容 車両であります。&lt;/p&gt;"
            + "&lt;p&gt;（貸手側）&lt;/p&gt;&lt;table&gt;" + header
            + tr(["リース料債権部分の金額", "5,894", "5,592"])
            + tr(["見積残存価額部分の金額", "1", "2"])
            + tr(["受取利息相当額", "557", "530"]) + "&lt;/table&gt;"
            + "&lt;p&gt;リース料債権部分の金額の回収予定額&lt;/p&gt;&lt;table&gt;" + header
            + tr(["１年以内", "1,870", "1,867"]) + tr(["１年超２年以内", "1,553", "1,504"])
            + tr(["合計", "5,894", "5,592"]) + "&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:DepositsLiabilitiesBNK contextRef="CurrentYearInstant"
                unitRef="JPY">774727000000</jppfs_cor:DepositsLiabilitiesBNK>
            <jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock
                contextRef="CurrentYearDuration">\(html)</jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock>
            <jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock
                contextRef="CurrentYearDuration">&lt;p&gt;該当事項はありません。&lt;/p&gt;</jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(BorrowingsSchedule.extractRows(xbrlDir: dir) == nil)
            let result = extract(in: dir)
            #expect(result.total == 0)
            #expect(!result.components.contains { $0.label.contains("リース") })
        }
    }

    /// 借手側のオペレーティング・リース未経過リース料は off-balance の契約義務。借入金等明細表が
    /// 空でも有利子負債にしない。見出しキーワードだけでは足りず、Statement に有利子負債が
    /// 無いときの置換も止める（ファイナンス・リース風の「未経過リース料」表でも発明しない）。
    @Test func testOperatingLeaseUnexpiredPaymentsAreNotInterestBearingDebt() {
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let header = tr(["", "前連結会計年度", "当連結会計年度"])
        let operating = "&lt;p&gt;２．オペレーティング・リース取引&lt;/p&gt;"
            + "&lt;p&gt;オペレーティング・リース取引のうち解約不能のものに係る未経過リース料&lt;/p&gt;"
            + "&lt;p&gt;（単位：千円）&lt;/p&gt;&lt;table&gt;" + header
            + tr(["１年内", "261,789", "357,616"])
            + tr(["１年超", "1,228,396", "4,184,064"])
            + tr(["合計", "1,490,185", "4,541,681"]) + "&lt;/table&gt;"
        let operatingOnly = XBRLTestSupport.makeXbrlInstant("""
            <jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock
                contextRef="CurrentYearDuration">\(operating)</jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock>
            <jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock
                contextRef="CurrentYearDuration">&lt;p&gt;該当事項はありません。&lt;/p&gt;</jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(operatingOnly) { dir in
            #expect(BorrowingsSchedule.extractRows(xbrlDir: dir) == nil)
            let result = extract(in: dir)
            #expect(result.total != 4_541_681_000)
            #expect(result.priorTotal != 1_490_185_000)
            #expect(result.method != "borrowings_schedule")
            #expect(!IBDExtractor.statementHasInterestBearingDebtItems(xbrlDir: dir))
        }

        // Statement が空なら、見出しに「オペレーティング」が無いファイナンス・リース風の表でも
        // 有利子負債を発明しない（キーワード除外だけの修正では残る穴）。
        let financeOnlyNoStatement = "&lt;p&gt;１．ファイナンス・リース取引&lt;/p&gt;"
            + "&lt;p&gt;未経過リース料期末残高相当額&lt;/p&gt;&lt;table&gt;" + header
            + tr(["１年内", "100", "120"]) + tr(["１年超", "300", "280"])
            + tr(["合計", "400", "400"]) + "&lt;/table&gt;"
        let financeXml = XBRLTestSupport.makeXbrlInstant("""
            <jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock
                contextRef="CurrentYearDuration">\(financeOnlyNoStatement)</jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(financeXml) { dir in
            #expect(BorrowingsSchedule.extractRows(xbrlDir: dir) == nil)
            #expect(BorrowingsSchedule.extract(xbrlDir: dir, accountingStandard: "J-GAAP") == nil)
            let result = extract(in: dir)
            #expect(result.total != 400 * Financial.millionYen)
            #expect(result.method != "borrowings_schedule")
        }

        // Statement にリース債務があるときだけ注記を補充する。オペレーティング表は見出しで除外。
        // オペレーティングが先でも、見出しチェックが無いと未経過リース料を拾う。
        let financeTable = "&lt;p&gt;１．ファイナンス・リース取引&lt;/p&gt;"
            + "&lt;p&gt;未経過リース料期末残高相当額&lt;/p&gt;&lt;table&gt;" + header
            + tr(["１年内", "100", "120"]) + tr(["１年超", "300", "280"])
            + tr(["合計", "400", "400"]) + "&lt;/table&gt;"
        for html in [financeTable + operating, operating + financeTable] {
            let xml = XBRLTestSupport.makeXbrlInstant("""
                <jppfs_cor:LeaseObligationsCL contextRef="CurrentYearInstant"
                    unitRef="JPY">1</jppfs_cor:LeaseObligationsCL>
                <jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock
                    contextRef="CurrentYearDuration">\(html)</jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock>
            """)
            XBRLTestSupport.withXbrlDir(xml) { dir in
                let parsed = BorrowingsSchedule.extractRows(xbrlDir: dir)
                #expect(parsed?.totalCurrent == 400 * Financial.millionYen)
                #expect(parsed?.totalPrior == 400 * Financial.millionYen)
                #expect(parsed?.rows.contains { ($0.current ?? 0) > 1_000_000_000 } != true)
            }
        }
    }

    /// 借手側の表は従来どおり読む（貸手側の表が後ろにあっても）。Statement にリース債務がある
    /// 補充経路。無借金の置換には使わない。
    @Test func testLeaseOnlyNoteStillReadsLesseeTableBeforeLessorSection() {
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let header = tr(["", "前連結会計年度", "当連結会計年度"])
        let html = "&lt;p&gt;（借手側）未経過リース料&lt;/p&gt;&lt;table&gt;" + header
            + tr(["１年内", "100", "120"]) + tr(["１年超", "300", "280"]) + tr(["合計", "400", "400"])
            + "&lt;/table&gt;&lt;p&gt;（貸手側）&lt;/p&gt;&lt;table&gt;" + header
            + tr(["１年内", "9", "9"]) + tr(["合計", "9", "9"]) + "&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jppfs_cor:LeaseObligationsCL contextRef="CurrentYearInstant"
                unitRef="JPY">1</jppfs_cor:LeaseObligationsCL>
            <jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock
                contextRef="CurrentYearDuration">\(html)</jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let parsed = BorrowingsSchedule.extractRows(xbrlDir: dir)
            #expect(parsed?.totalCurrent == 400 * Financial.millionYen)
            let ibd = extract(in: dir)
            #expect(ibd.method == "field_parser")
            #expect(ibd.total == 1)
        }
    }

    /// IFRS 16 リース注記はオンバランス。BS に専用タグが無くても帳簿価額を有利子負債にする。
    @Test func testIfrsLeaseNoteWithoutStatementTagsIsInterestBearingDebt() {
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let html = "&lt;p&gt;前連結会計年度末（2024年12月31日）&lt;/p&gt;&lt;table&gt;"
            + tr(["", "帳簿価額"]) + tr(["リース負債", "10,897"]) + "&lt;/table&gt;"
            + "&lt;p&gt;当連結会計年度末（2025年12月31日）&lt;/p&gt;&lt;table&gt;"
            + tr(["", "帳簿価額"]) + tr(["リース負債", "25,711"]) + "&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsIFRSTextBlock
                contextRef="CurrentYearDuration">\(html)</jpcrp_cor:NotesLeasesConsolidatedFinancialStatementsIFRSTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(!IBDExtractor.statementHasInterestBearingDebtItems(xbrlDir: dir))
            let parsed = BorrowingsSchedule.extract(xbrlDir: dir, accountingStandard: "IFRS")
            #expect(parsed?.method == "borrowings_schedule")
            #expect(parsed?.total == 25_711 * Financial.millionYen)
            #expect(parsed?.priorTotal == 10_897 * Financial.millionYen)
            let rows = BorrowingsSchedule.extractRows(xbrlDir: dir)
            #expect(rows?.totalCurrent == 25_711 * Financial.millionYen)
        }
    }

    // MARK: - not_found

    @Test func testReturnsNotFoundWhenNoDebtTagsPresent() {
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jpcrp_cor:BusinessRisksTextBlock contextRef="CurrentYearInstant">
                テキストのみ
            </jpcrp_cor:BusinessRisksTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "not_found")
            #expect(result.total == nil)
        }
    }

    // MARK: - IFRSLease.extractLeaseLiabilities

    @Test func testLeasePatternAClAndNcl() {
        // パターンA: 流動（1年以内）と非流動（1年超）の両方がある場合
        let rows = "&lt;tr&gt;&lt;td&gt;支払期日が1年以内&lt;/td&gt;&lt;td&gt;4,500&lt;/td&gt;&lt;td&gt;5,000&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;支払期日が1年超&lt;/td&gt;&lt;td&gt;28,000&lt;/td&gt;&lt;td&gt;32,000&lt;/td&gt;&lt;/tr&gt;"
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 37_000 * Financial.millionYen)
            #expect(lease.prior == 32_500 * Financial.millionYen)
            let labels = lease.components.map(\.label)
            #expect(labels.contains("リース負債（流動）"))
            #expect(labels.contains("リース負債（非流動）"))
        }
    }

    @Test func testLeasePatternBBookValue() {
        // パターンC相当: 「帳簿価額」行のみある場合（満期バケットなし）
        let rows = "&lt;tr&gt;&lt;td&gt;帳簿価額&lt;/td&gt;&lt;td&gt;28,500&lt;/td&gt;&lt;td&gt;32,539&lt;/td&gt;&lt;/tr&gt;"
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 32_539 * Financial.millionYen)
            #expect(lease.prior == 28_500 * Financial.millionYen)
            #expect(lease.components.count == 1)
            #expect(lease.components.first?.label == "リース負債")
            #expect(lease.maturityBuckets.isEmpty)
        }
    }

    @Test func testLeasePatternCMaturityBucketsIgnoresLessorTable() {
        // 借手表（帳簿価額＋契約上CF＋満期）と貸手表（正味投資＋１年以内）が同居しても借手側を取る
        let lessee =
            "&lt;tr&gt;&lt;td&gt;帳簿価額&lt;/td&gt;&lt;td&gt;41,738&lt;/td&gt;&lt;td&gt;32,539&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;契約上のキャッシュ・フロー&lt;/td&gt;&lt;td&gt;55,874&lt;/td&gt;&lt;td&gt;39,940&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;１年以内&lt;/td&gt;&lt;td&gt;12,787&lt;/td&gt;&lt;td&gt;11,190&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;１年超２年以内&lt;/td&gt;&lt;td&gt;6,938&lt;/td&gt;&lt;td&gt;5,184&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;５年超&lt;/td&gt;&lt;td&gt;28,838&lt;/td&gt;&lt;td&gt;17,390&lt;/td&gt;&lt;/tr&gt;"
        let lessor =
            "&lt;tr&gt;&lt;td&gt;１年以内&lt;/td&gt;&lt;td&gt;1,636&lt;/td&gt;&lt;td&gt;1,635&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;正味リース投資未回収額&lt;/td&gt;&lt;td&gt;5,125&lt;/td&gt;&lt;td&gt;5,397&lt;/td&gt;&lt;/tr&gt;"
        let leaseHtml =
            "&lt;table&gt;" + lessee + "&lt;/table&gt;&lt;table&gt;" + lessor + "&lt;/table&gt;"
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: leaseHtml)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 32_539 * Financial.millionYen)
            #expect(lease.components.count == 1)
            #expect(lease.maturityBuckets.count == 4)
            #expect(lease.maturityBuckets[0].label == "契約上のキャッシュ・フロー")
            #expect(lease.maturityBuckets[0].current == 39_940 * Financial.millionYen)
            #expect(lease.maturityBuckets[1].label == "１年以内")
            #expect(lease.maturityBuckets[1].current == 11_190 * Financial.millionYen)
            #expect(lease.maturityBuckets[2].current == 5_184 * Financial.millionYen)
            #expect(lease.maturityBuckets[3].current == 17_390 * Financial.millionYen)
        }
    }

    @Test func testLeasePatternCKubotaInterestDeduction() {
        let lessee =
            "&lt;tr&gt;&lt;td&gt;１年以内&lt;/td&gt;&lt;td&gt;23,479&lt;/td&gt;&lt;td&gt;24,587&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;割引前のリース負債総額&lt;/td&gt;&lt;td&gt;66,436&lt;/td&gt;&lt;td&gt;87,669&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;控除：利息相当額&lt;/td&gt;&lt;td&gt;△1,711&lt;/td&gt;&lt;td&gt;△4,332&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;リース負債の現在価値&lt;/td&gt;&lt;td&gt;64,725&lt;/td&gt;&lt;td&gt;83,336&lt;/td&gt;&lt;/tr&gt;"
        let leaseHtml = "&lt;table&gt;" + lessee + "&lt;/table&gt;"
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: leaseHtml)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 83_336 * Financial.millionYen)
            let labels = lease.maturityBuckets.map(\.label)
            #expect(labels.contains("割引前のリース負債総額"))
            #expect(labels.contains("控除：利息相当額"))
            let interest = lease.maturityBuckets.first { $0.label == "控除：利息相当額" }
            #expect(interest?.current == -4_332 * Financial.millionYen)
        }
    }

    @Test func testLeaseNoMatchingRowsReturnsNil() {
        let rows = "&lt;tr&gt;&lt;td&gt;減価償却費&lt;/td&gt;&lt;td&gt;1,000&lt;/td&gt;&lt;td&gt;1,200&lt;/td&gt;&lt;/tr&gt;"
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == nil)
            #expect(lease.prior == nil)
            #expect(lease.components.isEmpty)
        }
    }

    @Test func testLeaseRecognisedAmountsTableWithNoteMarker() {
        // パターンF（楽天 S100XTNW 型）: 使用権資産の行＋「リース負債(注)２」1行。注記マーカーは無視する。
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let rows = tr(["", "前連結会計年度", "当連結会計年度"])
            + tr(["使用権資産", "", ""])
            + tr(["オフィスを原資産とするもの", "53,355", "77,171"])
            + tr(["その他を原資産とするもの", "274,130", "225,840"])
            + tr(["使用権資産合計(注)１", "327,485", "303,011"])
            + tr(["リース負債(注)２", "352,856", "361,443"])
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 361_443 * Financial.millionYen)
            #expect(lease.prior == 352_856 * Financial.millionYen)
            #expect(lease.components.map(\.label) == ["リース負債"])
        }
    }

    @Test func testLeaseRecognisedAmountsTableNegativeSignedLiability() {
        // パターンF（LIFULL S100X8TY 型）: リース負債を △ 付きで載せる。残高は絶対値。
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let rows = tr(["", "前連結会計年度", "当連結会計年度"])
            + tr(["使用権資産", "", ""])
            + tr(["オフィスを原資産とするもの", "1,572", "778"])
            + tr(["使用権資産合計", "1,654", "789"])
            + tr(["リース負債", "△1,713", "△829"])
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 829 * Financial.millionYen)
            #expect(lease.prior == 1_713 * Financial.millionYen)
        }
    }

    @Test func testLeaseRecognisedAmountsTableRejectsTwoLeaseRows() {
        // リース負債の行が2つ以上なら読まない（どちらが残高か決められない）。
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let rows = tr(["使用権資産", "260,622", "270,880"])
            + tr(["リース負債", "352,856", "361,443"])
            + tr(["リース負債（注）３", "1,000", "2,000"])
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == nil)
        }
    }

    @Test func testLeaseSplitMaturityTablesBookValueColumn() {
        // パターンG（S100XSDT 型）: 前期・当期の満期表を分け、列「帳簿価額」に残高。
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let header = tr(["", "帳簿価額", "１年以内", "１年超２年以内", "５年超"])
        let html = "&lt;table&gt;" + header + tr(["リース負債", "5,278", "1,302", "1,236", "1,651"]) + "&lt;/table&gt;"
            + "&lt;table&gt;" + header + tr(["リース負債", "4,653", "1,289", "682", "1,679"]) + "&lt;/table&gt;"
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: html)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 4_653 * Financial.millionYen)
            #expect(lease.prior == 5_278 * Financial.millionYen)
        }
    }

    @Test func testLeaseSplitMaturityPeriodRowsBookBalanceColumn() {
        // パターンG（S100YA84 型）: 1表の中を期間行で区切り、列「帳簿残高」に残高。
        func tr(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let rows = tr(["", "帳簿残高", "契約上のキャッシュ・フロー", "１年以内", "１年超"])
            + tr(["", "百万円", "百万円", "百万円", "百万円"])
            + tr(["前連結会計年度末（2025年３月31日）", "", "", "", ""])
            + tr(["リース負債", "584", "586", "586", "－"])
            + tr(["当連結会計年度末（2026年３月31日）", "", "", "", ""])
            + tr(["リース負債", "4,511", "4,542", "3,608", "932"])
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == 4_511 * Financial.millionYen)
            #expect(lease.prior == 584 * Financial.millionYen)
        }
    }

    @Test func testCleanedLeaseLabelStripsNoteMarkers() {
        #expect(IFRSLease.cleanedLeaseLabel("リース負債(注)２") == "リース負債")
        #expect(IFRSLease.cleanedLeaseLabel("リース負債（注３）") == "リース負債")
        #expect(IFRSLease.cleanedLeaseLabel("リース負債※１") == "リース負債")
        #expect(IFRSLease.cleanedLeaseLabel("支払期日が1年以内") == "支払期日が1年以内")
        #expect(IFRSLease.cleanedLeaseLabel("リース負債（流動）") == "リース負債（流動）")
    }

    @Test func testLeaseNoTextblockReturnsNil() {
        let xml = XBRLTestSupport.makeXbrlInstant(ifrsBorrowingsXml)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let (fs, _) = XBRLTestSupport.instantFieldSet(in: dir)
            let lease = IFRSLease.extractLeaseLiabilities(fieldSet: fs, xbrlDir: dir)
            #expect(lease.current == nil)
            #expect(lease.prior == nil)
            #expect(lease.components.isEmpty)
        }
    }

    // MARK: - リース負債の IBD 加算

    @Test func testLeaseAddedToIfrsIbd() {
        // IFRSで借入金タグ + リース注記が両方ある場合、リース負債が加算される
        let rows = "&lt;tr&gt;&lt;td&gt;支払期日が1年以内&lt;/td&gt;&lt;td&gt;4,000&lt;/td&gt;&lt;td&gt;5,000&lt;/td&gt;&lt;/tr&gt;"
            + "&lt;tr&gt;&lt;td&gt;支払期日が1年超&lt;/td&gt;&lt;td&gt;28,000&lt;/td&gt;&lt;td&gt;32,000&lt;/td&gt;&lt;/tr&gt;"
        let xml = makeXbrlWithLeaseTextblock(ifrsBorrowingsXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            // 借入金合計: 5923+204412+211795 = 422130 百万円、リース負債: 5000+32000 = 37000 百万円
            #expect(result.method.contains("lease_textblock"))
            #expect(result.total == (422_130 + 37_000) * Financial.millionYen)
            let labels = result.components.map(\.label)
            #expect(labels.contains("リース負債（流動）"))
            #expect(labels.contains("リース負債（非流動）"))
        }
    }

    // MARK: - 借入金等明細表フォールバック（連結附属明細表）

    /// 借入金等明細表 TextBlock を含む XBRL を生成する。
    /// 列構成: 区分 | 当期首残高 | 当期末残高 | 平均利率 | 返済期限
    private func makeXbrlWithBorrowingsSchedule(_ scheduleRows: String, baseElementsXml: String = "") -> String {
        let html = "&lt;table&gt;\(scheduleRows)&lt;/table&gt;"
        return XBRLTestSupport.makeXbrlInstant(baseElementsXml + """

            <jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock
                contextRef="CurrentYearDuration">\(html)</jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock>
        """)
    }

    private func scheduleRow(_ label: String, _ opening: String, _ closing: String,
                             rate: String = "－", due: String = "－") -> String {
        "&lt;tr&gt;&lt;td&gt;\(label)&lt;/td&gt;&lt;td&gt;\(opening)&lt;/td&gt;&lt;td&gt;\(closing)&lt;/td&gt;"
            + "&lt;td&gt;\(rate)&lt;/td&gt;&lt;td&gt;\(due)&lt;/td&gt;&lt;/tr&gt;"
    }

    @Test func testBorrowingsScheduleLeaseOnly() {
        // 東京エレクトロン型: 連結BSに有利子負債タグが無く、リース債務のみ明細表に記載。
        // 当期末残高（3列目）を当期、当期首残高（2列目）を前期として読む。平均利率列は無視する。
        let rows = scheduleRow("短期借入金", "－", "－")
            + scheduleRow("1年以内に返済予定のリース債務", "3,715", "8,347", rate: "3.9")
            + scheduleRow("リース債務(1年以内に返済予定のものを除く。)", "17,684", "29,995", rate: "3.9", due: "2027年～2041年")
            + scheduleRow("その他有利子負債", "－", "－")
            + scheduleRow("合計", "21,400", "38,342")
        let xml = makeXbrlWithBorrowingsSchedule(rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "borrowings_schedule")
            #expect(result.total == 38_342 * Financial.millionYen)
            #expect(result.priorTotal == 21_400 * Financial.millionYen)
            let labels = result.components.map(\.label)
            #expect(labels.contains("リース負債（流動）"))
            #expect(labels.contains("リース負債（非流動）"))
            let cl = result.components.first { $0.label == "リース負債（流動）" }
            #expect(cl?.current == 8_347 * Financial.millionYen)
            #expect(cl?.prior == 3_715 * Financial.millionYen)
        }
    }

    /// 東京ガス S100YH8W 型: ラベルセルは見出し「その他有利子負債」と内訳の2つの `<p>`、値セルは `<p>` 1つ。
    /// 値は下揃えで内訳に付け、見出しの行は出さない。
    @Test func testBorrowingsScheduleVerticalStackBottomAlignsSingleValue() throws {
        func p(_ text: String) -> String { "&lt;p&gt;\(text)&lt;/p&gt;" }
        let stacked = "&lt;tr&gt;&lt;td&gt;" + p("その他有利子負債") + p("コマーシャル・ペーパー（１年以内返済予定）")
            + "&lt;/td&gt;&lt;td&gt;" + p("10,000") + "&lt;/td&gt;&lt;td&gt;" + p("50,000")
            + "&lt;/td&gt;&lt;td&gt;" + p("－") + "&lt;/td&gt;&lt;td&gt;" + p("－") + "&lt;/td&gt;&lt;/tr&gt;"
        let rows = scheduleRow("短期借入金", "1,000", "2,000", rate: "0.5")
            + stacked
            + scheduleRow("合計", "11,000", "52,000")
        let xml = makeXbrlWithBorrowingsSchedule(rows)
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let parsed = try #require(BorrowingsSchedule.extractRows(xbrlDir: dir))
            #expect(parsed.rows.map { $0.sourceLabel ?? $0.label }
                == ["短期借入金", "コマーシャル・ペーパー（１年以内返済予定）"])
            let cp = parsed.rows.last
            #expect(cp?.current == 50_000 * Financial.millionYen)
            #expect(cp?.prior == 10_000 * Financial.millionYen)
        }
    }

    @Test func testBorrowingsScheduleExcludesMaturityTable() {
        // 本体明細表（合計を含む）の後に続く「返済予定額」別表をリース債務総額に混入させない。
        let mainRows = scheduleRow("リース債務", "17,684", "29,995", rate: "3.9")
            + scheduleRow("合計", "17,684", "29,995")
        let maturityRows = scheduleRow("リース債務", "7,823", "6,328")
        let html = "&lt;table&gt;\(mainRows)&lt;/table&gt;&lt;table&gt;\(maturityRows)&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlInstant("""
            <jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock
                contextRef="CurrentYearDuration">\(html)</jpcrp_cor:AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "borrowings_schedule")
            #expect(result.total == 29_995 * Financial.millionYen)
        }
    }

    @Test func testBorrowingsScheduleLeaseAddedWhenTagsResolveWithoutLease() {
        // 連結借入金タグが解決できても、BS にリース科目が無ければ明細表のリース行だけ足す（オークマ型）。
        let rows = scheduleRow("リース債務", "1,000", "2,000") + scheduleRow("合計", "1,000", "2,000")
        let xml = makeXbrlWithBorrowingsSchedule(rows, baseElementsXml: """
            <jppfs_cor:ShortTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">10000000000</jppfs_cor:ShortTermLoansPayable>
        """)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(result.method == "field_parser+lease_notes")
            #expect(result.total == 10_000_000_000 + 2_000 * Financial.millionYen)
            #expect(result.components.contains { $0.label.contains("リース") })
        }
    }

    @Test func testJgaapIfrsLeaseTextblockNotAdded() {
        // J-GAAP では IFRS リース TextBlock 経路は使わない（明細表のリース行とは別）
        let rows = "&lt;tr&gt;&lt;td&gt;支払期日が1年以内&lt;/td&gt;&lt;td&gt;4,000&lt;/td&gt;&lt;td&gt;5,000&lt;/td&gt;&lt;/tr&gt;"
        let jgaapXml = """
            <jppfs_cor:ShortTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">10000000000</jppfs_cor:ShortTermLoansPayable>
            <jppfs_cor:LongTermLoansPayable contextRef="CurrentYearInstant"
                unitRef="JPY">50000000000</jppfs_cor:LongTermLoansPayable>
        """
        let xml = makeXbrlWithLeaseTextblock(jgaapXml, leaseHtmlRows: rows)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = extract(in: dir)
            #expect(!(result.method.contains("lease_textblock")))
            #expect(result.total == 60_000_000_000)
        }
    }

    /// 日東電工 6988 / S100YCAR: 当期借入金が `xsi:nil`（開示 0）で prior だけ残ると
    /// resolveIBD が tag あり・current nil になり ROIC が欠測する。statement の 0 で上書きする。
    @Test func overlayStatementZeroCurrentYieldsZeroIBD() {
        var fs: FieldSet = [
            "BondsAndBorrowingsCLIFRS": FieldValue(current: nil, prior: 455_000_000)
        ]
        let before = IBDExtractor.extract(fieldSet: fs, accountingStandard: "IFRS", xbrlDir: nil)
        #expect(before.total == nil)
        #expect(before.priorTotal == 455_000_000)

        IBDExtractor.overlayStatementCurrentValues(&fs, lines: [
            StatementLineItem(
                tag: "BondsAndBorrowingsCLIFRS", label: "借入金", value: 0, unit: "JPY", order: 28)
        ])
        let after = IBDExtractor.extract(fieldSet: fs, accountingStandard: "IFRS", xbrlDir: nil)
        #expect(after.total == 0)
        #expect(after.priorTotal == 455_000_000)
        #expect(after.method == "field_parser")
    }
}
