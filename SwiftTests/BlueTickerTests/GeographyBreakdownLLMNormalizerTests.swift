// GeographyBreakdownLLMNormalizer の決定的後処理（うち内数の二重計上除去）を検証する。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite("GeographyBreakdownLLMNormalizer")
struct GeographyBreakdownLLMNormalizerTests {

    @Test("親地域とうち内数は親を segment、内数を subtotal 明細にする")
    func keepsOfWhichSubsetAsSubtotalDetails() throws {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 254_181, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: 37_897, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "米国", amount: 37_220, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "欧州", amount: 38_201, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: 21_084, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "合計", amount: 351_363, share: nil, profit: nil, rowKind: "subtotal"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.keepOfWhichSubsetAsSubtotals(rows)
        let labels = filtered.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(labels == ["日本", "北米", "欧州", "その他"])
        let us = try #require(filtered.first { $0.category == "米国" })
        #expect(us.rowKind == "subtotal")
        #expect(us.categoryGroup == "北米")
        #expect(us.amount == 37_220)
        #expect(filtered.contains { $0.rowKind == "subtotal" && $0.labelRaw == "合計" })
    }

    // 6363 S100TQTO(FY2024/3, 原本 page=0, field=RevenuesFromExternalCustomersInformationForEachRegionTextBlock)
    @Test("2段見出しの「その他/エジプト」列は親「その他」の内数にする")
    func slashChildOfOtherColumnBecomesSubtotal() throws {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 31_065, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア", amount: 13_411, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "中東", amount: 10_822, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: 25_803, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他/エジプト", amount: 17_438, share: nil, profit: nil, rowKind: "segment"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.keepOfWhichSubsetAsSubtotals(rows)
        #expect(filtered.filter { $0.rowKind == "segment" }.map(\.labelRaw)
            == ["日本", "アジア", "中東", "その他"])
        let egypt = try #require(filtered.first { $0.category == "エジプト" })
        #expect(egypt.categoryGroup == "その他")
    }

    @Test("うちラベルは比率が低くても内数 subtotal にする")
    func keepsUchiLabeledChildAsSubtotalEvenWhenRatioIsLow() throws {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 38_840, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア", amount: 14_246, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "うち中国", amount: 8_900, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: 6_391, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "合計", amount: 59_479, share: nil, profit: nil, rowKind: "subtotal"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.keepOfWhichSubsetAsSubtotals(rows)
        let labels = filtered.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(labels == ["日本", "アジア", "その他"])
        let china = try #require(filtered.first { $0.category == "中国" })
        #expect(china.rowKind == "subtotal")
        #expect(china.categoryGroup == "アジア")
    }

    @Test("北米のうち米国（高比率）だけ subtotal にし、並列の中国はそのまま残す")
    func demotesOnlyHighRatioAmericasSubset() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 84_769, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: 322_540, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "米国", amount: 320_659, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: 45_985, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "中国", amount: 19_341, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "合計", amount: 453_294, share: nil, profit: nil, rowKind: "subtotal"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.keepOfWhichSubsetAsSubtotals(rows)
        let labels = Set(filtered.filter { $0.rowKind == "segment" }.map(\.labelRaw))
        #expect(labels == ["日本", "北米", "その他", "中国"])
        #expect(filtered.contains { $0.category == "米国" && $0.categoryGroup == "北米" })
    }

    @Test("アジア他と中国が並列のときは中国を落とさない（テルモ型）")
    func keepsChinaBesideAsiaOther() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "米州", amount: 443_405, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "日本", amount: 222_603, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "欧州", amount: 242_655, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "中国", amount: 91_309, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア他", amount: 131_902, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "合計", amount: 1_131_877, share: nil, profit: nil, rowKind: "subtotal"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.dropOfWhichSubsetSegments(rows)
        let labels = filtered.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(labels == ["米州", "日本", "欧州", "中国", "アジア他"])
    }

    @Test("親子関係が無い地域行はそのまま残す")
    func keepsIndependentRegions() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 500, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: 200, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "欧州", amount: 300, share: nil, profit: nil, rowKind: "segment"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.dropOfWhichSubsetSegments(rows)
        #expect(filtered.map(\.labelRaw) == ["日本", "北米", "欧州"])
    }

    @Test("その他欧州はドイツの親大陸ではない")
    func otherEuropeIsNotParentOfGermany() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 76_547, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "チェコ", amount: 7_012, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "ドイツ", amount: 6_836, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他欧州", amount: 7_716, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア", amount: 10_340, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: 5_481, share: nil, profit: nil, rowKind: "segment"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.keepOfWhichSubsetAsSubtotals(rows)
        let labels = filtered.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(labels == ["日本", "チェコ", "ドイツ", "その他欧州", "アジア", "その他"])
        #expect(!filtered.contains { $0.category == "ドイツ" && $0.rowKind == "subtotal" })
    }

    @Test("細目があるとき親の海外行を落とす")
    func dropsCoarseOverseasWhenAsiaExists() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 1_000, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア", amount: 2_000, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: 1_500, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: 500, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "海外", amount: 4_000, share: nil, profit: nil, rowKind: "segment"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.dropCoarseOverseasWhenFinerRegionsExist(rows)
        #expect(filtered.map(\.labelRaw) == ["日本", "アジア", "北米", "その他"])
    }

    @Test("日本/海外の2区分では海外を残す")
    func keepsOverseasWhenItIsTheOnlyForeignBucket() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 1_000, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "海外", amount: 800, share: nil, profit: nil, rowKind: "segment"),
        ]
        let filtered = GeographyBreakdownLLMNormalizer.dropCoarseOverseasWhenFinerRegionsExist(rows)
        #expect(filtered.map(\.labelRaw) == ["日本", "海外"])
    }

    private static func normalizeHTML(
        _ html: String, sales: Double, heading: String = "地域ごとの情報",
        salesLabel: String? = nil
    ) async -> BreakdownSnapshot? {
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: heading)
        if !tables.isEmpty { tables[0].period = "当期" }
        let (snapshot, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: sales,
            decider: FakeRevenueTableColumnDecider(),
            fiscalYearEnd: "2026-03-31",
            docID: "S-geo-unit",
            salesLabel: salesLabel)
        return snapshot
    }

    @Test("うち二重計上でも分母一致なら needs_review にならない")
    func normalizeDropsOfWhichBeforeDenominatorCheck() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>254,181</td></tr>
              <tr><td>北米</td><td>37,897</td></tr>
              <tr><td>米国</td><td>37,220</td></tr>
              <tr><td>欧州</td><td>38,201</td></tr>
              <tr><td>その他</td><td>21,084</td></tr>
              <tr><td>合計</td><td>351,363</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(html, sales: 351_363 * Financial.millionYen))
        #expect(snap.needsReview == false)
        #expect(!snap.warnings.contains("llm_row_sum_mismatch"))
        let labels = snap.rows.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(labels == ["日本", "北米", "欧州", "その他"])
    }

    @Test("地域注記合計が IS 売上の 95–105% を外れるときは既存の llm_row_sum_mismatch")
    func alignsDenominatorToGeographyTableSubtotal() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>484,060</td></tr>
              <tr><td>インド</td><td>56,056</td></tr>
              <tr><td>その他</td><td>6,154</td></tr>
              <tr><td>合計</td><td>546,271</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(html, sales: 472_770 * Financial.millionYen))
        #expect(snap.needsReview == true)
        #expect(snap.warnings.contains("llm_row_sum_mismatch"))
        #expect(snap.denominatorTag == "llm_table_subtotal")
        #expect(abs(snap.denominator - 546_271.0 * Financial.millionYen) < 1)
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(snap.warnings))
    }

    @Test("ドル建ての千米ドル表は換算し、国名だけでも地域の表と読む（6269）")
    func scalesUsdCaptionAndAcceptsCountryNames() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：千米ドル）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>ブラジル</td><td>2,537,789</td></tr>
              <tr><td>ガイアナ</td><td>1,187,953</td></tr>
              <tr><td>コートジボワール</td><td>355,722</td></tr>
              <tr><td>セネガル</td><td>186,708</td></tr>
              <tr><td>その他</td><td>313,058</td></tr>
              <tr><td>合計</td><td>4,581,232</td></tr>
            </table>
            """
        let snap = try #require(await Self.normalizeHTML(html, sales: 4_581_232_000))
        #expect(snap.needsReview == false)
        #expect(!snap.warnings.contains("llm_unit_unresolved"))
        #expect(!snap.warnings.contains("geography_label_mismatch"))
        #expect(snap.rows.first { $0.labelRaw == "ブラジル" }?.amount == 2_537_789_000)
    }

    @Test("辞書の国名だけを地域の表の手がかりにする")
    func dictionaryCountryNames() {
        #expect(GeographyBreakdownLLMNormalizer.isDictionaryCountryName("ガイアナ"))
        #expect(!GeographyBreakdownLLMNormalizer.isDictionaryCountryName("米"))
        #expect(!GeographyBreakdownLLMNormalizer.isDictionaryCountryName("その他"))
    }

    @Test("表内小計が無く IS 売上とも合わないときは needs_review のまま")
    func keepsNeedsReviewWhenNoMatchingSubtotal() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>400,000</td></tr>
              <tr><td>海外</td><td>100,000</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(html, sales: 1_000_000 * Financial.millionYen))
        #expect(snap.needsReview == true)
        #expect(snap.warnings.contains("llm_row_sum_mismatch"))
        #expect(snap.denominatorTag == "income_statement.sales")
    }

    @Test("内部小計を分母にしても公開行が売上を大きく下回れば needs_review")
    func coverageGuardNeedsReviewWhenInternalSubtotalHidesMissingRegions() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>日本</td><td>その他の地域</td><td>計</td></tr>
              <tr><td>外部顧客への売上高</td><td>1,844,286</td><td>624,984</td><td>10,430,269</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(html, sales: 10_430_269 * Financial.millionYen))
        #expect(snap.needsReview == true)
        #expect(snap.warnings.contains("llm_row_sum_mismatch"))
        #expect(snap.denominatorTag == "income_statement.sales")
        let labels = snap.rows.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(!labels.contains("北米"))
    }

    @Test("最終判定の correct はカバレッジハードガードを覆さない")
    func finalReviewDoesNotRecoverCoverageGuard() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>日本</td><td>その他の地域</td><td>計</td></tr>
              <tr><td>外部顧客への売上高</td><td>1,844,286</td><td>624,984</td><td>10,430,269</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let (snap, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: 10_430_269 * Financial.millionYen,
            decider: FakeRevenueTableColumnDecider(
                reviewSelected: GeographyBreakdownLLMNormalizer.reviewCorrect,
                reviewProbability: 0.99),
            fiscalYearEnd: "2026-02-28",
            docID: "S-coverage-guard")
        let snapshot = try #require(snap)
        #expect(snapshot.needsReview == true)
        #expect(snapshot.warnings.contains("llm_row_sum_mismatch"))
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(snapshot.warnings))
    }

    @Test("行合計が表の計と一致し IS 売上だけが離れるときは表の計を分母にしても 95–105% 外は NR")
    func prefersTableTotalWhenCloserThanIncomeStatementSales() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>2,244,356</td></tr>
              <tr><td>米国</td><td>4,127,795</td></tr>
              <tr><td>欧州</td><td>2,630,934</td></tr>
              <tr><td>中国</td><td>1,244,115</td></tr>
              <tr><td>アジア・太平洋地域</td><td>1,640,582</td></tr>
              <tr><td>その他地域</td><td>1,069,282</td></tr>
              <tr><td>計</td><td>12,957,064</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(html, sales: 12_034_917 * Financial.millionYen))
        #expect(snap.needsReview == true)
        #expect(snap.warnings.contains("llm_row_sum_mismatch"))
        #expect(snap.denominatorTag == "llm_table_subtotal")
        #expect(abs(snap.denominator - 12_957_064.0 * Financial.millionYen) < 1)
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(snap.warnings))
    }

    @Test("小さすぎる内部小計は総合計にせず、既存の llm_row_sum_mismatch で fail-closed")
    func coverageUsesIncomeStatementEvenWhenSubtotalDenomMatchesPublishedRows() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>1,844,286</td></tr>
              <tr><td>その他の地域</td><td>624,984</td></tr>
              <tr><td>小計</td><td>2,469,270</td></tr>
              <tr><td>計</td><td>10,430,269</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(html, sales: 10_430_269 * Financial.millionYen))
        #expect(snap.needsReview == true)
        #expect(snap.denominatorTag == "income_statement.sales")
        #expect(abs(snap.denominator - 10_430_269.0 * Financial.millionYen) < 1)
        #expect(snap.warnings.contains("llm_row_sum_mismatch"))
        #expect(!snap.warnings.contains("llm_denominator_from_internal_subtotal"))
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(snap.warnings))
    }

    @Test("カバー判定のアンカーは損益計算書売上、無ければ表の総合計")
    func coverageAnchorPrefersSalesThenGrandTotal() {
        let salesTable = RevenueTableCandidates.ParsedTable(
            tableIndex: 0, grid: [], headerRowCount: 0, columnHeaders: [:],
            precedingCaption: "売上高", unitCaption: nil, period: "当期",
            heading: "地域ごとの情報", items: [], totals: [], groups: [])
        let ordinaryTable = RevenueTableCandidates.ParsedTable(
            tableIndex: 0, grid: [], headerRowCount: 0, columnHeaders: [:],
            precedingCaption: "経常収益", unitCaption: nil, period: "当期",
            heading: "地域ごとの情報", items: [], totals: [], groups: [])
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: salesTable, consolidatedSales: 10, tableGrandTotal: 12) == 10)
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: salesTable, consolidatedSales: 0, tableGrandTotal: 12) == 12)
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: salesTable, consolidatedSales: 0, tableGrandTotal: nil) == nil)
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: ordinaryTable, consolidatedSales: 10, tableGrandTotal: 12) == 12)
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: ordinaryTable, consolidatedSales: 10, tableGrandTotal: nil) == nil)
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: salesTable, consolidatedSales: 10, tableGrandTotal: 12,
                salesLabel: "営業収益") == 12)
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: salesTable, consolidatedSales: 8_893_693, tableGrandTotal: 10_430_269,
                salesLabel: "売上高") == 8_893_693)
        #expect(
            GeographyBreakdownLLMNormalizer.coverageCheckAnchor(
                table: salesTable, consolidatedSales: 8_893_693, tableGrandTotal: 10_430_269,
                salesLabel: "営業収益") == 10_430_269)
    }

    @Test("PL が営業収益のときは表に売上高と書いてあっても表の総合計をアンカーにする")
    func operatingRevenueSalesLabelUsesTableGrandTotal() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>400,000</td></tr>
              <tr><td>アメリカ</td><td>200,000</td></tr>
              <tr><td>欧州</td><td>80,000</td></tr>
              <tr><td>アジア・オセアニア</td><td>40,427</td></tr>
              <tr><td>合計</td><td>720,427</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(
                html, sales: 1_467_983 * Financial.millionYen, salesLabel: "営業収益"))
        #expect(snap.needsReview == false)
        #expect(!snap.warnings.contains("llm_row_sum_mismatch"))
    }

    @Test("経常収益の地理表は表の総合計をアンカーにし、IS 経常収益との差では NR しない")
    func ordinaryRevenueTableUsesGrandTotalAnchor() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>経常収益</td></tr>
              <tr><td>日本</td><td>3,000,000</td></tr>
              <tr><td>米国</td><td>800,000</td></tr>
              <tr><td>その他</td><td>379,527</td></tr>
              <tr><td>合計</td><td>4,179,527</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(html, sales: 4_933_646 * Financial.millionYen))
        #expect(snap.needsReview == false)
        #expect(!snap.warnings.contains("llm_row_sum_mismatch"))
        #expect(snap.denominatorTag == "llm_table_subtotal")
    }

    // 8766 東京海上HD S100VZFR(25/03): 計 8,959,389 に調整額 △519,274 を足して合計 8,440,114（調整額が約6%）。
    @Test("横表の計・調整額・合計は調整額を reconciling 行にして分母整合に入れる")
    func horizontalTableKeepsAdjustmentColumnAsReconciling() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>(１)経常収益</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td>日本</td><td>米国</td><td>その他</td><td>計</td><td>調整額</td><td>合計</td></tr>
              <tr><td>4,352,037</td><td>2,994,890</td><td>1,612,460</td><td>8,959,389</td><td>△519,274</td><td>8,440,114</td></tr>
            </table>
            """
        let snap = try #require(
            await Self.normalizeHTML(
                html, sales: 8_440_114 * Financial.millionYen, salesLabel: "経常収益"))
        #expect(snap.needsReview == false)
        #expect(!snap.warnings.contains("llm_row_sum_mismatch"))
        #expect(snap.rows.filter { $0.rowKind == "segment" }.map(\.labelRaw) == ["日本", "米国", "その他"])
        let adj = try #require(snap.rows.first { $0.rowKind == "reconciling" })
        #expect(adj.labelRaw == "調整額")
        #expect(adj.amount == -519_274 * Financial.millionYen)
    }

    @Test("脚注マーカーをラベルから決定的に除去する")
    func stripsGeographyLabelFootnotes() {
        #expect(GeographyBreakdownLLMNormalizer.stripGeographyLabelFootnotes("米州（注）2") == "米州")
        #expect(GeographyBreakdownLLMNormalizer.stripGeographyLabelFootnotes("欧州他（注）3") == "欧州他")
        #expect(GeographyBreakdownLLMNormalizer.stripGeographyLabelFootnotes("アジア(注1)") == "アジア")
        #expect(GeographyBreakdownLLMNormalizer.stripGeographyLabelFootnotes("中国（注１）") == "中国")
        #expect(GeographyBreakdownLLMNormalizer.stripGeographyLabelFootnotes("その他※2") == "その他")
        #expect(GeographyBreakdownLLMNormalizer.stripGeographyLabelFootnotes("日本") == "日本")
        #expect(GeographyBreakdownLLMNormalizer.stripGeographyLabelFootnotes("米州（注記）") == "米州（注記）")
    }

    @Test("表の脚注付きラベルは正規化後に除去され audit.notes に残る")
    func normalizeStripsFootnotesAndRecordsAudit() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>395,472</td></tr>
              <tr><td>アメリカ</td><td>92,074</td></tr>
              <tr><td>米州（注）2</td><td>8,482</td></tr>
              <tr><td>欧州他（注）3</td><td>110,982</td></tr>
              <tr><td>中国</td><td>170,772</td></tr>
              <tr><td>アジア</td><td>95,409</td></tr>
              <tr><td>合計</td><td>873,191</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let (snapshot, audit) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: 873_190 * Financial.millionYen,
            decider: FakeRevenueTableColumnDecider(),
            fiscalYearEnd: "2026-03-31",
            docID: "S-teijin")
        let snap = try #require(snapshot)
        let a = try #require(audit)
        let labels = snap.rows.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(labels == ["日本", "アメリカ", "米州", "欧州他", "中国", "アジア"])
        #expect(a.jev != nil)
        #expect(!snap.needsReview)
    }

    /// 表の海外計と構成行が食い違うときは fail-closed。セルの桁コピー誤りは
    /// 出ないが、開示側の不一致は needs_review のまま。
    @Test("海外計と構成行が食い違うときは subtotal_mismatch で needs_review")
    func subtotalMismatchOnCopiedDigitMarksNeedsReview() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>売上高</td></tr>
              <tr><td>日本</td><td>29,122,646</td></tr>
              <tr><td>アジア</td><td>13,442,307</td></tr>
              <tr><td>北米</td><td>10,127,597</td></tr>
              <tr><td>欧州</td><td>2,143,634</td></tr>
              <tr><td>その他の地域</td><td>3,760,490</td></tr>
              <tr><td>海外合計</td><td>26,089,588</td></tr>
              <tr><td>連結売上高</td><td>55,212,234</td></tr>
            </table>
            """
        let sales = 55_212_234 * Financial.millionYen
        let snap = try #require(await Self.normalizeHTML(html, sales: sales))
        let segmentSum = snap.rows.filter { $0.rowKind == "segment" }.reduce(0.0) { $0 + $1.amount }
        #expect(segmentSum / sales > 0.90 && segmentSum / sales < 1.10)
        #expect(snap.needsReview == true)
        #expect(snap.warnings.contains(GeographyBreakdownLLMNormalizer.subtotalMismatchWarning))
        #expect(
            isPubliclyServableBreakdown(
                source: breakdownSourceGeographyLLM,
                needsReview: snap.needsReview,
                warnings: snap.warnings) == false)
        let other = try #require(snap.rows.first { $0.labelRaw.contains("その他") })
        #expect(other.amount == 3_760_490 * Financial.millionYen)
    }

    @Test("海外計と構成行が一致するときは subtotal_mismatch を立てない")
    func matchingOverseasSubtotalDoesNotFlag() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 29_122_646, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "アジア", amount: 13_442_307, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: 10_127_597, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "欧州", amount: 2_143_634, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他の地域", amount: 376_049, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "海外合計", amount: 26_089_588, share: nil, profit: nil, rowKind: "subtotal"),
            .init(labelRaw: "連結売上高", amount: 55_212_234, share: nil, profit: nil, rowKind: "subtotal"),
        ]
        #expect(GeographyBreakdownLLMNormalizer.extractedSubtotalsMismatch(rows) == false)
        var wrong = rows
        wrong[4] = .init(
            labelRaw: "その他の地域", amount: 3_760_490, share: nil, profit: nil, rowKind: "segment")
        #expect(GeographyBreakdownLLMNormalizer.extractedSubtotalsMismatch(wrong) == true)
    }

    @Test("うち内数 subtotal は親以下なら mismatch にしない")
    func ofWhichSubtotalDoesNotFlagRegularMismatch() {
        let rows: [BreakdownRow] = [
            .init(labelRaw: "日本", amount: 254_181, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "北米", amount: 37_897, share: nil, profit: nil, rowKind: "segment"),
            .init(
                labelRaw: "米国", amount: 37_220, share: nil, profit: nil, rowKind: "subtotal",
                categoryGroup: "北米", category: "米国"),
            .init(labelRaw: "欧州", amount: 38_201, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "その他", amount: 21_084, share: nil, profit: nil, rowKind: "segment"),
            .init(labelRaw: "合計", amount: 351_363, share: nil, profit: nil, rowKind: "subtotal"),
        ]
        #expect(GeographyBreakdownLLMNormalizer.extractedSubtotalsMismatch(rows) == false)
        var over = rows
        over[2] = .init(
            labelRaw: "米国", amount: 40_000, share: nil, profit: nil, rowKind: "subtotal",
            categoryGroup: "北米", category: "米国")
        #expect(GeographyBreakdownLLMNormalizer.extractedSubtotalsMismatch(over) == true)
    }

    @Test("日本（百万円）は単位見出しではなく地域名として残す")
    func japanWithYenUnitIsNotUnitCaption() {
        #expect(RevenueTableCandidates.isUnitCaptionHeader("（単位：百万円）"))
        #expect(!RevenueTableCandidates.isUnitCaptionHeader("日本（百万円）"))
        #expect(!RevenueTableCandidates.isUnitCaptionHeader("連結合計（百万円）"))
        #expect(RevenueTableCandidates.collapsedCell("日 本") == "日本")
        #expect(RevenueTableCandidates.isAggregateColumnHeader("合 計"))
        #expect(RevenueTableCandidates.isOfWhichColumnHeader("内、米国"))
        #expect(!RevenueTableCandidates.isOfWhichColumnHeader("北米（うち米国）"))
        #expect(!RevenueTableCandidates.isOfWhichColumnHeader("北米(うち、米国)"))
        #expect(RevenueTableCandidates.isOfWhichColumnHeader("（うち米国）"))
        #expect(RevenueTableCandidates.geographyParentBeforeOfWhichAnnotation("北米（うち米国）") == "北米")
        #expect(RevenueTableCandidates.parseAmount("(37,220)") == 37_220)
        #expect(RevenueTableCandidates.parseAmount("（37,220）") == 37_220)
        #expect(RevenueTableCandidates.parseAmount("(1)") == nil)
        #expect(RevenueTableCandidates.parseAmount("490,399(474,795)") == 490_399)
        #expect(RevenueTableCandidates.parseTrailingParentheticalAmount("490,399(474,795)") == 474_795)
        #expect(RevenueTableCandidates.parseAmount("7,960,998（7,624,333）") == 7_960_998)
        #expect(RevenueTableCandidates.parseTrailingParentheticalAmount("7,960,998（7,624,333）") == 7_624_333)
        #expect(RevenueTableCandidates.ofWhichChildDetailName("北米（うち米国）") == "米国")
        #expect(RevenueTableCandidates.ofWhichChildDetailName("（うち米国）") == "米国")
        #expect(RevenueTableCandidates.ofWhichChildDetailName("上記米州のうち米国") == "米国")
        #expect(RevenueTableCandidates.ofWhichImpliedParent("上記米州のうち米国") == "米州")
        #expect(RevenueTableCandidates.ofWhichChildDetailName("うち、アメリカ") == "アメリカ")
        #expect(RevenueTableCandidates.isAmountCell("(37,220)"))
    }

    @Test("その他はうち米国の後でも segment として残る")
    func otherResidualStaysAfterOfWhichUnitedStates() {
        let html = """
            <table>
              <tr><td></td><td>前連結会計年度</td><td>当連結会計年度</td></tr>
              <tr><td>日本</td><td>195,870</td><td>254,181</td></tr>
              <tr><td>北米</td><td>37,970</td><td>37,897</td></tr>
              <tr><td>(うち米国)</td><td>(37,182)</td><td>(37,220)</td></tr>
              <tr><td>欧州</td><td>33,692</td><td>38,201</td></tr>
              <tr><td>その他</td><td>17,368</td><td>21,084</td></tr>
              <tr><td>合計</td><td>284,900</td><td>351,363</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        let parsed = RevenueTableCandidates.parse(tables: tables)
        let table = parsed[0]
        let itemLabels = table.items.map(\.label)
        let totalLabels = table.totals.map(\.label)
        #expect(itemLabels.contains("その他"))
        #expect(totalLabels.contains("合計"))
        let (built, _) = RevenueTableCandidates.buildRows(
            table: table, column: 2, applyParallelDimension: false,
            keepOfWhichPartials: true)
        let builtLabels = built.map {
            RevenueTableCandidates.displayLabel(
                categoryGroup: $0.categoryGroup, category: $0.category)
        }
        #expect(builtLabels.contains("その他"))
        let dropped = GeographyBreakdownLLMNormalizer.dropNonGeographyMetricRows(built)
        let droppedLabels = dropped.map {
            RevenueTableCandidates.displayLabel(
                categoryGroup: $0.categoryGroup, category: $0.category)
        }
        #expect(droppedLabels.contains("その他"))
        var published: [BreakdownRow] = dropped.map { row in
            if row.rowKind == "subtotal", let category = row.category, !category.isEmpty {
                return BreakdownRow(
                    labelRaw: category, amount: row.amount, share: nil, profit: nil,
                    rowKind: "subtotal", categoryGroup: row.categoryGroup, category: category)
            }
            let label = GeographyBreakdownLLMNormalizer.geographyPublishedLabel(row)
            return BreakdownRow(
                labelRaw: label, amount: row.amount, share: nil, profit: nil,
                rowKind: row.rowKind)
        }
        published = GeographyBreakdownLLMNormalizer.keepOfWhichSubsetAsSubtotals(published)
        let publishedLabels = published.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(publishedLabels.contains("その他"))
        #expect(Set(publishedLabels) == Set(["日本", "北米", "欧州", "その他"]))
        #expect(published.contains { $0.category == "米国" && $0.categoryGroup == "北米" })
    }

    @Test("うち米国があっても正規化後にその他が残る")
    func otherResidualSurvivesNormalize() async throws {
        let html = """
            <p>当連結会計年度</p>
            <p>（単位：百万円）</p>
            <table>
              <tr><td></td><td>前連結会計年度</td><td>当連結会計年度</td></tr>
              <tr><td>日本</td><td>195,870</td><td>254,181</td></tr>
              <tr><td>北米</td><td>37,970</td><td>37,897</td></tr>
              <tr><td>(うち米国)</td><td>(37,182)</td><td>(37,220)</td></tr>
              <tr><td>欧州</td><td>33,692</td><td>38,201</td></tr>
              <tr><td>その他</td><td>17,368</td><td>21,084</td></tr>
              <tr><td>合計</td><td>284,900</td><td>351,363</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "当期" }
        let (snapshotOrNil, _) = await GeographyBreakdownLLMNormalizer.normalize(
            ExtractedBreakdown(method: "html_table", tables: tables, facts: []),
            consolidatedSales: 351_363 * Financial.millionYen,
            decider: FakeRevenueTableColumnDecider(),
            fiscalYearEnd: "2026-03-31",
            docID: "S100YJ25")
        let snapshot = try #require(snapshotOrNil)
        let labels = snapshot.rows.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        #expect(labels.contains("その他"))
        #expect(Set(labels) == Set(["日本", "北米", "欧州", "その他"]))
        #expect(snapshot.rows.contains {
            $0.rowKind == "subtotal" && $0.categoryGroup == "北米" && $0.category == "米国"
        })
    }

    @Test("キャプションの当連結会計年度で前期列を残さない")
    func captionCurrentDoesNotKeepPriorColumn() throws {
        let html = """
            <p>当連結会計年度より報告セグメントを変更しました。</p>
            <table>
              <tr>
                <td></td>
                <td>前連結会計年度（自 2024年１月１日 至 2024年12月31日）</td>
                <td>当連結会計年度（自 2025年１月１日 至 2025年12月31日）</td>
              </tr>
              <tr><td>日本</td><td>162,636</td><td>155,330</td></tr>
              <tr><td>合計</td><td>2,576,179</td><td>2,534,203</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        let parsed = RevenueTableCandidates.parse(tables: tables)
        let columns = RevenueTableCandidates.amountColumns(in: parsed)
        #expect(columns.count >= 2)
        let prior = try #require(columns.first { $0.header.contains("前連結会計年度") })
        let current = try #require(columns.first { $0.header.contains("当連結会計年度") })
        let table = try #require(parsed.first { $0.tableIndex == prior.tableIndex })
        #expect(RevenueTableColumnNormalizer.isPriorOnlyColumn(prior, table: table))
        #expect(!RevenueTableColumnNormalizer.isPriorOnlyColumn(current, table: table))
    }

    @Test("Prior stamp でも当期行がある地域列は prior-only にしない")
    func priorStampWithCurrentRowIsNotWholesalePriorOnly() throws {
        let html = """
            <table>
              <tr><td></td><td>日本</td><td>アジア</td><td>合計</td></tr>
              <tr><td>前連結会計年度(自2024年６月１日至2025年５月31日)</td><td>113,009</td><td>10,339</td><td>123,349</td></tr>
              <tr><td>当連結会計年度(自2025年６月１日至2026年５月31日)</td><td>121,492</td><td>13,715</td><td>135,207</td></tr>
            </table>
            """
        var tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        if !tables.isEmpty { tables[0].period = "前期" }
        let parsed = RevenueTableCandidates.parse(tables: tables)
        let table = try #require(parsed.first)
        #expect(RevenueTableCandidates.tableHasCurrentPeriodRow(table))
        let columns = RevenueTableCandidates.amountColumns(in: parsed)
        #expect(!columns.isEmpty)
        #expect(columns.allSatisfy {
            !RevenueTableColumnNormalizer.isPriorOnlyColumn($0, table: table)
        })
    }

    @Test func reviewRequestJSONAsksCorrectOrWrong() throws {
        let data = try #require(OpenRouterGeographyColumnDecider.reviewRequestJSON(
            model: "typesafe/jev-1.16",
            rows: [
                GeographyExtractionReviewRow(
                    label: "日本", amountMillionYen: 162_636, rowKind: "segment"),
                GeographyExtractionReviewRow(
                    label: "海外", amountMillionYen: 400, rowKind: "segment"),
            ],
            tableMarkdown: "| 日本 | 162,636 | 155,330 |",
            heading: "地域ごとの情報",
            caption: "当連結会計年度",
            warnings: [RevenueTableColumnNormalizer.warningLowConfidence],
            needsReview: true,
            periodColumns: [
                GeographyReviewPeriodColumn(
                    key: "t0_c1", header: "前連結会計年度", priorOnly: true,
                    amounts: ["日本": 162_636]),
                GeographyReviewPeriodColumn(
                    key: "t0_c2", header: "当連結会計年度", priorOnly: false,
                    amounts: ["日本": 155_330]),
            ],
            docID: "S-review-json",
            consolidatedSalesMillionYen: 163_036))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let questions = try #require(object["questions"] as? [String: Any])
        let review = try #require(
            questions[OpenRouterSegmentNoteDecider.reviewDecisionQuestion] as? [String: Any])
        let criteria = try #require(review["criteria"] as? [String: String])
        #expect(Set(criteria.keys) == Set(GeographyBreakdownLLMNormalizer.reviewOptions))
        #expect(criteria[GeographyBreakdownLLMNormalizer.reviewWrong]?.contains("前期") == true)
        let state = try #require(object["state"] as? [String: Any])
        #expect(state["needs_review"] as? Bool == true)
        #expect(state["table_truncated"] as? Bool == false)
        #expect(state["consolidated_sales_million_yen"] as? Double == 163_036)
        #expect(criteria[GeographyBreakdownLLMNormalizer.reviewWrong]?.contains("consolidated_sales_million_yen") == true)
        let rows = try #require(state["extracted_rows"] as? [[String: Any]])
        #expect(rows.count == 2)
        #expect(rows[0]["label"] as? String == "日本")
        let periodColumns = try #require(state["period_columns"] as? [[String: Any]])
        #expect(periodColumns.count == 2)
        #expect(periodColumns.contains { $0["prior_only"] as? Bool == true })
        let instructions = try #require(review["instructions"] as? String)
        #expect(instructions.contains("前期列"))
        #expect(instructions.contains("period_columns"))
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(
            [GeographyBreakdownLLMNormalizer.warningPriorPeriodColumn]))
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(
            [GeographyBreakdownLLMNormalizer.warningSelectedColumnMismatch]))
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(
            [GeographyBreakdownLLMNormalizer.warningColumnSampleDisagreement]))
        #expect(GeographyBreakdownLLMNormalizer.hasHardGuardWarnings(
            [GeographyBreakdownLLMNormalizer.warningColumnSampleInsufficient]))
        let currentAmounts = periodColumns.first { $0["prior_only"] as? Bool == false }?["amounts"]
            as? [String: Any]
        #expect(currentAmounts?["日本"] as? Double == 155_330)
        let priorAmounts = periodColumns.first { $0["prior_only"] as? Bool == true }?["amounts"]
            as? [String: Any]
        #expect(priorAmounts?["日本"] as? Double == 162_636)
        #expect(rows[0]["amount_million_yen"] as? Double == 162_636)
    }

    @Test func clippedReviewMarkdownFlagsTruncation() {
        let short = GeographyBreakdownLLMNormalizer.clippedReviewMarkdown("短い表")
        #expect(short.truncated == false)
        #expect(short.text == "短い表")
        let raw = String(repeating: "あ", count: GeographyBreakdownLLMNormalizer.reviewMarkdownLimit + 5)
        let clipped = GeographyBreakdownLLMNormalizer.clippedReviewMarkdown(raw)
        #expect(clipped.truncated)
        #expect(clipped.text.count == GeographyBreakdownLLMNormalizer.reviewMarkdownLimit)
    }

    @Test func reviewRequestJSONMarksTruncatedTable() throws {
        let data = try #require(OpenRouterGeographyColumnDecider.reviewRequestJSON(
            model: "typesafe/jev-1.16",
            rows: [
                GeographyExtractionReviewRow(
                    label: "日本", amountMillionYen: 600, rowKind: "segment"),
            ],
            tableMarkdown: String(repeating: "x", count: 40),
            heading: "地域ごとの情報",
            caption: "当連結会計年度",
            warnings: [RevenueTableColumnNormalizer.warningLowConfidence],
            needsReview: true,
            tableTruncated: true,
            docID: "S-truncated-json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let state = try #require(object["state"] as? [String: Any])
        #expect(state["table_truncated"] as? Bool == true)
        #expect(state["table_markdown"] as? String == String(repeating: "x", count: 40))
    }

    private func regionRows(_ items: [(String, Double)]) -> [BreakdownRow] {
        items.map {
            BreakdownRow(labelRaw: $0.0, amount: $0.1, share: nil, profit: nil, rowKind: "segment")
        }
    }

    private func demoted(_ items: [(String, Double)], target: Double) -> [String] {
        GeographyBreakdownLLMNormalizer.demotingDoubleCountedRows(regionRows(items), targets: [target])
            .filter { $0.rowKind == "subtotal" }.map(\.labelRaw)
    }

    /// 5013・7453・7867・5449・7729 の実データ（百万円）。
    @Test func unmarkedSubsetAndSubtotalColumnsAreDemotedWhenTheSumMatches() {
        #expect(demoted([("日本", 19643), ("南北アメリカ", 22523), ("アメリカ", 18123), ("中国", 1486), ("東南アジア／インド", 7512)], target: 51165) == ["アメリカ"])
        #expect(demoted([("日本", 510989), ("欧州", 28018), ("アジア・オセアニア", 360304), ("中国大陸", 190792), ("北米", 24279)], target: 923592) == ["中国大陸"])
        #expect(demoted([("日本", 179854), ("北米", 45400), ("内アメリカ", 43551), ("その他", 45200)], target: 270455) == ["内アメリカ"])
        #expect(demoted([("日本", 66812), ("海外", 28284), ("インドネシア", 15841), ("韓国", 6605), ("その他", 5836)], target: 95096) == ["海外"])
        #expect(demoted([("日本", 39664), ("東アジア/中国", 44853), ("東アジア/台湾", 29641), ("東アジア/韓国", 16746), ("東アジア/その他", 73), ("東アジア/(計)", 91315), ("東南アジア", 13590), ("その他地域", 22268)], target: 166839) == ["東アジア/(計)"])
    }

    @Test func rowsAreKeptWhenTheSumAlreadyMatchesOrNoRowExplainsTheExcess() {
        #expect(demoted([("日本", 60), ("北米", 30), ("米国", 10)], target: 100).isEmpty)
        #expect(demoted([("日本", 60), ("欧州", 30), ("アジア", 30)], target: 100).isEmpty)
    }
}
