// BreakdownExtractor のユニットテスト

// 注意: このファイルで SwiftSoup を import しないこと。
// SwiftSoup.Comment が #expect マクロ展開の生成する Comment と曖昧衝突し、
// CI のツールチェーンでコンパイルエラーになる。HTML パースは XBRLTestSupport 経由で行う。

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct BreakdownExtractorTests {

    // MARK: - gridToMarkdown

    @Test func gridToMarkdownSimple2x2() {
        let md = BreakdownExtractor.gridToMarkdown([["A", "B"], ["1", "2"]])
        #expect(md.contains("| A | B |"))
        #expect(md.contains("| 1 | 2 |"))
        #expect(md.contains("---"))
    }

    @Test func gridToMarkdownEmptyGridReturnsEmpty() {
        #expect(BreakdownExtractor.gridToMarkdown([]) == "")
    }

    @Test func gridToMarkdownHeaderSeparatorAfterFirstRow() {
        let md = BreakdownExtractor.gridToMarkdown([["Header"], ["Value"]])
        #expect(md.split(separator: "\n").count == 3)  // header / separator / value
    }

    @Test func gridToMarkdownColumnsArePaddedToMaxWidth() {
        let md = BreakdownExtractor.gridToMarkdown([["Short", "A very long column header"]])
        #expect(md.contains("A very long column header"))
    }

    @Test func gridToMarkdownSingleRow() {
        let md = BreakdownExtractor.gridToMarkdown([["Only", "Row"]])
        #expect(md.contains("Only"))
        #expect(md.contains("Row"))
    }

    // MARK: - detectPeriodFromGrid

    @Test func detectPeriodCurrentPeriod() {
        #expect(BreakdownExtractor.detectPeriodFromGrid([["当連結会計年度", "数値"], ["売上高", "1000"]]) == "当期")
    }

    @Test func detectPeriodPriorPeriod() {
        #expect(BreakdownExtractor.detectPeriodFromGrid([["前連結会計年度", "数値"], ["売上高", "900"]]) == "前期")
    }

    @Test func detectPeriodBusinessYearHeaderIsComparison() {
        #expect(
            BreakdownExtractor.detectPeriodFromGrid(
                [["", "前事業年度", "当事業年度"], ["日本", "100", "120"]]
            ) == "比較")
    }

    @Test func detectPeriodNendoHeaderIsComparison() {
        #expect(
            BreakdownExtractor.detectPeriodFromGrid(
                [["前年度", "当年度"], ["900", "1000"]]
            ) == "比較")
    }

    @Test func detectPeriodShortFormCurrent() {
        #expect(BreakdownExtractor.detectPeriodFromGrid([["当期", "数値"]]) == "当期")
    }

    @Test func detectPeriodShortFormPrior() {
        #expect(BreakdownExtractor.detectPeriodFromGrid([["前期", "数値"]]) == "前期")
    }

    @Test func detectPeriodNoKeywordReturnsNil() {
        #expect(BreakdownExtractor.detectPeriodFromGrid([["セグメント", "売上高"], ["事業A", "500"]]) == nil)
    }

    @Test func detectPeriodOnlyChecksFirst3Rows() {
        let grid = [
            ["セグメント名", "値"],
            ["事業A", "100"],
            ["事業B", "200"],
            ["当連結会計年度の合計", "300"],
        ]
        #expect(BreakdownExtractor.detectPeriodFromGrid(grid) == nil)
    }

    @Test func detectPeriodEmptyGridReturnsNil() {
        #expect(BreakdownExtractor.detectPeriodFromGrid([]) == nil)
    }

    @Test func detectPeriodIgnoresCompoundWordsInGrid() {
        #expect(
            BreakdownExtractor.detectPeriodFromGrid(
                [["科目", "当期純利益"], ["事業A", "500"]]
            ) == nil)
        #expect(
            BreakdownExtractor.detectPeriodFromGrid(
                [["前期比", "増減"], ["事業A", "10"]]
            ) == nil)
    }

    // MARK: - applyPeriodOrdering

    @Test func periodOrderingUnlabeledGetsAlternatingLabels() {
        var tables = ["10", "20", "30", "40"].map {
            BreakdownTable(heading: "セグメント情報", markdown: "| \($0) |", period: nil)
        }
        BreakdownExtractor.applyPeriodOrdering(&tables)
        #expect(tables.map(\.period) == ["前期", "当期", "前期", "当期"])
        #expect(tables.map(\.periodBasis) == [.pair, .pair, .pair, .pair])
    }

    @Test func periodOrderingSkipsQualitativeTablesWithoutNumbers() {
        var tables = [
            BreakdownTable(heading: "X", markdown: "| 報告セグメント | 製品 |", period: nil),
            BreakdownTable(heading: "X", markdown: "| 100 |", period: nil),
            BreakdownTable(heading: "X", markdown: "| 110 |", period: nil),
        ]
        BreakdownExtractor.applyPeriodOrdering(&tables)
        #expect(tables.map(\.period) == [nil, "前期", "当期"])
    }

    @Test func periodOrderingAlreadyLabeledIsNotChanged() {
        var tables = [
            BreakdownTable(heading: "X", markdown: "| 1 |", period: "当期"),
            BreakdownTable(heading: "X", markdown: "| 2 |", period: nil),
        ]
        BreakdownExtractor.applyPeriodOrdering(&tables)
        #expect(tables[0].period == "当期")
        // 隣接同一レイアウトなら pair（先=前期）だが、先頭は既に当期なので pair しない。
        // 残った単独の未ラベル数値表は fallback で当期（前期にはしない）。
        #expect(tables[1].period == "当期")
        #expect(tables[1].periodBasis == .fallback)
    }

    @Test func periodOrderingAllLabeledUnchanged() {
        var tables = [BreakdownTable(heading: "X", markdown: "| 1 |", period: "比較")]
        BreakdownExtractor.applyPeriodOrdering(&tables)
        #expect(tables[0].period == "比較")
    }

    @Test func periodOrderingEmptyListDoesNothing() {
        var tables: [BreakdownTable] = []
        BreakdownExtractor.applyPeriodOrdering(&tables)
        #expect(tables.isEmpty)
    }

    // MARK: - expandTable

    @Test func expandTableSimple() throws {
        let table = try XBRLTestSupport.parseFirstTable("<table><tr><td>A</td><td>B</td></tr><tr><td>1</td><td>2</td></tr></table>")
        #expect(BreakdownExtractor.expandTable(table) == [["A", "B"], ["1", "2"]])
    }

    @Test func expandTableColspanExpandsCell() throws {
        let table = try XBRLTestSupport.parseFirstTable("<table><tr><td colspan='2'>合計</td></tr><tr><td>事業A</td><td>100</td></tr></table>")
        let grid = BreakdownExtractor.expandTable(table)
        #expect(grid[0] == ["合計", "合計"])
        #expect(grid[1] == ["事業A", "100"])
    }

    @Test func expandTableRowspanRepeatsCellDownward() throws {
        let table = try XBRLTestSupport.parseFirstTable("<table><tr><td rowspan='2'>期間</td><td>Q1</td></tr><tr><td>Q2</td></tr></table>")
        let grid = BreakdownExtractor.expandTable(table)
        #expect(grid[0][0] == "期間")
        #expect(grid[1][0] == "期間")
        #expect(grid[0][1] == "Q1")
        #expect(grid[1][1] == "Q2")
    }

    @Test func expandTableEmptyTableReturnsEmpty() throws {
        let table = try XBRLTestSupport.parseFirstTable("<table></table>")
        #expect(BreakdownExtractor.expandTable(table).isEmpty)
    }

    @Test func expandTableStripsWhitespaceFromCells() throws {
        let table = try XBRLTestSupport.parseFirstTable("<table><tr><td>  事業A  </td><td>  100  </td></tr></table>")
        #expect(BreakdownExtractor.expandTable(table)[0] == ["事業A", "100"])
    }

    // MARK: - TextBlock 統合（J-GAAP / IFRS）

    /// エスケープ済み HTML テーブルを含む TextBlock 要素の XBRL インスタンスを作る。
    private func textBlockXml(tag: String, escapedHtml: String) -> String {
        XBRLTestSupport.makeXbrlDuration(
            """
            <jpcrp_cor:\(tag) contextRef="CurrentYearDuration">\(escapedHtml)</jpcrp_cor:\(tag)>
            """
        )
    }

    // div 区切りで前期/当期のテーブルを持つ典型的な TextBlock HTML（エスケープ済み）
    private static let escapedSegmentTable =
        "&lt;div&gt;&lt;p&gt;前連結会計年度&lt;/p&gt;" +
        "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;&lt;/div&gt;" +
        "&lt;div&gt;&lt;p&gt;当連結会計年度&lt;/p&gt;" +
        "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;120&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;&lt;/div&gt;"

    @Test func segmentInfoFromJGAAPTextBlock() throws {
        let xml = textBlockXml(tag: "SegmentInformationTextBlock", escapedHtml: Self.escapedSegmentTable)
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables[0].heading == "セグメント情報")
            #expect(result.tables[0].markdown.contains("| 事業A | 100 |"))
            #expect(result.tables[0].period == "前期")
            #expect(result.tables[1].markdown.contains("| 事業A | 120 |"))
            #expect(result.tables[1].period == "当期")
            #expect(result.facts.isEmpty)
        }
    }

    @Test func segmentInfoFromIFRSTextBlock() {
        let xml = textBlockXml(tag: "SegmentInformationIFRSTextBlock", escapedHtml: Self.escapedSegmentTable)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables.map(\.period) == ["前期", "当期"])
        }
    }

    @Test func geographyMixedBlockFiltersByKeyword() {
        // RelatedInformationTextBlock（混在）は見出しキーワードに続く table のみ抽出する
        let escaped =
            "&lt;p&gt;製品ごとの情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;製品X&lt;/td&gt;&lt;td&gt;1&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;地域ごとの情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "RelatedInformationTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].heading == "地域ごとの情報")
            #expect(result.tables[0].markdown.contains("| 日本 | 500 |"))
            #expect(!result.tables[0].markdown.contains("製品X"))
        }
    }

    @Test func detectPeriodFromPrecedingUsesClosestHeadingNotFirst() {
        // オークマ型の回帰: 同じ親の下に複数テーブルが並ぶとき、
        // 先頭の見出し「前期」に固定されず、各テーブル直前の見出しを個別に拾う。
        let escaped =
            "&lt;p&gt;前連結会計年度&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;当連結会計年度&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;120&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "InformationAboutGeographicalAreasTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.tables.map(\.period) == ["前期", "当期"])
        }
    }

    @Test func geographyDedicatedDualContextBlocksGetPriorThenCurrent() {
        // ニチレイ／三菱UFJ／三井住友／オークマ型: 専用地域売上 TextBlock が
        // Prior1YearDuration / CurrentYearDuration の2要素に分かれ、各 HTML に期間見出しが無い。
        // contextRef から period を付けないと、ブロック単位 applyPeriodOrdering で両方「前期」になる。
        let priorHtml =
            "&lt;p&gt;(1)売上高&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;海外&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;20&lt;/td&gt;&lt;td&gt;120&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let currentHtml =
            "&lt;p&gt;(1)売上高&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;海外&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;110&lt;/td&gt;&lt;td&gt;30&lt;/td&gt;&lt;td&gt;140&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="Prior1YearDuration">\(priorHtml)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
            <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="CurrentYearDuration">\(currentHtml)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables.map(\.period) == ["前期", "当期"])
            #expect(result.tables[0].markdown.contains("| 100 | 20 | 120 |"))
            #expect(result.tables[1].markdown.contains("| 110 | 30 | 140 |"))
        }
    }

    @Test func geographyDedicatedUnitStubDoesNotStealCurrentPeriodLabel() {
        // 6490 PILLAR 型: dedicated 地域売上 TextBlock が Prior/Current に分かれ、
        // 各ブロック先頭に「（単位：百万円）」だけの表がある。単位表を残すと
        // applyPeriodOrdering が前期データ表を当期と誤ラベルする。
        let priorHtml =
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;（単位：百万円）&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;アジア&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;40762&lt;/td&gt;&lt;td&gt;10869&lt;/td&gt;&lt;td&gt;57988&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let currentHtml =
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;（単位：百万円）&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;アジア&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;38840&lt;/td&gt;&lt;td&gt;14246&lt;/td&gt;&lt;td&gt;59479&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="Prior1YearDuration">\(priorHtml)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
            <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="CurrentYearDuration">\(currentHtml)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables.map(\.period) == ["前期", "当期"])
            #expect(result.tables[0].markdown.contains("40762"))
            #expect(result.tables[1].markdown.contains("38840"))
            #expect(!result.tables.contains { $0.markdown.contains("単位") })
            #expect(result.tables[0].unitCaption == "百万円")
            #expect(result.tables[1].unitCaption == "百万円")
            let prompt = BreakdownExtractor.llmUserPrompt(
                tables: result.tables, consolidatedSales: 59_479_000_000)
            #expect(prompt.contains("unit=百万円"))
            #expect(prompt.contains("単位: 百万円"))
        }
    }

    @Test func geographyDropsOfWhichHeaderColumnsFromTwoRowHeader() {
        // 6490 PILLAR 型: 2段見出し「アジア / うち中国」。うち列は内数なので markdown から落とす。
        let html =
            "&lt;table&gt;" +
            "&lt;tr&gt;" +
            "&lt;td rowspan='2'&gt;日本&lt;/td&gt;" +
            "&lt;td colspan='2'&gt;アジア&lt;/td&gt;" +
            "&lt;td rowspan='2'&gt;その他&lt;/td&gt;" +
            "&lt;td rowspan='2'&gt;合計&lt;/td&gt;" +
            "&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;うち中国&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;38840&lt;/td&gt;&lt;td&gt;14246&lt;/td&gt;&lt;td&gt;8900&lt;/td&gt;" +
            "&lt;td&gt;6391&lt;/td&gt;&lt;td&gt;59479&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock contextRef="CurrentYearDuration">\(html)</jpcrp_cor:RevenuesFromExternalCustomersInformationForEachRegionTextBlock>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            let md = result.tables[0].markdown
            #expect(md.contains("38840"))
            #expect(md.contains("14246"))
            #expect(md.contains("6391"))
            #expect(md.contains("59479"))
            #expect(!md.contains("8900"))
            #expect(!md.contains("うち中国"))
        }
    }

    @Test func dropOfWhichHeaderColumnsRemovesNestedChinaColumn() {
        let grid = [
            ["日本", "アジア", "アジア", "その他", "合計"],
            ["日本", "アジア", "うち中国", "その他", "合計"],
            ["38840", "14246", "8900", "6391", "59479"],
        ]
        let dropped = BreakdownExtractor.dropOfWhichHeaderColumns(grid)
        #expect(dropped.map { $0.count }.allSatisfy { $0 == 4 })
        #expect(dropped[2] == ["38840", "14246", "6391", "59479"])
        #expect(!dropped.joined().joined().contains("うち"))
    }

    @Test func dropOfWhichHeaderColumnsKeepsBusinessExternalCustomerMetric() {
        let grid = [
            ["報告セグメント", "売上高", "売上高のうち外部顧客への売上高", "セグメント利益"],
            ["機械", "100", "90", "10"],
            ["水・環境", "50", "45", "5"],
        ]
        let kept = BreakdownExtractor.dropOfWhichHeaderColumns(grid)
        #expect(kept == grid)
        #expect(kept[0][2] == "売上高のうち外部顧客への売上高")
        #expect(kept[1][2] == "90")
        #expect(!BreakdownExtractor.isOfWhichRegionChildHeader("売上高のうち外部顧客への売上高"))
        #expect(!BreakdownExtractor.isOfWhichRegionChildHeader("うち輸出高"))
        #expect(BreakdownExtractor.isOfWhichRegionChildHeader("うち中国"))
        #expect(
            !BreakdownExtractor.isOfWhichRegionChildHeader("うち豪州"))
        #expect(
            BreakdownExtractor.isOfWhichRegionChildHeader(
                "うち豪州", parentIsRegion: true))
        #expect(
            BreakdownExtractor.isOfWhichRegionChildHeader(
                "（うち豪州）", parentIsRegion: true))
    }

    @Test func dropOfWhichHeaderColumnsKeepsUchiExportMetric() {
        let grid = [
            ["報告セグメント", "売上高", "うち輸出高", "セグメント利益"],
            ["機械", "100", "20", "10"],
            ["水・環境", "50", "8", "5"],
        ]
        let kept = BreakdownExtractor.dropOfWhichHeaderColumns(grid)
        #expect(kept == grid)
        #expect(kept[0][2] == "うち輸出高")
        #expect(kept[1][2] == "20")
    }

    @Test func dropOfWhichHeaderColumnsRemovesOneRowAustraliaSubset() {
        let grid = [
            ["日本", "海外", "うち豪州", "合計"],
            ["1281768", "1229340", "500000", "2511108"],
        ]
        let dropped = BreakdownExtractor.dropOfWhichHeaderColumns(grid)
        #expect(dropped.map { $0.count }.allSatisfy { $0 == 3 })
        #expect(dropped[0] == ["日本", "海外", "合計"])
        #expect(dropped[1] == ["1281768", "1229340", "2511108"])
        #expect(!dropped.joined().joined().contains("うち"))
        #expect(!dropped.joined().joined().contains("500000"))
    }

    @Test func dropOfWhichHeaderColumnsKeepsStackedParentNorthAmerica() {
        let grid = [
            ["日本", "北米（うち米国）", "その他の地域", "計"],
            ["1844286", "7960998", "624984", "10430269"],
        ]
        let kept = BreakdownExtractor.dropOfWhichHeaderColumns(grid)
        #expect(kept == grid)
        #expect(kept[0][1] == "北米（うち米国）")
        #expect(kept[1][1] == "7960998")
        #expect(!BreakdownExtractor.isOfWhichRegionChildHeader("北米（うち米国）"))
        #expect(BreakdownExtractor.isGeographicRegionHeader("北米（うち米国）"))
        #expect(BreakdownExtractor.isOfWhichRegionChildHeader("（うち米国）"))
    }

    @Test func geographyHtmlDropsOneRowOfWhichAustraliaColumn() {
        let html = """
            <table>
              <tr><td>日本</td><td>海外</td><td>うち豪州</td><td>合計</td></tr>
              <tr><td>1281768</td><td>1229340</td><td>500000</td><td>2511108</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(
            html, defaultHeading: "地域ごとの情報", dropOfWhichRegionColumns: true)
        #expect(tables.count == 1)
        let md = tables[0].markdown
        #expect(md.contains("日本"))
        #expect(md.contains("海外"))
        #expect(md.contains("1281768"))
        #expect(md.contains("1229340"))
        #expect(md.contains("2511108"))
        #expect(!md.contains("うち豪州"))
        #expect(!md.contains("500000"))
        let keyword = BreakdownExtractor.keywordTablesFromHtml(
            "<p>地域ごとの情報</p>" + html,
            keywords: ["地域ごとの情報"],
            dropOfWhichRegionColumns: true)
        #expect(keyword.count == 1)
        #expect(!keyword[0].markdown.contains("うち豪州"))
        #expect(keyword[0].markdown.contains("海外"))
    }

    @Test func businessHtmlKeepsOfWhichExternalCustomerMetricColumn() {
        let html = """
            <table>
              <tr>
                <td>報告セグメント</td>
                <td>売上高</td>
                <td>売上高のうち外部顧客への売上高</td>
                <td>セグメント利益</td>
              </tr>
              <tr><td>機械</td><td>100</td><td>90</td><td>10</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "セグメント情報")
        #expect(tables.count == 1)
        #expect(tables[0].markdown.contains("売上高のうち外部顧客への売上高"))
        #expect(tables[0].markdown.contains("90"))
        let keyword = BreakdownExtractor.keywordTablesFromHtml(
            "<p>セグメント情報</p>" + html, keywords: ["セグメント情報"])
        #expect(keyword.count == 1)
        #expect(keyword[0].markdown.contains("売上高のうち外部顧客への売上高"))
    }

    @Test func businessHtmlKeepsUchiExportMetricColumn() {
        let html = """
            <table>
              <tr>
                <td>報告セグメント</td>
                <td>売上高</td>
                <td>うち輸出高</td>
                <td>セグメント利益</td>
              </tr>
              <tr><td>機械</td><td>100</td><td>20</td><td>10</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "セグメント情報")
        #expect(tables.count == 1)
        #expect(tables[0].markdown.contains("うち輸出高"))
        #expect(tables[0].markdown.contains("20"))
        let keyword = BreakdownExtractor.keywordTablesFromHtml(
            "<p>セグメント情報</p>" + html, keywords: ["セグメント情報"])
        #expect(keyword.count == 1)
        #expect(keyword[0].markdown.contains("うち輸出高"))
        #expect(keyword[0].markdown.contains("20"))
    }

    @Test func gridHasNumericValueRejectsUnitCaptionOnly() {
        #expect(!BreakdownExtractor.gridHasNumericValue([["（単位：百万円）"]]))
        #expect(BreakdownExtractor.gridHasNumericValue([["日本", "100"]]))
    }

    @Test func isUnitCaptionOrDecorativeStubAcceptsUnitAndEmptyOnly() {
        #expect(BreakdownExtractor.isUnitCaptionOrDecorativeStub([["（単位：百万円）"]]))
        #expect(BreakdownExtractor.isUnitCaptionOrDecorativeStub([["(単位：千円)"]]))
        #expect(BreakdownExtractor.isUnitCaptionOrDecorativeStub([[""], ["－"]]))
        #expect(!BreakdownExtractor.isUnitCaptionOrDecorativeStub([
            ["報告セグメント", "主要な製品及びサービス"],
            ["機械", "農業機械、エンジン、建設機械"],
            ["水・環境", "パイプシステム"],
        ]))
        #expect(!BreakdownExtractor.isUnitCaptionOrDecorativeStub([["日本", "100"]]))
    }

    @Test func qualitativeMappingTableKeptWhileUnitStubSkipped() {
        // 定性のセグメント↔製品対応表は残し、単位スタブは捨て、数値表の前期/当期はずらさない。
        let html = """
            <table>
              <tr><td>報告セグメント</td><td>主要な製品及びサービス</td></tr>
              <tr><td>機械</td><td>農業機械、エンジン</td></tr>
              <tr><td>水・環境</td><td>パイプシステム</td></tr>
            </table>
            <table><tr><td>（単位：百万円）</td></tr></table>
            <table>
              <tr><td>日本</td><td>合計</td></tr>
              <tr><td>100</td><td>100</td></tr>
            </table>
            <table>
              <tr><td>日本</td><td>合計</td></tr>
              <tr><td>110</td><td>110</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "セグメント情報")
        #expect(tables.count == 3)
        #expect(tables[0].markdown.contains("報告セグメント"))
        #expect(tables[0].markdown.contains("農業機械、エンジン"))
        #expect(tables[0].period == nil)
        #expect(!tables[0].markdown.contains("100"))
        #expect(tables.map(\.period) == [nil, "前期", "当期"])
        #expect(tables[1].markdown.contains("100"))
        #expect(tables[2].markdown.contains("110"))
        #expect(tables[1].unitCaption == "百万円")
        #expect(tables[2].unitCaption == "百万円")
        #expect(!tables.contains { $0.markdown.contains("単位") })
        let prompt = BreakdownExtractor.llmUserPrompt(tables: tables, consolidatedSales: 110_000_000)
        #expect(prompt.contains("農業機械、エンジン"))
        #expect(prompt.contains("unit=百万円"))
        #expect(prompt.contains("period=前期"))
        #expect(prompt.contains("period=当期"))
    }

    @Test func keywordPathKeepsQualitativeMappingAndSkipsUnitStub() {
        let html = """
            <p>セグメント情報</p>
            <table>
              <tr><td>報告セグメント</td><td>主要な製品及びサービス</td></tr>
              <tr><td>機械</td><td>農業機械、エンジン</td></tr>
            </table>
            <table><tr><td>（単位：百万円）</td></tr></table>
            <table>
              <tr><td>日本</td><td>合計</td></tr>
              <tr><td>38840</td><td>59479</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.keywordTablesFromHtml(html, keywords: ["セグメント情報"])
        #expect(tables.count == 2)
        #expect(tables[0].markdown.contains("主要な製品及びサービス"))
        #expect(tables[0].period == nil)
        #expect(tables[1].markdown.contains("38840"))
        #expect(tables[1].period == "当期")
        #expect(tables[1].periodBasis == .fallback)
        #expect(tables[1].unitCaption == "百万円")
        #expect(!tables.contains { $0.markdown.contains("単位") })
    }

    @Test func parseUnitCaptionExtractsKnownUnits() {
        #expect(BreakdownExtractor.parseUnitCaption("（単位：百万円）") == "百万円")
        #expect(BreakdownExtractor.parseUnitCaption("(単位：千円)") == "千円")
        #expect(BreakdownExtractor.parseUnitCaption("（単位：円）") == "円")
        #expect(BreakdownExtractor.parseUnitCaption("（単位：億円）") == "億円")
        #expect(BreakdownExtractor.parseUnitCaption("（単位：十億円）") == "十億円")
        #expect(BreakdownExtractor.parseUnitCaption("(Millions of yen)") == "百万円")
        #expect(BreakdownExtractor.parseUnitCaption("(Thousands of yen)") == "千円")
        #expect(BreakdownExtractor.parseUnitCaption("単位:千円") == "千円")
        #expect(BreakdownExtractor.parseUnitCaption("(単位:円)") == "円")
        #expect(BreakdownExtractor.parseUnitCaption("単位は千円") == "千円")
        #expect(BreakdownExtractor.parseUnitCaption("（単位： 千 円 ）") == "千円")
        #expect(BreakdownExtractor.parseUnitCaption("日本 100") == nil)
        #expect(BreakdownExtractor.unitCaption(from: [["（単位：百万円）"]]) == "百万円")
    }

    @Test func unitOnlyTableDiscardedForOrderingButCaptionCarriesForward() {
        // 同一 HTML に単位表→データ表×2。単位表は候補にしないので applyPeriodOrdering が
        // 前期/当期をずらず、かつ両データ表へ単位が残る。
        let html = """
            <table><tr><td>（単位：千円）</td></tr></table>
            <table>
              <tr><td>日本</td><td>合計</td></tr>
              <tr><td>100</td><td>100</td></tr>
            </table>
            <table>
              <tr><td>日本</td><td>合計</td></tr>
              <tr><td>110</td><td>110</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        #expect(tables.count == 2)
        #expect(tables.map(\.period) == ["前期", "当期"])
        #expect(tables.map(\.unitCaption) == ["千円", "千円"])
        #expect(tables.allSatisfy { $0.unitCaptionOrigin == .table })
        #expect(tables[0].markdown.contains("100"))
        #expect(tables[1].markdown.contains("110"))
        #expect(!tables.contains { $0.markdown.contains("単位") })
        let prompt = BreakdownExtractor.llmUserPrompt(tables: tables, consolidatedSales: 110_000)
        #expect(prompt.contains("unit=千円"))
        #expect(prompt.contains("単位: 千円"))
        #expect(prompt.contains("period=前期"))
        #expect(prompt.contains("period=当期"))
    }

    @Test func laterUnitStubDoesNotRelabelEarlierNumericTable() {
        // 数値表を pending のまま後続の単位スタブで pendingUnitCaption を更新すると、
        // flush 時に前表へ後続単位が付く。flush を先に行うこと。
        let html = """
            <table><tr><td>（単位：百万円）</td></tr></table>
            <table>
              <tr><td>日本</td><td>合計</td></tr>
              <tr><td>100</td><td>100</td></tr>
            </table>
            <table><tr><td>（単位：千円）</td></tr></table>
            <table>
              <tr><td>日本</td><td>合計</td></tr>
              <tr><td>200</td><td>200</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "地域ごとの情報")
        #expect(tables.count == 2)
        #expect(tables[0].markdown.contains("100"))
        #expect(tables[0].unitCaption == "百万円")
        #expect(tables[1].markdown.contains("200"))
        #expect(tables[1].unitCaption == "千円")
        #expect(tables.map(\.period) == ["前期", "当期"])
        #expect(!tables.contains { $0.markdown.contains("単位") })
        let prompt = BreakdownExtractor.llmUserPrompt(tables: tables, consolidatedSales: 200_000)
        #expect(prompt.contains("unit=百万円"))
        #expect(prompt.contains("unit=千円"))
    }

    @Test func keywordPathCarriesUnitCaptionFromStubTable() {
        let html = """
            <p>地域ごとの情報</p>
            <table><tr><td>（単位：百万円）</td></tr></table>
            <table>
              <tr><td>日本</td><td>アジア</td><td>合計</td></tr>
              <tr><td>38840</td><td>14246</td><td>59479</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.keywordTablesFromHtml(html, keywords: ["地域ごとの情報"])
        #expect(tables.count == 1)
        #expect(tables[0].unitCaption == "百万円")
        #expect(tables[0].unitCaptionOrigin == .table)
        #expect(tables[0].markdown.contains("38840"))
        #expect(!tables[0].markdown.contains("単位"))
    }

    @Test func precedingParagraphUnitCaptionAttachesToDataTable() {
        let html = """
            <p>収益の分解情報</p>
            <p>（単位：千円）</p>
            <table>
              <tr><td>サービス別</td><td>当連結会計年度</td></tr>
              <tr><td>自社サービス</td><td>7,820,013</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "収益認識関係")
        #expect(tables.count == 1)
        #expect(tables[0].unitCaption == "千円")
        #expect(tables[0].unitCaptionOrigin == .preceding)
        #expect(tables[0].markdown.contains("7,820,013"))
        let keyword = BreakdownExtractor.keywordTablesFromHtml(html, keywords: ["収益の分解情報"])
        #expect(keyword.contains { $0.unitCaption == "千円" && $0.unitCaptionOrigin == .preceding })
    }

    /// 7114 S100YJIB / 7416 S100YLJD: 単位は表の兄ではなく、包む div の兄 `<p>`.
    @Test func unitCaptionOnWrapperDivSiblingAttachesToDataTable() {
        let html = """
            <p>１．顧客との契約から生じる収益を分解した情報</p>
            <p>当社グループは、生鮮流通プラットフォーム事業の単一セグメントであり、以下のとおりであります。</p>
            <p style="text-align: right">（単位：千円）</p>
            <div style="margin-left: 80px">
            <table>
              <tr><td>サービス別</td><td>前連結会計年度</td><td>当連結会計年度</td></tr>
              <tr><td>BtoBコマースサービス</td><td>5,471,053</td><td>6,348,109</td></tr>
              <tr><td>顧客との契約から生じる収益</td><td>6,866,324</td><td>7,820,013</td></tr>
            </table>
            </div>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "収益認識関係")
        #expect(tables.count == 1)
        #expect(tables[0].unitCaption == "千円")
        #expect(tables[0].unitCaptionOrigin == .preceding)
        #expect(tables[0].markdown.contains("7,820,013"))
        let keyword = BreakdownExtractor.keywordTablesFromHtml(
            html, keywords: ["顧客との契約から生じる収益を分解した情報"])
        #expect(keyword.contains { $0.unitCaption == "千円" && $0.unitCaptionOrigin == .preceding })
    }

    @Test func precedingUnitDoesNotCrossPreviousTable() {
        let html = """
            <p>（単位：百万円）</p>
            <table>
              <tr><td>日本</td><td>100</td></tr>
            </table>
            <p>製品別情報</p>
            <table>
              <tr><td>製品A</td><td>200</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "収益認識関係")
        #expect(tables.count == 2)
        #expect(tables[0].unitCaption == "百万円")
        #expect(tables[0].unitCaptionOrigin == .preceding)
        #expect(tables[1].unitCaption == nil)
        let keyword = BreakdownExtractor.keywordTablesFromHtml(html, keywords: ["製品別情報"])
        #expect(keyword.contains { $0.markdown.contains("200") && $0.unitCaption == nil })
    }

    /// 2139 S100YHNL: 単位は表ヘッダー行ではなく金額セル接尾辞「6,553,546千円」。
    @Test func senYenSuffixOnAmountCellsSetsUnitCaption() {
        let html = """
            <table>
              <tr><td></td><td>前連結会計年度</td><td>当連結会計年度</td></tr>
              <tr><td>自社メディア広告</td><td>6,553,546千円</td><td>6,693,644千円</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "収益認識関係")
        #expect(tables[0].unitCaption == "千円")
        #expect(tables[0].unitCaptionOrigin == .table)
    }

    /// 2224 S100YICN: 列見出し「金額（千円）」。
    @Test func amountColumnHeaderWithSenYenSetsUnitCaption() {
        let html = """
            <table>
              <tr><td>主たる販売経路</td><td>金額（千円）</td></tr>
              <tr><td>生活協同組合</td><td>7,323,754</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.allTablesFromHtml(html, defaultHeading: "収益認識関係")
        #expect(tables[0].unitCaption == "千円")
        #expect(tables[0].unitCaptionOrigin == .table)
    }

    @Test func periodLabelFromContextRefMapsPriorAndCurrent() {
        #expect(BreakdownExtractor.periodLabel(fromContextRef: "Prior1YearDuration") == "前期")
        #expect(BreakdownExtractor.periodLabel(fromContextRef: "CurrentYearDuration") == "当期")
        #expect(BreakdownExtractor.periodLabel(fromContextRef: "Prior1YearInstant") == "前期")
        #expect(BreakdownExtractor.periodLabel(fromContextRef: "CurrentYearInstant") == "当期")
        #expect(BreakdownExtractor.periodLabel(fromContextRef: "Prior1YearDuration_NonConsolidatedMember") == "前期")
        #expect(BreakdownExtractor.periodLabel(fromContextRef: "CurrentYearDuration_NonConsolidatedMember") == "当期")
        #expect(BreakdownExtractor.periodLabel(fromContextRef: nil) == nil)
        #expect(BreakdownExtractor.periodLabel(fromContextRef: "SomethingElse") == nil)
    }

    @Test func productOrServiceDedicatedDualContextBlocksGetPriorThenCurrent() {
        // ファナック／任天堂／太陽誘電型: 製品・サービス別専用 TextBlock が
        // Prior1YearDuration / CurrentYearDuration の2要素に分かれ、各 HTML に期間見出しが無い。
        // contextRef から period を付けないと、ブロック単位 applyPeriodOrdering で両方「前期」になる。
        let priorHtml =
            "&lt;p&gt;１ 製品及びサービスごとの情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;製品A&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;外部顧客への売上高&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let currentHtml =
            "&lt;p&gt;１ 製品及びサービスごとの情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;製品A&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;外部顧客への売上高&lt;/td&gt;&lt;td&gt;140&lt;/td&gt;&lt;td&gt;140&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpcrp_cor:InformationForEachProductOrServiceTextBlock contextRef="Prior1YearDuration">\(priorHtml)</jpcrp_cor:InformationForEachProductOrServiceTextBlock>
            <jpcrp_cor:InformationForEachProductOrServiceTextBlock contextRef="CurrentYearDuration">\(currentHtml)</jpcrp_cor:InformationForEachProductOrServiceTextBlock>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            let product = result.tables.filter { $0.heading == BreakdownExtractor.productOrServiceHeading }
            #expect(product.count == 2)
            #expect(product.map(\.period) == ["前期", "当期"])
            #expect(product[0].markdown.contains("| 100 | 100 |"))
            #expect(product[1].markdown.contains("| 140 | 140 |"))
        }
    }

    @Test func productOrServiceSingleCurrentBlockWithTwoUnlabeledTablesKeepsOrdering() {
        // クボタ型: 単一 CurrentYearDuration に期間見出しの無い表が2つあるときは
        // 両方を当期で上書きせず、applyPeriodOrdering（前期→当期）に委ねる。
        let html =
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;製品A&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;製品A&lt;/td&gt;&lt;td&gt;140&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpcrp_cor:InformationForEachProductOrServiceTextBlock contextRef="CurrentYearDuration">\(html)</jpcrp_cor:InformationForEachProductOrServiceTextBlock>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            let product = result.tables.filter { $0.heading == BreakdownExtractor.productOrServiceHeading }
            #expect(product.map(\.period) == ["前期", "当期"])
        }
    }

    @Test func segmentInfoFromUSGAAPNoteMixedBlock() {
        // キヤノン型の回帰: 事業別セグメントがUS-GAAP巨大注記(NotesToConsolidatedFinancialStatementsUSGAAPTextBlock)
        // に内包されている場合でも見出しキーワードで発見できる。
        let escaped =
            "&lt;p&gt;収益認識&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;一時点で認識する収益&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;報告セグメント&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
            #expect(!result.tables[0].markdown.contains("一時点で認識する収益"))
        }
    }

    @Test func geographyMixedBlockExcludesRevenueTimingTable() {
        // キヤノン型の回帰: 見出しキーワード一致直後に事業別収益認識タイミング表が
        // 挟まっていても、地域別テーブルとして誤って混入させない。
        let escaped =
            "&lt;p&gt;地域別&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;一時点で認識する収益&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;地域別&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("日本"))
        }
    }

    @Test func segmentInfoExcludesStockOptionAssumptionTable() {
        // キヤノン型の回帰: 見出しキーワード一致直後にストックオプションの評価前提表が
        // 挟まっていても、事業別セグメントとして誤って混入させない。
        let escaped =
            "&lt;p&gt;報告セグメント&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;予想残存期間&lt;/td&gt;&lt;td&gt;4.0年&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
        }
    }

    @Test func segmentInfoSkipsToNextTableWhenSameHeadingsImmediateTableIsExcluded() {
        // 見出しが1つしかなく、その直後にノイズ表→本表の順で並ぶ場合でも、
        // ノイズ表を除外した後に本表を拾えることを確認する（別見出しがない構成の回帰）。
        let escaped =
            "&lt;p&gt;報告セグメント&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;予想残存期間&lt;/td&gt;&lt;td&gt;4.0年&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
        }
    }

    @Test func segmentInfoExcludesInvestmentFairValueTable() {
        // 富士フイルム型の回帰: 見出しキーワード一致直後に投資有価証券の公正価値内訳表が
        // 挟まっていても、事業別セグメントとして誤って混入させない。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;総未実現利益&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;事業の種類別&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
        }
    }

    @Test func segmentInfoExcludesFixedAssetBreakdownTable() {
        // 富士フイルム型の回帰: 見出しキーワード一致直後に無形固定資産の
        // 取得原価/償却累計額/帳簿価額の内訳表が挟まっていても、事業別セグメントとして混入させない。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;償却累計額&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;事業の種類別&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
        }
    }

    @Test func segmentInfoExcludesGeographyHeadedTableFromBusinessSegment() {
        // キヤノン型の回帰: 「地域別セグメント情報」という見出しは部分文字列として
        // 「セグメント情報」を含むため、事業別セグメントの検索に誤って混入させない。
        let escaped =
            "&lt;p&gt;地域別セグメント情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;報告セグメント&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
            #expect(!result.tables[0].markdown.contains("日本"))
        }
    }

    @Test func segmentInfoIgnoresQuotedCrossReferenceToSegmentNote() {
        // 富士フイルム型（S100W3XJ）: 注記21「収益」内の移管説明文
        // 「…注記23「セグメント情報」に記載しております。」は見出しではない。
        // 直後の製品細分化表を誤拾いせず、本物の注記23見出しの表だけ拾う。
        let escaped =
            "&lt;p&gt;事業セグメントにおける収益の分解&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;メディカルシステム&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;変更の概要については連結財務諸表注記23「セグメント情報」に記載しております。&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;半導体材料&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;23　セグメント情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;ヘルスケア&lt;/td&gt;&lt;td&gt;975081&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("ヘルスケア"))
            #expect(!result.tables[0].markdown.contains("メディカルシステム"))
            #expect(!result.tables[0].markdown.contains("半導体材料"))
        }
    }

    @Test func segmentInfoIgnoresAccountingStandardNameCitation() {
        // 基準書名の引用「セグメント情報開示の改善」は見出しではない。
        let escaped =
            "&lt;p&gt;当社は基準書2023-07「セグメント情報開示の改善」を適用しております。&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;ノイズ&lt;/td&gt;&lt;td&gt;1&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
            #expect(!result.tables[0].markdown.contains("ノイズ"))
        }
    }

    @Test func segmentInfoAcceptsBracketedBusinessSegmentHeading() {
        // 【事業別セグメント情報】は実データで正見出しとして使われる（『』とは別）。
        // headingLikeOnly の引用除去が【】まで広げないことの防衛。
        let escaped =
            "&lt;p&gt;【事業別セグメント情報】&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;500&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("事業A"))
        }
    }

    @Test func segmentInfoKeepsTableIntroCaptionEndingWithPeriod() {
        // オリックス型（S100YG5L）: 注記番号見出しの直後はセグメント定義表で、
        // 本表は「〜は以下のとおりです。」導入文の直後。句点だけで導入文を落とすと当期表を取りこぼす。
        let escaped =
            "&lt;p&gt;34 セグメント情報&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;法人営業&lt;/td&gt;&lt;td&gt;：&lt;/td&gt;" +
            "&lt;td&gt;リース等&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;p&gt;前連結会計年度および当連結会計年度のセグメント情報は以下のとおりです。&lt;/p&gt;" +
            "&lt;p&gt;前連結会計年度&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;法人営業&lt;/td&gt;" +
            "&lt;td&gt;銀行・クレジット&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;収益&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;50&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;" +
            "&lt;p&gt;当連結会計年度&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;法人営業&lt;/td&gt;" +
            "&lt;td&gt;銀行・クレジット&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;収益&lt;/td&gt;&lt;td&gt;110&lt;/td&gt;&lt;td&gt;55&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            let current = result.tables.filter { $0.period == "当期" }
            #expect(!current.isEmpty)
            let joined = current.map(\.markdown).joined(separator: "\n")
            #expect(joined.contains("法人営業"))
            #expect(joined.contains("銀行・クレジット"))
            #expect(joined.contains("110"))
            #expect(joined.contains("55"))
        }
    }

    @Test func geographyChainsSecondTableWhenDivWrappedWithShortLabelBetween() {
        // キヤノン型の回帰: 1つの見出し文が前期・当期の両方を紹介し（「第124期及び第125期に
        // おける地域別セグメント情報は...」）、表がそれぞれ個別の <div> でラップされた上で
        // 短いラベル（「第125期」）だけを挟んで連続する。table 自身の nextElementSibling では
        // 2枚目に辿り着けないため、findImmediatelyChainedTable が親（ラッパー div）の兄弟まで
        // 遡って探索し、見出し行が完全一致する場合のみ「同じ開示の続き」として拾う。
        let escaped =
            "&lt;p&gt;第124期及び第125期における地域別セグメント情報は以下のとおりであります。&lt;/p&gt;" +
            "&lt;div&gt;&lt;p&gt;第124期&lt;/p&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;米州&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;&lt;/div&gt;" +
            "&lt;p&gt;第125期&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;米州&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;110&lt;/td&gt;&lt;td&gt;210&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables[0].markdown.contains("| 100 | 200 |"))
            #expect(result.tables[1].markdown.contains("| 110 | 210 |"))
            #expect(result.tables.map(\.period) == ["前期", "当期"])
        }
    }

    @Test func geographyDoesNotChainWhenFollowingTableHasDifferentShape() {
        // 直後に続く表があっても見出し行（列構成）が異なれば「別の開示」とみなし、
        // 連結ロジック追加前と同じく1枚目だけを採用する（過検出防止の回帰）。
        let escaped =
            "&lt;p&gt;地域別セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;米州&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;&lt;/div&gt;" +
            "&lt;p&gt;短い注記&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;&lt;tr&gt;&lt;td&gt;資産&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("| 100 | 200 |"))
        }
    }

    @Test func segmentInfoChainsSecondTableWhenHeaderRowDiffersOnlyByFiscalYearLabel() {
        // 小松製作所型の回帰（issue調査 2026-07-21）: US-GAAP のセグメント注記で前期・当期の表が
        // 直後に連続するが、見出し行（表の1行目）自体に西暦年度ラベル（「2024年度」「2025年度」）が
        // 埋め込まれており完全一致しないため、当期表を取りこぼしていた。年度ラベルのみの違いは
        // 「同じ開示の続き」とみなして拾う必要がある。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;2024年度&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;建設機械・車両&lt;/td&gt;&lt;td&gt;リテールファイナンス&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;2025年度&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;建設機械・車両&lt;/td&gt;&lt;td&gt;リテールファイナンス&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;110&lt;/td&gt;&lt;td&gt;210&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables[0].markdown.contains("100") && result.tables[0].markdown.contains("200"))
            #expect(result.tables[1].markdown.contains("110") && result.tables[1].markdown.contains("210"))
        }
    }

    @Test func segmentInfoDoesNotChainWhenHeaderDiffersBeyondFiscalYearLabel() {
        // 年度ラベル以外にも差異がある場合は「別の開示」とみなし1枚目だけを採用する
        // （過検出防止の回帰。年度ラベル正規化を入れても厳密さを失っていないことを確認）。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;2024年度&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;建設機械・車両&lt;/td&gt;&lt;td&gt;リテールファイナンス&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;資産&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("100") && result.tables[0].markdown.contains("200"))
        }
    }

    @Test func segmentInfoDoesNotChainWhenSameShapeButNonYearHeaderTextDiffers() {
        // 回帰テスト: 列数は同じで年度以外の文言が異なる場合
        // （「2024年度｜売上」対「2025年度｜資産」）は、年度ラベル除去後も不一致のままであるべき
        // （年度ラベル正規化が過検出を広げていないことを、列構成が違う既存の負例より厳密に確認する）。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;2024年度&lt;/td&gt;&lt;td&gt;売上&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;建設機械・車両&lt;/td&gt;&lt;td&gt;リテールファイナンス&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;2025年度&lt;/td&gt;&lt;td&gt;資産&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;建設機械・車両&lt;/td&gt;&lt;td&gt;リテールファイナンス&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;110&lt;/td&gt;&lt;td&gt;210&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("100") && result.tables[0].markdown.contains("200"))
        }
    }

    // オリックス型フィクスチャ共通のテーブル片。行ラベル（収益・利益・費用）を3件共有させ、
    // Jaccard 一致に必要な最低一致件数（`Xbrl.noteRowLabelMinOverlapCount` = 3）を満たす。
    private func orixStyleSegmentTable(period: String, colA: String, colB: String, values: [String]) -> String {
        "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;\(period)&lt;/td&gt;&lt;td&gt;\(colA)&lt;/td&gt;&lt;td&gt;\(colB)&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;収益&lt;/td&gt;&lt;td&gt;\(values[0])&lt;/td&gt;&lt;td&gt;\(values[1])&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;利益&lt;/td&gt;&lt;td&gt;\(values[2])&lt;/td&gt;&lt;td&gt;\(values[3])&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;費用&lt;/td&gt;&lt;td&gt;\(values[4])&lt;/td&gt;&lt;td&gt;\(values[5])&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
    }

    @Test func segmentInfoChainsAcrossDifferentColumnViewsWhenRowLabelsMatch() {
        // オリックス型の回帰（issue #103、実データ検証: S100YG5L）: US-GAAP の巨大注記内で
        // 「事業別収益（前期）」→「地域別収益（前期）」→「事業別収益（当期）」→「地域別収益（当期）」
        // の4表が連続する。列見出し（事業名／地域名）は表ごとに異なるため headerRowsMatch は
        // 不一致になるが、各表の行ラベル（収益・利益・費用）は共通しており「同じ開示の別 view」と
        // みなせる。この行ラベル一致が無ければ最初の1表（前期・事業別）で打ち切られ、
        // 当期表（table3）に到達できなかった（実データでも当期表が一切見つからない不具合として
        // 顕在化していた）。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            orixStyleSegmentTable(period: "前連結会計年度", colA: "事業A", colB: "事業B", values: ["100", "50", "10", "5", "20", "15"]) +
            orixStyleSegmentTable(period: "前連結会計年度", colA: "米州", colB: "欧州", values: ["80", "70", "8", "7", "18", "16"]) +
            orixStyleSegmentTable(period: "当連結会計年度", colA: "事業A", colB: "事業B", values: ["120", "60", "12", "6", "22", "17"]) +
            orixStyleSegmentTable(period: "当連結会計年度", colA: "米州", colB: "欧州", values: ["90", "75", "9", "7", "19", "17"])
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 4)
            #expect(result.tables.map(\.period) == ["前期", "前期", "当期", "当期"])
            #expect(result.tables[2].markdown.contains("120") && result.tables[2].markdown.contains("60"))
            #expect(result.tables[3].markdown.contains("90") && result.tables[3].markdown.contains("75"))
        }
    }

    @Test func segmentInfoMergesPageSplitProductTableWithDisjointRowLabels() {
        // 武田型: 製品別売上が改ページで2つの <table> に割れ、列見出し（前年度/当年度）は
        // 同じだが行ラベル（ENTYVIO と免疫グロブリン）は互いに素。別候補のままだと LLM が
        // 片方だけを選ぶ。dedicated タグ経路（allTablesFromHtml）で1表に結合する。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前年度&lt;/td&gt;&lt;td&gt;当年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;消化器系疾患&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;ENTYVIO&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;110&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;消化器系疾患合計&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;110&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前年度&lt;/td&gt;&lt;td&gt;当年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;血漿分画製剤&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;免疫グロブリン&lt;/td&gt;&lt;td&gt;80&lt;/td&gt;&lt;td&gt;90&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;売上収益合計&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;180&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "SegmentInformationIFRSTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            let md = result.tables[0].markdown
            #expect(md.contains("ENTYVIO"))
            #expect(md.contains("消化器系疾患"))
            #expect(md.contains("免疫グロブリン"))
            #expect(md.contains("売上収益合計"))
            #expect(md.contains("180") && md.contains("200"))
        }
    }

    @Test func segmentInfoDoesNotMergeWhenSameRowLabelsRepeatAcrossTables() {
        // 前期/当期で行ラベルが共通の2表は結合しない（小松・キヤノンの分離を守る）。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前年度&lt;/td&gt;&lt;td&gt;当年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;110&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;事業B&lt;/td&gt;&lt;td&gt;50&lt;/td&gt;&lt;td&gt;55&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前年度&lt;/td&gt;&lt;td&gt;当年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;td&gt;210&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;事業B&lt;/td&gt;&lt;td&gt;80&lt;/td&gt;&lt;td&gt;85&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "SegmentInformationIFRSTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables[0].markdown.contains("100"))
            #expect(result.tables[1].markdown.contains("200"))
        }
    }

    @Test func segmentInfoDoesNotMergeWhenOnlyUnitRowMatches() {
        // 単位行だけが共通の前期/当期表は結合しない。期間列（前年度/当年度）が無いと
        // 列構成の根拠が足りない（ニチレイ型の誤結合防止）。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;（単位：百万円）&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;加工食品&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;（単位：百万円）&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;低温物流&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "SegmentInformationIFRSTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
        }
    }

    @Test func segmentInfoMergesPageSplitProductTableOnMixedKeywordPath() {
        // mixed US-GAAP 巨大注記（keywordTablesFromHtml）でも同じ結合が走る。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前年度&lt;/td&gt;&lt;td&gt;当年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;ENTYVIO&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;110&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前年度&lt;/td&gt;&lt;td&gt;当年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;免疫グロブリン&lt;/td&gt;&lt;td&gt;80&lt;/td&gt;&lt;td&gt;90&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;売上収益合計&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;180&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            let md = result.tables[0].markdown
            #expect(md.contains("ENTYVIO") && md.contains("免疫グロブリン") && md.contains("売上収益合計"))
        }
    }

    /// 三菱商事型: 事業グループが列の収益表が改ページで左右に割れ、行ラベルは同じ。
    /// 右表の合計列が左＋右の事業列と一致するとき dedicated 経路で1表に結合する。
    @Test func revenueRecognitionMergesHorizontallySplitBusinessGroupTables() {
        let escaped = mitsubishiStyleSplitPair(
            left: [("地球環境エネルギー", "100", "10", "110"), ("マテリアルソリューション", "200", "5", "205")],
            slc: ("80", "8", "88"),
            power: ("40", "4", "44"),
            subtotal: ("420", "27", "447"),
            other: ("2", "－", "2"),
            adj: ("△2", "－", "△2"),
            consolidated: ("420", "27", "447")
        ) + mitsubishiStyleSplitPair(
            left: [("地球環境エネルギー", "110", "12", "122"), ("マテリアルソリューション", "210", "6", "216")],
            slc: ("90", "9", "99"),
            power: ("45", "5", "50"),
            subtotal: ("455", "32", "487"),
            other: ("3", "－", "3"),
            adj: ("0", "－", "0"),
            consolidated: ("458", "32", "490")
        )
        // 顧客: 100+200+80+40+2-2=420 連結 / 100+200+80+40=420 合計
        // 当期: 110+210+90+45=455 合計、+3+0=458 連結
        let xml = textBlockXml(
            tag: "NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables.map(\.period) == ["前期", "当期"])
            #expect(result.tables[0].markdown.contains("地球環境エネルギー"))
            #expect(result.tables[0].markdown.contains("S.L.C."))
            #expect(result.tables[0].markdown.contains("420"))
            #expect(result.tables[1].markdown.contains("地球環境エネルギー"))
            #expect(result.tables[1].markdown.contains("S.L.C."))
            #expect(result.tables[1].markdown.contains("458"))
        }
    }

    @Test func revenueRecognitionDoesNotMergeHorizontalSplitWhenRowSumsDoNotMatchTotal() {
        // 行ラベル・列の素は三菱商事型だが、右の合計列が右半分だけの小計（オリックスに近い数値）。
        let escaped = mitsubishiStyleSplitPair(
            left: [("地球環境エネルギー", "100", "10", "110"), ("マテリアルソリューション", "200", "5", "205")],
            slc: ("80", "8", "88"),
            power: ("40", "4", "44"),
            subtotal: ("120", "12", "132"),
            other: ("0", "－", "0"),
            adj: ("0", "－", "0"),
            consolidated: ("120", "12", "132")
        )
        let xml = textBlockXml(
            tag: "NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 2)
            #expect(result.tables[0].markdown.contains("地球環境エネルギー"))
            #expect(!result.tables[0].markdown.contains("S.L.C."))
            #expect(result.tables[1].markdown.contains("S.L.C."))
        }
    }

    @Test func segmentInfoMergesHorizontalSplitOnMixedKeywordPath() {
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;"
            + mitsubishiStyleSplitPair(
                left: [("地球環境エネルギー", "100", "10", "110"), ("マテリアルソリューション", "200", "5", "205")],
                slc: ("80", "8", "88"),
                power: ("40", "4", "44"),
                subtotal: ("420", "27", "447"),
                other: ("2", "－", "2"),
                adj: ("△2", "－", "△2"),
                consolidated: ("420", "27", "447")
            )
        let xml = textBlockXml(
            tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            let merged = result.tables.filter {
                $0.markdown.contains("地球環境エネルギー") && $0.markdown.contains("S.L.C.")
            }
            #expect(merged.count == 1)
            #expect(merged[0].markdown.contains("420"))
        }
    }

    /// 左表の事業列と右表（S.L.C. / 電力 / 合計 / その他 / 調整 / 連結金額）の横割れ HTML。
    private func mitsubishiStyleSplitPair(
        left: [(name: String, contract: String, other: String, total: String)],
        slc: (String, String, String),
        power: (String, String, String),
        subtotal: (String, String, String),
        other: (String, String, String),
        adj: (String, String, String),
        consolidated: (String, String, String)
    ) -> String {
        func row(_ cells: [String]) -> String {
            "&lt;tr&gt;" + cells.map { "&lt;td&gt;\($0)&lt;/td&gt;" }.joined() + "&lt;/tr&gt;"
        }
        let leftHeader = [""] + left.map(\.name)
        let leftContract = ["顧客との契約から認識した収益"] + left.map(\.contract)
        let leftOther = ["その他の源泉から認識した収益"] + left.map(\.other)
        let leftTotal = ["合計"] + left.map(\.total)
        let rightHeader = ["", "S.L.C.", "電力ソリューション", "合計", "その他", "調整・消去", "連結金額"]
        let rightContract = ["顧客との契約から認識した収益", slc.0, power.0, subtotal.0, other.0, adj.0, consolidated.0]
        let rightOther = ["その他の源泉から認識した収益", slc.1, power.1, subtotal.1, other.1, adj.1, consolidated.1]
        let rightTotal = ["合計", slc.2, power.2, subtotal.2, other.2, adj.2, consolidated.2]
        return "&lt;div&gt;&lt;table&gt;"
            + row(leftHeader) + row(leftContract) + row(leftOther) + row(leftTotal)
            + "&lt;/table&gt;&lt;/div&gt;"
            + "&lt;div&gt;&lt;table&gt;"
            + row(rightHeader) + row(rightContract) + row(rightOther) + row(rightTotal)
            + "&lt;/table&gt;&lt;/div&gt;"
    }

    @Test func segmentInfoDoesNotChainWhenRowLabelOverlapBelowMinimumCount() {
        // 回帰（2026-07-25）: 行ラベルが2件しか一致しない場合は
        // `Xbrl.noteRowLabelMinOverlapCount`（3）未満のため Jaccard 経路も発火せず、
        // 見出し不一致の表として打ち切られるべき（「収益」「利益」等の一般的な財務語だけが
        // 偶然一致する誤チェーンを防ぐ安全弁）。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;前連結会計年度&lt;/td&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;収益&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;利益&lt;/td&gt;&lt;td&gt;10&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;無関係な注記&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;収益&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;利益&lt;/td&gt;&lt;td&gt;888&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;資産&lt;/td&gt;&lt;td&gt;777&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("100"))
        }
    }

    @Test func segmentInfoDoesNotChainWhenJaccardBelowThresholdDespiteThreeSharedLabels() {
        // 回帰（2026-07-25）: 一致件数が最低件数（3）を満たしていても、
        // 和集合が大きく Jaccard が閾値（0.6）未満なら「同じ開示の続き」とはみなさない。
        let escaped =
            "&lt;p&gt;セグメント情報&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;前連結会計年度&lt;/td&gt;&lt;td&gt;事業A&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;収益&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;利益&lt;/td&gt;&lt;td&gt;10&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;費用&lt;/td&gt;&lt;td&gt;5&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;無関係な注記&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;収益&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;利益&lt;/td&gt;&lt;td&gt;888&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;費用&lt;/td&gt;&lt;td&gt;777&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;資産&lt;/td&gt;&lt;td&gt;666&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;負債&lt;/td&gt;&lt;td&gt;555&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;純資産&lt;/td&gt;&lt;td&gt;444&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            // 交差3件（収益・利益・費用）/ 和集合6件（+資産・負債・純資産）= Jaccard 0.5 (<0.6) → 不一致
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("100"))
        }
    }

    @Test func geographyDoesNotChainAcrossDifferentMetricsSharingSameRegionRowLabels() {
        // 富士フイルム型の回帰（CI parityWithPythonGolden 差分、2026-07-25、S100W3XJ）:
        // 「売上高の地域別内訳」表と「有形固定資産の地域別内訳」表が隣接し、どちらも行ラベルが
        // 地域名（日本・米州・欧州）で一致するため、地域名を行ラベルとして扱うと
        // Jaccard 0.6（交差3件「日本/米州/欧州」÷ 和集合5件「+売上高合計/有形固定資産合計」、
        // 閾値ちょうど）で誤って連結されてしまう（golden は2表のみを期待）。地域名は複数の
        // 異なる指標の開示で使い回されるため、行ラベルの一致シグナルから除外する必要がある。
        let escaped =
            "&lt;p&gt;地域別&lt;/p&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;前連結会計年度&lt;/td&gt;&lt;td&gt;当連結会計年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;1049550&lt;/td&gt;&lt;td&gt;1099302&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;米州&lt;/td&gt;&lt;td&gt;641784&lt;/td&gt;&lt;td&gt;646904&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;欧州&lt;/td&gt;&lt;td&gt;470573&lt;/td&gt;&lt;td&gt;544628&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;売上高合計&lt;/td&gt;&lt;td&gt;2960916&lt;/td&gt;&lt;td&gt;3195828&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;前連結会計年度末&lt;/td&gt;&lt;td&gt;当連結会計年度末&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;385506&lt;/td&gt;&lt;td&gt;408084&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;米州&lt;/td&gt;&lt;td&gt;447731&lt;/td&gt;&lt;td&gt;643690&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;欧州&lt;/td&gt;&lt;td&gt;488537&lt;/td&gt;&lt;td&gt;664752&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;有形固定資産合計&lt;/td&gt;&lt;td&gt;1395735&lt;/td&gt;&lt;td&gt;1786475&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let xml = textBlockXml(tag: "NotesToConsolidatedFinancialStatementsUSGAAPTextBlock", escapedHtml: escaped)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("売上高合計"))
            #expect(!result.tables[0].markdown.contains("有形固定資産"))
        }
    }

    @Test func geographyFallsBackToRevenueDecompositionWhenAreasOnlyHaveNonCurrentAssets() {
        // 日本精工型（S100YFE3）: InformationAboutGeographicalAreas は①売上省略・②非流動資産表のみ。
        // 地域別売上は NotesNetSales の「収益の分解」マトリクス（行=地域、列=事業+合計）にある。
        let areasHtml =
            "&lt;h4&gt;(4) 地域別の情報&lt;/h4&gt;" +
            "&lt;h4&gt;①　外部顧客への売上高&lt;/h4&gt;" +
            "&lt;p&gt;「注記22．売上高」に同様の情報を開示しているため、記載を省略しています。&lt;/p&gt;" +
            "&lt;h4&gt;②　非流動資産&lt;/h4&gt;" +
            "&lt;div&gt;&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前連結会計年度&lt;/td&gt;&lt;td&gt;当連結会計年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;225948&lt;/td&gt;&lt;td&gt;248422&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;米州&lt;/td&gt;&lt;td&gt;32268&lt;/td&gt;&lt;td&gt;38068&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;欧州&lt;/td&gt;&lt;td&gt;55282&lt;/td&gt;&lt;td&gt;63268&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;中国&lt;/td&gt;&lt;td&gt;59998&lt;/td&gt;&lt;td&gt;69105&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;その他アジア&lt;/td&gt;&lt;td&gt;36725&lt;/td&gt;&lt;td&gt;39485&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;合計&lt;/td&gt;&lt;td&gt;410224&lt;/td&gt;&lt;td&gt;458350&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;&lt;/div&gt;"
        let salesHtml =
            "&lt;p&gt;(1) 収益の分解&lt;/p&gt;" +
            "&lt;p&gt;当連結会計年度&lt;/p&gt;" +
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;産業機械&lt;/td&gt;&lt;td&gt;自動車&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;83914&lt;/td&gt;&lt;td&gt;156247&lt;/td&gt;&lt;td&gt;286949&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;米州&lt;/td&gt;&lt;td&gt;65887&lt;/td&gt;&lt;td&gt;91543&lt;/td&gt;&lt;td&gt;183149&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;欧州&lt;/td&gt;&lt;td&gt;58201&lt;/td&gt;&lt;td&gt;32200&lt;/td&gt;&lt;td&gt;126699&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;中国&lt;/td&gt;&lt;td&gt;112245&lt;/td&gt;&lt;td&gt;66949&lt;/td&gt;&lt;td&gt;194490&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;その他アジア&lt;/td&gt;&lt;td&gt;57242&lt;/td&gt;&lt;td&gt;56364&lt;/td&gt;&lt;td&gt;120355&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;合計&lt;/td&gt;&lt;td&gt;377491&lt;/td&gt;&lt;td&gt;403304&lt;/td&gt;&lt;td&gt;911644&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpigp_cor:InformationAboutGeographicalAreasIFRSTextBlock contextRef="CurrentYearDuration">\(areasHtml)</jpigp_cor:InformationAboutGeographicalAreasIFRSTextBlock>
            <jpigp_cor:NotesNetSalesConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">\(salesHtml)</jpigp_cor:NotesNetSalesConsolidatedFinancialStatementsIFRSTextBlock>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(!result.tables.isEmpty)
            #expect(result.tables.allSatisfy { $0.heading == "収益の分解" })
            #expect(result.tables.contains { $0.markdown.contains("911644") })
            #expect(!result.tables.contains { $0.markdown.contains("458350") })
        }
    }

    @Test func geographyKeepsSalesTableAfterUnitRowTable() {
        // クボタ型（S100XR0M）: 売上見出しのあと単位行だけの表が挟まり、
        // その後に売上表が続く。単位表の全文をキャプション候補に混ぜず、売上表を落とさない。
        let html =
            "&lt;h4&gt;外部顧客への売上高&lt;/h4&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;(単位：百万円)&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;" +
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前年度&lt;/td&gt;&lt;td&gt;当年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;632476&lt;/td&gt;&lt;td&gt;685184&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;北米&lt;/td&gt;&lt;td&gt;1272503&lt;/td&gt;&lt;td&gt;1218454&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;欧州&lt;/td&gt;&lt;td&gt;334079&lt;/td&gt;&lt;td&gt;348954&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;計&lt;/td&gt;&lt;td&gt;3016281&lt;/td&gt;&lt;td&gt;3018891&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;" +
            "&lt;h4&gt;非流動資産&lt;/h4&gt;" +
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = textBlockXml(tag: "InformationAboutGeographicalAreasIFRSTextBlock", escapedHtml: html)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.contains { $0.markdown.contains("685184") })
            #expect(!result.tables.contains { $0.markdown.contains("有形固定資産") })
        }
    }

    @Test func geographyKeepsSalesTableAfterAssetTableInSameBlock() {
        // スズキ型（S100W4MT）: 資産表のあとに売上表が続く。全先行キャプションに非流動資産が
        // 残っていても、直近キャプションが売上なら売上表を落とさない。
        let html =
            "&lt;h4&gt;②　非流動資産&lt;/h4&gt;" +
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前期&lt;/td&gt;&lt;td&gt;当期&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;100000&lt;/td&gt;&lt;td&gt;110000&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;合計&lt;/td&gt;&lt;td&gt;200000&lt;/td&gt;&lt;td&gt;220000&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;" +
            "&lt;h4&gt;①　外部顧客への売上高&lt;/h4&gt;" +
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前期&lt;/td&gt;&lt;td&gt;当期&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;1312842&lt;/td&gt;&lt;td&gt;1491008&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;インド&lt;/td&gt;&lt;td&gt;2235205&lt;/td&gt;&lt;td&gt;2447563&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;連結&lt;/td&gt;&lt;td&gt;5357523&lt;/td&gt;&lt;td&gt;5825161&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        let xml = textBlockXml(tag: "InformationAboutGeographicalAreasIFRSTextBlock", escapedHtml: html)
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("1491008"))
            #expect(!result.tables[0].markdown.contains("110000"))
        }
    }

    @Test func geographyDoesNotFallbackToRevenueDecompositionWithoutDedicatedBlockOrOmission() {
        // 地域専用 TextBlock が無く売上省略マーカーも無いときは NotesNetSales へフォールバックしない。
        let salesHtml =
            "&lt;p&gt;(1) 収益の分解&lt;/p&gt;" +
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;産業機械&lt;/td&gt;&lt;td&gt;合計&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;83914&lt;/td&gt;&lt;td&gt;286949&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;米州&lt;/td&gt;&lt;td&gt;65887&lt;/td&gt;&lt;td&gt;183149&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jpigp_cor:NotesNetSalesConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">\(salesHtml)</jpigp_cor:NotesNetSalesConsolidatedFinancialStatementsIFRSTextBlock>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(result.method == "not_found")
            #expect(result.tables.isEmpty)
        }
    }

    @Test func tableHasGeographyRegionLabelsRequiresRowLabelsNotMarkdownSubstring() {
        // 列が地域・行が事業の表は markdown 全体に地域名が含まれても false。
        let transposed = BreakdownTable(
            heading: "収益の分解",
            markdown: """
                |     | 日本    | 米州    |
                |-----|-------|-------|
                | 産業機械 | 100   | 200   |
                | 自動車  | 300   | 400   |
                """,
            period: nil)
        #expect(!BreakdownExtractor.tableHasGeographyRegionLabels(transposed))

        let geographyRows = BreakdownTable(
            heading: "収益の分解",
            markdown: """
                |     | 産業機械 | 合計  |
                |-----|------|-----|
                | 日本  | 100  | 300 |
                | 米州  | 200  | 400 |
                """,
            period: nil)
        #expect(BreakdownExtractor.tableHasGeographyRegionLabels(geographyRows))
    }

    /// 7438: 「地域別」の節（日本・海外）のあとの「財又はサービスの移転時期」の節は落とす。
    @Test func trimAfterRegionSectionDropsTimingRows() {
        let markdown = """
            |     | 産業資材 | 合計 |
            |-----|------|----|
            | 地域別 |      |    |
            | 日本  | 38,997 | 82,583 |
            | 海外  | 287  | 287 |
            | 財又はサービスの移転時期 |      |    |
            | 一時点 | 39,283 | 81,164 |
            | 一定の期間 | 1 | 1,706 |
            | 顧客との契約から生じる収益 | 39,284 | 82,871 |
            """
        let trimmed = BreakdownExtractor.trimAfterRegionSection(markdown)
        let labels = BreakdownExtractor.markdownToGrid(trimmed).map { $0.first ?? "" }
        #expect(labels == ["", "地域別", "日本", "海外"])
        // 「地域別」の行が無い表は変えない。
        let plain = "| | 合計 |\n|---|---|\n| 日本 | 1 |\n| 一時点 | 1 |"
        #expect(BreakdownExtractor.trimAfterRegionSection(plain) == plain)
    }

    /// 3388 / 3553 / 7438: 地域が列に並ぶ1行表、日本・海外の2行。事業の行が複数ある転置形は従来どおり落とす。
    @Test func tableHasGeographyRegionLabelsAcceptsSingleRowHorizontalAndDomesticOverseas() {
        let labeled = BreakdownTable(
            heading: "収益の分解",
            markdown: """
                |     | 日本 | 北米 | その他 | 合計 |
                |-----|----|----|-----|----|
                | 顧客との契約から生じる収益 | 64,944,057 | 7,054,071 | 4,361,876 | 76,360,006 |
                """,
            period: nil)
        #expect(BreakdownExtractor.tableHasGeographyRegionLabels(labeled))
        let unlabeled = BreakdownTable(
            heading: "収益の分解",
            markdown: """
                | 日本 | 中国 | アメリカ | その他 | 合計 |
                |----|----|------|-----|----|
                | 30,900 | 16,049 | 5,049 | 3,818 | 55,816 |
                """,
            period: nil)
        #expect(BreakdownExtractor.tableHasGeographyRegionLabels(unlabeled))
        let domesticOverseas = BreakdownTable(
            heading: "収益の分解",
            markdown: """
                |     | 産業資材 | 合計 |
                |-----|------|----|
                | 日本  | 38,997 | 82,583 |
                | 海外  | 287  | 287 |
                """,
            period: nil)
        #expect(BreakdownExtractor.tableHasGeographyRegionLabels(domesticOverseas))
        let overseasOnly = BreakdownTable(
            heading: "収益の分解",
            markdown: """
                |     | 産業資材 | 合計 |
                |-----|------|----|
                | 海外  | 287  | 287 |
                | 国内  | 100  | 100 |
                """,
            period: nil)
        #expect(!BreakdownExtractor.tableHasGeographyRegionLabels(overseasOnly))
    }

    @Test func segmentInfoPrefersDimensionFactsOverTableWhenBothPresent() throws {
        // 実データ検証の回帰（東京海上・キッコーマン・第一三共、issue調査 2026-07-21）:
        // 専用 TextBlock タグ（`NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock`
        // 等）由来の表と、`OperatingSegmentsAxis` 付き dimension fact の両方が存在する場合、
        // method は決定的な facts を優先する（html_table への表スクレイピングより信頼性が高いため）。
        // ただし tables は破棄せず保持する（facts の正規化が失敗した場合に
        // LLM の表フォールバックへ回せるようにするため）。
        let escapedTable =
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;ダミー&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpigp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpigp/2022-11-01/jpigp_cor">
          <xbrli:context id="CurrentYearDuration_SegmentAMember">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2023-04-01</xbrli:startDate>
              <xbrli:endDate>2024-03-31</xbrli:endDate>
            </xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:SegmentAMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:SalesToExternalCustomersIFRS contextRef="CurrentYearDuration_SegmentAMember" unitRef="JPY" decimals="-6">1000000</jppfs_cor:SalesToExternalCustomersIFRS>
          <jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration_SegmentAMember">\(escapedTable)</jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "xbrl_facts")
            #expect(!result.tables.isEmpty)
            let fact = try #require(result.facts.first)
            #expect(fact.tag == "SalesToExternalCustomersIFRS")
        }
    }

    @Test func segmentInfoPrefersTableWhenDimensionFactsHaveNoRecognizedAmountTag() throws {
        // 実データ回帰（キヤノン・富士フイルム、CI parityWithPythonGolden 差分調査 2026-07-22）:
        // OperatingSegmentsAxis 付き fact が存在しても、それが従業員数・設備投資額等の非売上系
        // タグしかない場合は method を html_table のままにする（facts 優先化により誤って
        // xbrl_facts へ倒れ、golden との method 不一致を起こした回帰の再発防止）。
        let escapedTable =
            "&lt;table&gt;&lt;tr&gt;&lt;td&gt;ダミー&lt;/td&gt;&lt;td&gt;999&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpigp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpigp/2022-11-01/jpigp_cor">
          <xbrli:context id="CurrentYearDuration_SegmentAMember">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2023-04-01</xbrli:startDate>
              <xbrli:endDate>2024-03-31</xbrli:endDate>
            </xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:SegmentAMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:NumberOfEmployees contextRef="CurrentYearDuration_SegmentAMember" unitRef="JPY" decimals="-6">1000</jppfs_cor:NumberOfEmployees>
          <jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration_SegmentAMember">\(escapedTable)</jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(!result.tables.isEmpty)
        }
    }

    @Test func segmentInfoFallsBackToDimensionFacts() throws {
        // TextBlock がない場合は dimension 付き fact にフォールバックする
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)">
          <xbrli:context id="CurrentYearDuration_SegmentAMember">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2023-04-01</xbrli:startDate>
              <xbrli:endDate>2024-03-31</xbrli:endDate>
            </xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:SegmentAMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:NetSales contextRef="CurrentYearDuration_SegmentAMember" unitRef="JPY" decimals="-6">1000000</jppfs_cor:NetSales>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "xbrl_facts")
            #expect(result.tables.isEmpty)
            let fact = try #require(result.facts.first)
            #expect(fact.tag == "NetSales")
            #expect(fact.contextRef == "CurrentYearDuration_SegmentAMember")
            #expect(fact.dimensions == ["OperatingSegmentsAxis": "SegmentAMember"])
            #expect(fact.value == 1_000_000)
            #expect(fact.unitRef == "JPY")
            #expect(fact.decimals == "-6")

            // 事業名 member（SegmentA）は地域軸ではないため geography は not_found のまま
            let geo = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geo.method == "not_found")
        }
    }

    @Test func geographyDoesNotCopyReportableSegmentFactsWhenMembersAreGeographic() throws {
        // 電通型（S100XS0O）: 報告セグメント member が地域名でも geography へコピーしない。
        // 抽出は not_found。公開 geography の same_as: segment は resolver / 分類側
        // （RealXbrlBreakdownResolverTests.dentsuS100XS0OGeographyIsSameAsGeographicSegments）。
        func segmentContext(id: String, member: String) -> String {
            """
            <xbrli:context id="\(id)">
              <xbrli:entity>
                <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E04760</xbrli:identifier>
              </xbrli:entity>
              <xbrli:period>
                <xbrli:startDate>2025-01-01</xbrli:startDate>
                <xbrli:endDate>2025-12-31</xbrli:endDate>
              </xbrli:period>
              <xbrli:scenario>
                <xbrldi:explicitMember dimension="jpcrp_cor:OperatingSegmentsAxis">jpcrp_cor:\(member)</xbrldi:explicitMember>
              </xbrli:scenario>
            </xbrli:context>
            """
        }
        let members = [
            "JapanReportableSegmentMember",
            "AmericasReportableSegmentMember",
            "EMEAReportableSegmentMember",
            "APACReportableSegmentMember",
        ]
        let contexts = members.map { segmentContext(id: "CurrentYearDuration_\($0)", member: $0) }.joined()
        let amounts: [String: Int] = [
            "JapanReportableSegmentMember": 608_310_000_000,
            "AmericasReportableSegmentMember": 369_666_000_000,
            "EMEAReportableSegmentMember": 338_401_000_000,
            "APACReportableSegmentMember": 112_199_000_000,
        ]
        let facts = members.map {
            #"<jpigp_cor:Revenue2IFRS contextRef="CurrentYearDuration_\#($0)" unitRef="JPY" decimals="-6">\#(amounts[$0]!)</jpigp_cor:Revenue2IFRS>"#
        }.joined(separator: "\n")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jpcrp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpcrp/2022-11-01/jpcrp_cor"
            xmlns:jpigp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpigp/2022-11-01/jpigp_cor">
          \(contexts)
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          \(facts)
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let geo = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geo.method == "not_found")
            #expect(geo.tables.isEmpty)
            #expect(geo.facts.isEmpty)
            #expect(
                BreakdownNormalizer.normalize(geo, consolidatedSales: 1_435_245_000_000) == nil)
        }
    }

    @Test func geographyDoesNotUseBusinessReportableSegmentFacts() throws {
        // 事業名の報告セグメントだけがあるときは geography へ流用しない（既存 not_found を壊さない）。
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)">
          <xbrli:context id="CurrentYearDuration_FoodsReportableSegmentMember">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2023-04-01</xbrli:startDate>
              <xbrli:endDate>2024-03-31</xbrli:endDate>
            </xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:FoodsReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:NetSales contextRef="CurrentYearDuration_FoodsReportableSegmentMember" unitRef="JPY" decimals="-6">1000000</jppfs_cor:NetSales>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let geo = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geo.method == "not_found")
            #expect(geo.facts.isEmpty)
        }
    }

    @Test func geographyPrefersDedicatedSalesTablesOverReportableSegmentFallback() {
        // 地域専用注記に売上表があるときは従来どおり html_table を優先し、
        // OperatingSegments の地域セグメント facts へフォールバックしない。
        let areasHtml =
            "&lt;h4&gt;地域ごとの情報&lt;/h4&gt;" +
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;当連結会計年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;米州&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;合計&lt;/td&gt;&lt;td&gt;300&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jpigp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpigp/2022-11-01/jpigp_cor"
            xmlns:jpcrp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpcrp/2022-11-01/jpcrp_cor">
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2025-01-01</xbrli:startDate>
              <xbrli:endDate>2025-12-31</xbrli:endDate>
            </xbrli:period>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_JapanReportableSegmentMember">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2025-01-01</xbrli:startDate>
              <xbrli:endDate>2025-12-31</xbrli:endDate>
            </xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jpcrp_cor:OperatingSegmentsAxis">jpcrp_cor:JapanReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jpigp_cor:InformationAboutGeographicalAreasIFRSTextBlock contextRef="CurrentYearDuration">\(areasHtml)</jpigp_cor:InformationAboutGeographicalAreasIFRSTextBlock>
          <jpigp_cor:Revenue2IFRS contextRef="CurrentYearDuration_JapanReportableSegmentMember" unitRef="JPY" decimals="-6">999</jpigp_cor:Revenue2IFRS>
        </xbrli:xbrl>
        """
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let geo = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geo.method == "html_table")
            #expect(geo.tables.contains { $0.markdown.contains("200") })
            #expect(!geo.facts.contains { $0.value == 999 })
        }
    }

    // MARK: - 収益認識関係（オークマ型: docs/breakdown.md）

    @Test func revenueRecognitionInfoFromTextBlock() {
        let xml = textBlockXml(
            tag: "NotesRevenueRecognitionConsolidatedFinancialStatementsTextBlock",
            escapedHtml: "&lt;table&gt;&lt;tr&gt;&lt;td&gt;ＮＣ旋盤&lt;/td&gt;&lt;td&gt;34304&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count == 1)
            #expect(result.tables[0].markdown.contains("ＮＣ旋盤"))
        }
    }

    /// ブリヂストン・デンソー型: J-GAAP 収益認識関係が stub でも、IFRS「売上収益」注記の表を拾う。
    @Test func revenueRecognitionInfoFromIFRSRevenueTextBlock() {
        let xml = textBlockXml(
            tag: "NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock",
            escapedHtml: "&lt;table&gt;&lt;tr&gt;&lt;td&gt;タイヤ&lt;/td&gt;&lt;td&gt;4137233&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;その他&lt;/td&gt;&lt;td&gt;292863&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables[0].heading == BreakdownExtractor.revenueRecognitionHeading)
            #expect(result.tables[0].markdown.contains("タイヤ"))
        }
    }

    /// 三菱商事型: NotesRevenue2 の事業グループ別「顧客との契約から認識した収益」。
    @Test func revenueRecognitionInfoFromIFRSRevenue2TextBlock() {
        let xml = textBlockXml(
            tag: "NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock",
            escapedHtml: "&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;地球環境エネルギー&lt;/td&gt;&lt;td&gt;マテリアルソリューション&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;顧客との契約から認識した収益&lt;/td&gt;&lt;td&gt;1748741&lt;/td&gt;&lt;td&gt;3978475&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables[0].markdown.contains("地球環境エネルギー"))
            #expect(result.tables[0].markdown.contains("顧客との契約から認識した収益"))
        }
    }

    @Test func customerContractConsolidatedYenPrefersConsolidatedColumnNotTotalRow() {
        let markdown = """
        |  | 地球環境エネルギー | 合計 | その他 | 連結金額 |
        | --- | --- | --- | --- | --- |
        | 顧客との契約から認識した収益 | 1851642 | 13939592 | 8539 | 13948091 |
        | 合計 | 3267295 | 18907496 | 8539 | 18915995 |
        """
        let tables = [
            BreakdownTable(
                heading: BreakdownExtractor.revenueRecognitionHeading,
                markdown: markdown, period: "当期", unitCaption: "百万円"),
        ]
        #expect(
            BreakdownExtractor.customerContractConsolidatedYen(tables: tables)
                == 13_948_091 * Financial.millionYen)
    }

    @Test func customerContractConsolidatedYenIgnoresProductRowSubtotalWithoutConsolidatedColumn() {
        let markdown = """
        |  | 当期 |
        | --- | --- |
        | 家電製品（ディスカウントストア） | 92391 |
        | 顧客との契約から生じる収益 | 2170368 |
        | その他の収益 | 76390 |
        | 外部顧客への売上高 | 2246758 |
        """
        let tables = [
            BreakdownTable(
                heading: BreakdownExtractor.revenueRecognitionHeading,
                markdown: markdown, period: "当期", unitCaption: "百万円"),
        ]
        #expect(BreakdownExtractor.customerContractConsolidatedYen(tables: tables) == nil)
    }

    @Test func customerContractConsolidatedYenScalesOkuAndJuOkuCaptions() {
        let markdown = """
        |  | 地球環境エネルギー | 連結金額 |
        | --- | --- | --- |
        | 顧客との契約から認識した収益 | 100 | 200 |
        """
        let oku = [
            BreakdownTable(
                heading: BreakdownExtractor.revenueRecognitionHeading,
                markdown: markdown, period: "当期", unitCaption: "億円"),
        ]
        let juOku = [
            BreakdownTable(
                heading: BreakdownExtractor.revenueRecognitionHeading,
                markdown: markdown, period: "当期", unitCaption: "十億円"),
        ]
        #expect(BreakdownExtractor.customerContractConsolidatedYen(tables: oku) == 200 * 100_000_000.0)
        #expect(
            BreakdownExtractor.customerContractConsolidatedYen(tables: juOku)
                == 200 * 1_000_000_000.0)
    }

    @Test func customerContractConsolidatedYenCaptionBeatsMillionYenInMarkdown() {
        let markdown = """
        |  | 連結金額 |
        | --- | --- |
        | 顧客との契約から認識した収益 | 200 |
        | 注記 | 百万円は参考 |
        """
        let tables = [
            BreakdownTable(
                heading: BreakdownExtractor.revenueRecognitionHeading,
                markdown: markdown, period: "当期", unitCaption: "億円"),
        ]
        #expect(BreakdownExtractor.customerContractConsolidatedYen(tables: tables) == 200 * 100_000_000.0)
    }

    @Test func customerContractConsolidatedYenReadsConsolidatedColumnFromSecondHeaderRow() {
        let markdown = """
        |  | 前連結会計年度 | 前連結会計年度 | 当連結会計年度 | 当連結会計年度 |
        | --- | --- | --- | --- | --- |
        |  | 地球環境エネルギー | 連結金額 | 地球環境エネルギー | 連結金額 |
        | 顧客との契約から認識した収益 | 100 | 200 | 150 | 300 |
        | 合計 | 110 | 220 | 160 | 320 |
        """
        let tables = [
            BreakdownTable(
                heading: BreakdownExtractor.revenueRecognitionHeading,
                markdown: markdown, period: "当期", unitCaption: "百万円"),
        ]
        #expect(
            BreakdownExtractor.customerContractConsolidatedYen(tables: tables)
                == 300 * Financial.millionYen)
    }

    /// 三菱商事型: セグメント表が売上総利益のみ → Revenue2 の売上相当へ swap。
    @Test func segmentInfoSwapsToRevenue2WhenSegmentTablesLackSalesEquivalent() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)"
            xmlns:jpigp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-04-01</xbrli:startDate><xbrli:endDate>2026-03-31</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <jpcrp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;地球環境&lt;/td&gt;&lt;td&gt;金属資源&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;売上総利益&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpcrp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock>
          <jpigp_cor:NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;地球環境エネルギー&lt;/td&gt;&lt;td&gt;金属資源&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;顧客との契約から認識した収益&lt;/td&gt;&lt;td&gt;1748741&lt;/td&gt;&lt;td&gt;1219000&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpigp_cor:NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        // jpigp namespace: use same as jpcrp for test support if needed
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.first?.heading == BreakdownExtractor.revenueRecognitionHeading)
            let joined = result.tables.map(\.markdown).joined(separator: "\n")
            #expect(joined.contains("顧客との契約から認識した収益"))
            #expect(joined.contains("地球環境エネルギー"))
        }
    }

    /// あおぞら銀行型: サービス毎の経常収益表をセグメント候補の先頭に結合。
    @Test func segmentInfoPrependsProductOrServiceTables() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-04-01</xbrli:startDate><xbrli:endDate>2026-03-31</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <jpcrp_cor:NotesSegmentInformationEtcConsolidatedFinancialStatementsTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;投資銀行&lt;/td&gt;&lt;td&gt;市場国際&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;連結粗利益&lt;/td&gt;&lt;td&gt;100&lt;/td&gt;&lt;td&gt;200&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpcrp_cor:NotesSegmentInformationEtcConsolidatedFinancialStatementsTextBlock>
          <jpcrp_cor:InformationForEachProductOrServiceTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;貸出業務&lt;/td&gt;&lt;td&gt;有価証券投資業務&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;外部顧客に対する経常収益&lt;/td&gt;&lt;td&gt;140937&lt;/td&gt;&lt;td&gt;45600&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpcrp_cor:InformationForEachProductOrServiceTextBlock>
        </xbrli:xbrl>
        """
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.first?.heading == BreakdownExtractor.productOrServiceHeading)
            #expect(result.tables.first?.period == "当期")
            #expect(result.tables.first?.markdown.contains("貸出業務") == true)
            #expect(result.tables.first?.markdown.contains("外部顧客に対する経常収益") == true)
            #expect(BreakdownExtractor.tablesContainSalesEquivalent(result.tables))
        }
    }

    /// エーザイ型: IFRS「主要な製品に関する情報」専用タグを製品・サービス別として先頭結合。
    @Test func segmentInfoPrependsIFRSProductsAndServicesTables() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:jpigp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-04-01</xbrli:startDate><xbrli:endDate>2026-03-31</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;アメリカス&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;外部顧客への売上収益&lt;/td&gt;&lt;td&gt;229238&lt;/td&gt;&lt;td&gt;300440&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock>
          <jpigp_cor:InformationAboutProductsAndServicesIFRSTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;ニューロロジー領域製品&lt;/td&gt;&lt;td&gt;オンコロジー領域製品&lt;/td&gt;&lt;td&gt;その他&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;外部顧客への売上収益&lt;/td&gt;&lt;td&gt;260568&lt;/td&gt;&lt;td&gt;362668&lt;/td&gt;&lt;td&gt;202142&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpigp_cor:InformationAboutProductsAndServicesIFRSTextBlock>
        </xbrli:xbrl>
        """
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.tables.first?.heading == BreakdownExtractor.productOrServiceHeading)
            let joined = result.tables.map(\.markdown).joined(separator: "\n")
            #expect(joined.contains("ニューロロジー領域製品"))
            #expect(joined.contains("オンコロジー領域製品"))
            #expect(BreakdownExtractor.tablesContainSalesEquivalent(result.tables))
        }
    }

    @Test func tablesContainSalesEquivalentDetectsBankAndContractRevenue() {
        #expect(BreakdownExtractor.tablesContainSalesEquivalent([
            BreakdownTable(heading: "x", markdown: "| 実質業務粗利益 | 100 |", period: nil)
        ]))
        #expect(BreakdownExtractor.tablesContainSalesEquivalent([
            BreakdownTable(heading: "x", markdown: "| 顧客との契約から認識した収益 | 100 |", period: nil)
        ]))
        #expect(BreakdownExtractor.tablesContainSalesEquivalent([
            BreakdownTable(heading: "x", markdown: "| 外部顧客からの収益 | 100 |", period: nil)
        ]))
        #expect(!BreakdownExtractor.tablesContainSalesEquivalent([
            BreakdownTable(heading: "x", markdown: "| 売上総利益 | 100 |\n| 純利益 | 50 |", period: nil)
        ]))
    }

    @Test func tablesLookLikeContractBalanceStubDetectsReceivablesWithoutSalesBreakdown() {
        let stub = [
            BreakdownTable(
                heading: "収益認識関係",
                markdown: """
                | | 期首 | 期末 |
                |---|---|---|
                | 顧客との契約から生じた債権 | 1669977 | 1798479 |
                | 契約負債 | 63386 | 61635 |
                """,
                period: nil),
        ]
        #expect(BreakdownExtractor.tablesLookLikeContractBalanceStub(stub))
        #expect(!BreakdownExtractor.tablesLookLikeContractBalanceStub([
            BreakdownTable(
                heading: "収益認識関係",
                markdown: "| ＮＣ旋盤 | 外部顧客への売上高 | 37366 |",
                period: nil),
        ]))
    }

    /// issue #157: 売上マーカー無しでも事業ヒント／数値スケールで実質分解とスタブを区別する。
    @Test func tablesContainSubstantiveRevenueBreakdownDistinguishesDensoFromMercariStub() {
        let segmentSales = [
            BreakdownTable(
                heading: "セグメント情報",
                markdown: """
                | | 日本 | 北米 | 連結 |
                |---|---|---|---|
                | 外部顧客への売上収益 | 3000000 | 1000000 | 4000000 |
                """,
                period: "当期"
            ),
        ]
        // デンソー型: 事業名＋合計のみ（売上マーカー無し）だが売上オーダー
        let densoRR = [
            BreakdownTable(
                heading: "収益認識関係",
                markdown: """
                | | 金額 |
                |---|---|
                | サーマルシステム | 1728469 |
                | パワトレインシステム | 1438591 |
                | 自動車分野計 | 7041252 |
                | 合計 | 7161777 |
                """,
                period: "前期"
            ),
        ]
        #expect(!BreakdownExtractor.tablesContainSalesEquivalent(densoRR))
        #expect(BreakdownExtractor.tablesContainSubstantiveRevenueBreakdown(
            densoRR, relativeTo: segmentSales))

        // メルカリ型: 契約残高のみ（売上オーダー比 ≈ 0.002）
        let mercariRR = [
            BreakdownTable(
                heading: "収益認識関係",
                markdown: """
                | | 当期 |
                |---|---|
                | 顧客との契約から生じた債権 | 7933 |
                | 契約負債 | 2445 |
                """,
                period: "当期"
            ),
        ]
        #expect(!BreakdownExtractor.tablesContainSalesEquivalent(mercariRR))
        #expect(!BreakdownExtractor.tablesContainSubstantiveRevenueBreakdown(
            mercariRR, relativeTo: segmentSales))

        // 売上マーカーがあればヒント無しでも実質分解
        let markedRR = [
            BreakdownTable(
                heading: "収益認識関係",
                markdown: "| 売上収益 | タイヤ | 4137233 |",
                period: "当期"
            ),
        ]
        #expect(BreakdownExtractor.tablesContainSubstantiveRevenueBreakdown(
            markedRR, relativeTo: segmentSales))
    }

    /// 表の外の脚注段落（化工品・多角化等）を収益認識候補の末尾に残す。
    @Test func revenueRecognitionInfoIncludesFootnoteParagraphs() {
        let escaped = """
        &lt;table&gt;&lt;tr&gt;&lt;td&gt;タイヤ(注１)&lt;/td&gt;&lt;td&gt;4137233&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;その他(注２)&lt;/td&gt;&lt;td&gt;292863&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;
        &lt;p&gt;(注１) 「タイヤ」には、当社グループが行っているタイヤ事業及びソリューション事業が含まれております。&lt;/p&gt;
        &lt;p&gt;(注２) 「その他」には、当社グループが行っている化工品・多角化事業等が含まれております。&lt;/p&gt;
        """
        let xml = textBlockXml(
            tag: "NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock",
            escapedHtml: escaped.replacingOccurrences(of: "\n", with: "")
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.count >= 2)
            let joined = result.tables.map(\.markdown).joined(separator: "\n")
            #expect(joined.contains("ソリューション"))
            #expect(joined.contains("化工品"))
            #expect(joined.contains("多角化"))
        }
    }

    @Test func revenueTypeOnlyDecompositionDetectsSumitomoLikeTables() {
        let revenueTypeOnly = [
            BreakdownTable(
                heading: "収益認識関係",
                markdown: """
                | 報告セグメント | 日本 | 北米 | 合計 |
                |---|---|---|---|
                | 製商品の販売 | 98011 | 223338 | 368284 |
                | 知的財産権収入 | 308 | 2064 | 2372 |
                """,
                period: "当期"
            ),
        ]
        #expect(BreakdownExtractor.isRevenueTypeOnlyDecomposition(revenueTypeOnly))

        // エーザイ型: 列見出しが医薬品販売/ライセンス供与（脚注の「ライセンス収入」無しでも種類分解）
        let eisaiTypeOnly = [
            BreakdownTable(
                heading: "収益認識関係",
                markdown: """
                | | 医薬品販売による収益 | ライセンス供与による収益 | 合計 |
                |---|---|---|---|
                | 日本 | 226140 | 1725 | 229238 |
                """,
                period: "当期"
            ),
        ]
        #expect(BreakdownExtractor.isRevenueTypeOnlyDecomposition(eisaiTypeOnly))

        let businessRows = [
            BreakdownTable(
                heading: "収益認識関係",
                markdown: """
                | 区分 | 連結計 |
                |---|---|
                | タイヤ | 4137233 |
                | その他 | 292863 |
                """,
                period: "当期"
            ),
        ]
        #expect(!BreakdownExtractor.isRevenueTypeOnlyDecomposition(businessRows))
    }

    @Test func notFoundWhenNoRevenueRecognitionTextBlock() {
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jppfs_cor:NetSales contextRef="CurrentYearDuration" unitRef="JPY" decimals="-6">1000000</jppfs_cor:NetSales>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(result.method == "not_found")
        }
    }

    /// オークマ型（報告セグメントの member が全て地域名）+ 収益認識関係注記ありの合成 XBRL。
    /// `includeRevenueRecognitionBlock: false` で「見つからない」ケースを作れる。
    private func okumaLikeXml(includeRevenueRecognitionBlock: Bool) -> String {
        let revenueBlock = includeRevenueRecognitionBlock
            ? """
              <jpcrp_cor:NotesRevenueRecognitionConsolidatedFinancialStatementsTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;ＮＣ旋盤&lt;/td&gt;&lt;td&gt;34304&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpcrp_cor:NotesRevenueRecognitionConsolidatedFinancialStatementsTextBlock>
              """
            : ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration_JapanMember">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2023-04-01</xbrli:startDate>
              <xbrli:endDate>2024-03-31</xbrli:endDate>
            </xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:JapanReportableSegmentsMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_AmericasMember">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2023-04-01</xbrli:startDate>
              <xbrli:endDate>2024-03-31</xbrli:endDate>
            </xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:AmericasReportableSegmentsMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity>
              <xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier>
            </xbrli:entity>
            <xbrli:period>
              <xbrli:startDate>2023-04-01</xbrli:startDate>
              <xbrli:endDate>2024-03-31</xbrli:endDate>
            </xbrli:period>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:RevenuesFromExternalCustomers contextRef="CurrentYearDuration_JapanMember" unitRef="JPY" decimals="-6">600000</jppfs_cor:RevenuesFromExternalCustomers>
          <jppfs_cor:RevenuesFromExternalCustomers contextRef="CurrentYearDuration_AmericasMember" unitRef="JPY" decimals="-6">400000</jppfs_cor:RevenuesFromExternalCustomers>
          \(revenueBlock)
        </xbrli:xbrl>
        """
    }

    @Test func segmentInfoSwapsToRevenueRecognitionWhenAxisIsGeography() throws {
        // オークマ型の回帰: 報告セグメントの member が全て地域名（Japan/Americas）だと、
        // 収益認識関係注記に本当の事業別（製品別）データが見つかればそちらを segments として返す。
        let xml = okumaLikeXml(includeRevenueRecognitionBlock: true)
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.facts.isEmpty)
            let table = try #require(result.tables.first)
            #expect(table.markdown.contains("ＮＣ旋盤"))
        }
    }

    /// ブリヂストン型: geography facts + IFRS 売上収益（タイヤ/その他）→ swap。
    @Test func segmentInfoSwapsToIFRSRevenueWhenAxisIsGeography() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration_JapanMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-01-01</xbrli:startDate><xbrli:endDate>2024-12-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:JapanReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_AmericasMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-01-01</xbrli:startDate><xbrli:endDate>2024-12-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:TheAmericasReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-01-01</xbrli:startDate><xbrli:endDate>2024-12-31</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <xbrli:context id="CurrentYearInstant_OtherOperatingSegmentsAxisMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:instant>2024-12-31</xbrli:instant></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:OtherOperatingSegmentsAxisMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <xbrli:unit id="pure"><xbrli:measure>xbrli:pure</xbrli:measure></xbrli:unit>
          <jppfs_cor:RevenuesFromExternalCustomers contextRef="CurrentYearDuration_JapanMember" unitRef="JPY" decimals="-6">600000</jppfs_cor:RevenuesFromExternalCustomers>
          <jppfs_cor:RevenuesFromExternalCustomers contextRef="CurrentYearDuration_AmericasMember" unitRef="JPY" decimals="-6">400000</jppfs_cor:RevenuesFromExternalCustomers>
          <!-- 非金額ファクトが軸判定を壊さないこと（ブリヂストン実データ） -->
          <jpcrp_cor:NumberOfEmployees contextRef="CurrentYearInstant_OtherOperatingSegmentsAxisMember" unitRef="pure" decimals="0">7630</jpcrp_cor:NumberOfEmployees>
          <jpcrp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;タイヤ&lt;/td&gt;&lt;td&gt;4137233&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;その他&lt;/td&gt;&lt;td&gt;292863&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpcrp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.first?.markdown.contains("タイヤ") == true)
        }
    }

    /// 住友ファーマ型: IFRS 売上収益が収益種類（製商品/知的財産）だけのときは swap しない。
    @Test func segmentInfoKeepsGeographyWhenIFRSRevenueIsRevenueTypeOnly() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration_JapanMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-04-01</xbrli:startDate><xbrli:endDate>2025-03-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:JapanReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_AsiaMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-04-01</xbrli:startDate><xbrli:endDate>2025-03-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:AsiaReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-04-01</xbrli:startDate><xbrli:endDate>2025-03-31</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:RevenuesFromExternalCustomers contextRef="CurrentYearDuration_JapanMember" unitRef="JPY" decimals="-6">600000</jppfs_cor:RevenuesFromExternalCustomers>
          <jppfs_cor:RevenuesFromExternalCustomers contextRef="CurrentYearDuration_AsiaMember" unitRef="JPY" decimals="-6">400000</jppfs_cor:RevenuesFromExternalCustomers>
          <jpcrp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;製商品の販売&lt;/td&gt;&lt;td&gt;368284&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;知的財産権収入&lt;/td&gt;&lt;td&gt;2372&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpcrp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "xbrl_facts")
            #expect(result.facts.count == 2)
        }
    }

    /// メルカリ型: 地域 facts + セグメント内の製品マトリクス。RR が契約負債だけの stub なら swap しない。
    @Test func segmentInfoKeepsMarketplaceMatrixWhenRevenueRecognitionIsContractLiabilityStub() throws {
        let segmentTable = """
        &lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;Japan Region&lt;/td&gt;&lt;td&gt;US&lt;/td&gt;&lt;td&gt;連結&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;売上収益&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;Marketplace&lt;/td&gt;&lt;td&gt;111200&lt;/td&gt;&lt;td&gt;36418&lt;/td&gt;&lt;td&gt;147618&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;Fintech&lt;/td&gt;&lt;td&gt;38597&lt;/td&gt;&lt;td&gt;-&lt;/td&gt;&lt;td&gt;38597&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;その他&lt;/td&gt;&lt;td&gt;8&lt;/td&gt;&lt;td&gt;-&lt;/td&gt;&lt;td&gt;6416&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;
        """
        let rrStub = """
        &lt;table&gt;&lt;tr&gt;&lt;td&gt;顧客との契約から生じた債権&lt;/td&gt;&lt;td&gt;7933&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;契約負債&lt;/td&gt;&lt;td&gt;2445&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;
        """
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)"
            xmlns:jpigp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration_JapanRegionMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-07-01</xbrli:startDate><xbrli:endDate>2025-06-30</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:JapanRegionReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_USMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-07-01</xbrli:startDate><xbrli:endDate>2025-06-30</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:USReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2024-07-01</xbrli:startDate><xbrli:endDate>2025-06-30</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:RevenueFromExternalCustomersIFRS contextRef="CurrentYearDuration_JapanRegionMember" unitRef="JPY" decimals="-6">149807000000</jppfs_cor:RevenueFromExternalCustomersIFRS>
          <jppfs_cor:RevenueFromExternalCustomersIFRS contextRef="CurrentYearDuration_USMember" unitRef="JPY" decimals="-6">36418000000</jppfs_cor:RevenueFromExternalCustomersIFRS>
          <jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">\(segmentTable)</jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock>
          <jpigp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">\(rrStub)</jpigp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "xbrl_facts")
            let members = Set(result.facts.compactMap { $0.dimensions["OperatingSegmentsAxis"] })
            #expect(members.contains("JapanRegionReportableSegmentMember"))
            #expect(members.contains("USReportableSegmentMember"))
            let joined = result.tables.map(\.markdown).joined(separator: "\n")
            #expect(joined.contains("Marketplace"))
            #expect(joined.contains("Fintech"))
            #expect(result.tables.first?.heading != BreakdownExtractor.revenueRecognitionHeading)
        }
    }

    /// デンソー型 (issue #157): セグメントに売上マトリクスがあり、RR は事業名＋合計のみ
    /// （売上マーカー無し）でも実質分解なら swap する。メルカリ型スタブ抑止を壊さないこと。
    @Test func segmentInfoSwapsToIFRSRevenueWhenRRHasBusinessRowsWithoutSalesMarkers() throws {
        let segmentTable = """
        &lt;table&gt;&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;日本&lt;/td&gt;&lt;td&gt;北米&lt;/td&gt;&lt;td&gt;連結&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;外部顧客への売上収益&lt;/td&gt;&lt;td&gt;3000000&lt;/td&gt;&lt;td&gt;1000000&lt;/td&gt;&lt;td&gt;4000000&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;
        """
        let densoLikeRR = """
        &lt;table&gt;&lt;tr&gt;&lt;td&gt;サーマルシステム&lt;/td&gt;&lt;td&gt;1728469&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;パワトレインシステム&lt;/td&gt;&lt;td&gt;1438591&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;モビリティエレクトロニクス&lt;/td&gt;&lt;td&gt;2017304&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;合計&lt;/td&gt;&lt;td&gt;7161777&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;
        """
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)"
            xmlns:jpigp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration_JapanMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-04-01</xbrli:startDate><xbrli:endDate>2026-03-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:JapanReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_NorthAmericaMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-04-01</xbrli:startDate><xbrli:endDate>2026-03-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jppfs_cor:OperatingSegmentsAxis">jppfs_cor:NorthAmericaReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-04-01</xbrli:startDate><xbrli:endDate>2026-03-31</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jppfs_cor:RevenueFromExternalCustomersIFRS contextRef="CurrentYearDuration_JapanMember" unitRef="JPY" decimals="-6">3000000000000</jppfs_cor:RevenueFromExternalCustomersIFRS>
          <jppfs_cor:RevenueFromExternalCustomersIFRS contextRef="CurrentYearDuration_NorthAmericaMember" unitRef="JPY" decimals="-6">1000000000000</jppfs_cor:RevenueFromExternalCustomersIFRS>
          <jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">\(segmentTable)</jpigp_cor:NotesSegmentInformationConsolidatedFinancialStatementsIFRSTextBlock>
          <jpigp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">\(densoLikeRR)</jpigp_cor:NotesRevenueConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let rr = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: dir)
            #expect(rr.method == "html_table")
            #expect(!BreakdownExtractor.tablesContainSalesEquivalent(rr.tables))

            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            #expect(result.tables.first?.heading == BreakdownExtractor.revenueRecognitionHeading)
            let joined = result.tables.map(\.markdown).joined(separator: "\n")
            #expect(joined.contains("サーマル"))
            #expect(joined.contains("パワトレイン"))
            #expect(joined.contains("モビリティ"))
        }
    }

    @Test func segmentInfoKeepsProductTablesWhenGeographyAxisAndRevenueRecognitionIsContractStub() throws {
        // 電通型（issue #163）: 報告セグメントは Japan/Americas/EMEA/APAC の地域軸だが、
        // 製品・サービス別表はセグメント注記側（InformationAboutProductsAndServicesIFRS）にある。
        // 実データでは売上語が表キャプションにあり markdown セルには出ない（広告業/情報サービス業の
        // 列ヘッダ表）。RR（NotesRevenue2）は契約残高スタブのみ。APAC 追加で isGeographyAxis=true
        // でも製品表を RR スタブへ swap しないこと。オークマの RR swap は別途維持する。
        let productHtml =
            "&lt;p&gt;製品及びサービスの区分ごとの外部顧客からの収益は、以下のとおりであります。&lt;/p&gt;" +
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;前連結会計年度&lt;/td&gt;&lt;td&gt;当連結会計年度&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;広告業&lt;/td&gt;&lt;td&gt;1277680&lt;/td&gt;&lt;td&gt;1290840&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;情報サービス業&lt;/td&gt;&lt;td&gt;131986&lt;/td&gt;&lt;td&gt;144075&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;合計&lt;/td&gt;&lt;td&gt;1410961&lt;/td&gt;&lt;td&gt;1435245&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        // 実データ同様、契約債権残高は製品別合計と同規模（scale 判定だけではスタブ判定できない）
        let rrStubHtml =
            "&lt;table&gt;" +
            "&lt;tr&gt;&lt;td&gt;&lt;/td&gt;&lt;td&gt;期首残高&lt;/td&gt;&lt;td&gt;期末残高&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;顧客との契約から生じた債権&lt;/td&gt;&lt;td&gt;1669977&lt;/td&gt;&lt;td&gt;1798479&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;契約資産&lt;/td&gt;&lt;td&gt;19459&lt;/td&gt;&lt;td&gt;22824&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;tr&gt;&lt;td&gt;契約負債&lt;/td&gt;&lt;td&gt;63386&lt;/td&gt;&lt;td&gt;61635&lt;/td&gt;&lt;/tr&gt;" +
            "&lt;/table&gt;"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jpcrp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpcrp/2022-11-01/jpcrp_cor"
            xmlns:jpigp_cor="http://disclosure.edinet-fsa.go.jp/taxonomy/jpigp/2022-11-01/jpigp_cor">
          <xbrli:context id="CurrentYearDuration">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E04760</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-01-01</xbrli:startDate><xbrli:endDate>2025-12-31</xbrli:endDate></xbrli:period>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_JapanReportableSegmentMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E04760</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-01-01</xbrli:startDate><xbrli:endDate>2025-12-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jpcrp_cor:OperatingSegmentsAxis">jpcrp_cor:JapanReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:context id="CurrentYearDuration_APACReportableSegmentMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E04760</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-01-01</xbrli:startDate><xbrli:endDate>2025-12-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jpcrp_cor:OperatingSegmentsAxis">jpcrp_cor:APACReportableSegmentMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jpigp_cor:Revenue2IFRS contextRef="CurrentYearDuration_JapanReportableSegmentMember" unitRef="JPY" decimals="-6">608310000000</jpigp_cor:Revenue2IFRS>
          <jpigp_cor:Revenue2IFRS contextRef="CurrentYearDuration_APACReportableSegmentMember" unitRef="JPY" decimals="-6">112199000000</jpigp_cor:Revenue2IFRS>
          <jpigp_cor:InformationAboutProductsAndServicesIFRSTextBlock contextRef="CurrentYearDuration">\(productHtml)</jpigp_cor:InformationAboutProductsAndServicesIFRSTextBlock>
          <jpigp_cor:NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock contextRef="CurrentYearDuration">\(rrStubHtml)</jpigp_cor:NotesRevenue2ConsolidatedFinancialStatementsIFRSTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.tables.first?.heading == BreakdownExtractor.productOrServiceHeading)
            #expect(result.tables.contains { $0.markdown.contains("広告業") })
            // セル内に売上マーカーが無くても製品表を保持（キャプション側の語だけでは足りない実データ）
            #expect(!BreakdownExtractor.tablesContainSalesEquivalent(result.tables))
            #expect(!result.tables.contains { $0.heading == BreakdownExtractor.revenueRecognitionHeading })
            #expect(!result.tables.contains { $0.markdown.contains("契約負債") })

            // 報告セグメント facts は geography にコピーしない。関連情報の地域表が無ければ空。
            let geo = BreakdownExtractor.extractGeographyInfo(xbrlDir: dir)
            #expect(geo.method == "not_found")
            #expect(geo.facts.isEmpty)
        }
    }

    @Test func segmentInfoKeepsGeographyFactsWhenRevenueRecognitionNotFound() throws {
        // 収益認識関係注記が見つからない場合は、表示が消える(not_found)のではなく
        // 元の地域別 xbrl_facts をそのまま維持する（未検証企業での誤判定時の regression 回避）。
        let xml = okumaLikeXml(includeRevenueRecognitionBlock: false)
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "xbrl_facts")
            #expect(result.facts.count == 2)
            let members = result.facts.compactMap { $0.dimensions["OperatingSegmentsAxis"] }.sorted()
            #expect(members == ["AmericasReportableSegmentsMember", "JapanReportableSegmentsMember"])
        }
    }

    @Test func segmentInfoFallsBackToRevenueRecognitionWhenSegmentsNotFound() throws {
        // 東京エレクトロン型: 単一セグメントで報告セグメント事実が無く not_found だが、
        // 収益認識関係に製品・サービス別（新規装置等）があればそちらを segments として返す。
        let xml = textBlockXml(
            tag: "NotesRevenueRecognitionConsolidatedFinancialStatementsTextBlock",
            escapedHtml: "&lt;table&gt;&lt;tr&gt;&lt;td&gt;新規装置&lt;/td&gt;&lt;td&gt;1817250&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;フィールドソリューション他&lt;/td&gt;&lt;td&gt;626282&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        )
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            let markdown = try #require(result.tables.first?.markdown)
            #expect(markdown.contains("新規装置"))
            #expect(markdown.contains("フィールドソリューション他"))
        }
    }

    @Test func segmentInfoSwapsToRevenueRecognitionWhenDimensionFactsAreNonRevenue() throws {
        // ZOZO型の回帰（issue #137、実データ検証2026-07-26）: セグメント注記自体は
        // 単一セグメントで表を持たず、OperatingSegmentsAxis 付き fact も CapEx/R&D 等の
        // 非売上系タグしか無い。旧実装はここで method="xbrl_facts"（非売上 facts）を返してしまい、
        // shouldPreferRevenueRecognition の swap 条件（method=="not_found" 必須）に届かず、
        // 収益認識関係注記にある本物の事業別売上表（ZOZOTOWN事業等）を見失っていた。
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearDuration_CorporateSharedMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:startDate>2025-04-01</xbrli:startDate><xbrli:endDate>2026-03-31</xbrli:endDate></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jpcrp_cor:OperatingSegmentsAxis">jpcrp_cor:CorporateSharedMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="JPY"><xbrli:measure>iso4217:JPY</xbrli:measure></xbrli:unit>
          <jpcrp_cor:CapitalExpendituresOverviewOfCapitalExpendituresEtc contextRef="CurrentYearDuration_CorporateSharedMember" unitRef="JPY" decimals="-6">7050000000</jpcrp_cor:CapitalExpendituresOverviewOfCapitalExpendituresEtc>
          <jpcrp_cor:NotesRevenueRecognitionConsolidatedFinancialStatementsTextBlock contextRef="CurrentYearDuration">&lt;table&gt;&lt;tr&gt;&lt;td&gt;ZOZOTOWN事業&lt;/td&gt;&lt;td&gt;157416&lt;/td&gt;&lt;/tr&gt;&lt;tr&gt;&lt;td&gt;広告事業&lt;/td&gt;&lt;td&gt;11884&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;</jpcrp_cor:NotesRevenueRecognitionConsolidatedFinancialStatementsTextBlock>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "html_table")
            let markdown = try #require(result.tables.first?.markdown)
            #expect(markdown.contains("ZOZOTOWN事業"))
            #expect(markdown.contains("広告事業"))
        }
    }

    @Test func segmentInfoIsNotFoundWhenDimensionFactsAreNonRevenueAndNoRevenueRecognition() throws {
        // 上のテストの対照: 収益認識関係注記も無い場合は、非売上系 facts を method="xbrl_facts" として
        // 誤って「見つかった」扱いにせず not_found にする（classifyNotApplicableReason が
        // 単一セグメント診断に到達できるようにするため）。
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xbrli:xbrl
            xmlns:xbrli="\(XBRLTestSupport.nsXbrli)"
            xmlns:xbrldi="http://xbrl.org/2006/xbrldi"
            xmlns:jppfs_cor="\(XBRLTestSupport.nsJppfs)"
            xmlns:jpcrp_cor="\(XBRLTestSupport.nsJpcrp)">
          <xbrli:context id="CurrentYearInstant_ReportableSegmentsMember">
            <xbrli:entity><xbrli:identifier scheme="http://disclosure.edinet-fsa.go.jp">E12345</xbrli:identifier></xbrli:entity>
            <xbrli:period><xbrli:instant>2026-02-28</xbrli:instant></xbrli:period>
            <xbrli:scenario>
              <xbrldi:explicitMember dimension="jpcrp_cor:OperatingSegmentsAxis">jpcrp_cor:ReportableSegmentsMember</xbrldi:explicitMember>
            </xbrli:scenario>
          </xbrli:context>
          <xbrli:unit id="pure"><xbrli:measure>pure</xbrli:measure></xbrli:unit>
          <jpcrp_cor:NumberOfEmployees contextRef="CurrentYearInstant_ReportableSegmentsMember" unitRef="pure" decimals="0">6788</jpcrp_cor:NumberOfEmployees>
        </xbrli:xbrl>
        """
        try XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "not_found")
            #expect(result.tables.isEmpty)
            #expect(result.facts.isEmpty)
        }
    }

    @Test func detectSingleSegmentDisclosureFindsIFRSVariantTag() {
        // ベイカレント・JPX型の回帰（issue #137、実データ検証2026-07-26）: IFRS filer は
        // サフィックス付きの専用タグ（...SingleSegmentIFRS）を使う。J-GAAP版のみを見ていた
        // 旧実装ではこの2社の単一セグメント開示を検知できなかった。
        let xml = textBlockXml(
            tag: "DescriptionOfFactThatCompanysBusinessComprisesSingleSegmentIFRS",
            escapedHtml: "当社グループは、金融商品取引所事業の単一セグメントであるため、記載を省略しております。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let disclosure = BreakdownExtractor.detectSingleSegmentDisclosure(xbrlDir: dir)
            #expect(disclosure == "当社グループは、金融商品取引所事業の単一セグメントであるため、記載を省略しております。")
        }
    }

    @Test func detectSingleSegmentDisclosureFindsProductServiceMarker() {
        // 資生堂型の回帰（実データ検証2026-07-26）: 専用タグを使わず、IFRS方式のセグメント注記
        // 「(4) 製品及びサービスに関する情報」内の説明文だけで記載省略を述べる。地域区分の
        // xbrl_facts（method=xbrl_facts）を別途持つため、専用タグ限定・method=="not_found"限定
        // の旧実装ではF判定に到達できなかった。
        let xml = textBlockXml(
            tag: "InformationAboutProductsAndServicesIFRSTextBlock",
            escapedHtml: "化粧品事業の外部顧客への売上高が連結損益計算書上の「売上高」のほとんどを占めているため、記載を省略します。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let disclosure = BreakdownExtractor.detectSingleSegmentDisclosure(xbrlDir: dir)
            #expect(disclosure == "化粧品事業の外部顧客への売上高が連結損益計算書上の「売上高」のほとんどを占めているため、記載を省略します。")
        }
    }

    @Test func detectSingleSegmentDisclosureIgnoresProductServiceBlockWithRealTable() {
        // エーザイ型の回帰防止: 同じタグ（InformationAboutProductsAndServicesIFRSTextBlock）に
        // 実際の製品別売上表がある場合は記載省略ではないため、表を持つブロックは対象外にする。
        let xml = textBlockXml(
            tag: "InformationAboutProductsAndServicesIFRSTextBlock",
            escapedHtml:
                "&lt;table&gt;&lt;tr&gt;&lt;td&gt;ニューロロジー領域製品&lt;/td&gt;&lt;td&gt;260568&lt;/td&gt;&lt;/tr&gt;&lt;/table&gt;"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(BreakdownExtractor.detectSingleSegmentDisclosure(xbrlDir: dir) == nil)
        }
    }

    @Test func detectSingleSegmentDisclosureIgnoresIdenticalToSegmentBoilerplate() {
        // パナソニックHD・富士通型の回帰防止（監査指摘・実データ検証2026-07-26、EDINETキャッシュ
        // 157社: 194ブロック中145件が「記載を省略」に一致・59社中51社が実際は多セグメント企業）。
        // 「製品及びサービスの区分が報告セグメントと同一のため記載を省略」は複数セグメントを持つ
        // 企業の定型文であり、単一セグメント開示省略（F）とは意味が逆。マーカーだけでなく
        // 「報告セグメントと同一」等の除外語も必須にして誤検出を防ぐ。
        let xml = textBlockXml(
            tag: "InformationAboutProductsAndServicesIFRSTextBlock",
            escapedHtml: "当社の製品及びサービスの類型は各報告セグメントと同一となるため、記載を省略しております。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(BreakdownExtractor.detectSingleSegmentDisclosure(xbrlDir: dir) == nil)
        }
    }

    @Test func detectSingleSegmentDisclosureIgnoresOmissionMarkerWithoutConcentrationWord() {
        // マーカー「記載を省略」だけでは不十分（除外語にも該当しないが単一/集中を示す語も無い）
        // ケースを not_found 相当として弾く回帰防止。
        let xml = textBlockXml(
            tag: "InformationAboutProductsAndServicesIFRSTextBlock",
            escapedHtml: "重要性が乏しいため、記載を省略しております。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(BreakdownExtractor.detectSingleSegmentDisclosure(xbrlDir: dir) == nil)
        }
    }

    // MARK: - toDictionary（JSON 出力）

    @Test func toDictionarySerializesWithOptionalKeysOmitted() throws {
        let result = ExtractedBreakdown(
            method: "html_table",
            tables: [
                BreakdownTable(heading: "セグメント情報", markdown: "| A |", period: "当期"),
                BreakdownTable(heading: "セグメント情報", markdown: "| B |", period: nil),
            ],
            facts: [
                BreakdownFact(
                    tag: "NetSales", contextRef: "ctx", dimensions: ["Axis": "Member"],
                    value: 100, label: nil, unitRef: nil, decimals: nil
                ),
            ]
        )
        let dict = result.toDictionary()
        #expect(JSONSerialization.isValidJSONObject(dict))

        let tables = try #require(dict["tables"] as? [[String: Any]])
        #expect(tables[0]["period"] as? String == "当期")
        #expect(tables[1]["period"] == nil)  // nil は出力しない（Python NotRequired と同じ）
        #expect(tables[0]["unitCaption"] == nil)
        #expect(tables[1]["unitCaption"] == nil)
        #expect(tables[0]["periodBasis"] == nil)
        #expect(tables[1]["periodBasis"] == nil)

        let facts = try #require(dict["facts"] as? [[String: Any]])
        #expect(facts[0]["label"] == nil)
        #expect(facts[0]["value"] as? Double == 100)
    }

    @Test func notFoundWhenNoSegmentData() {
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jppfs_cor:NetSales contextRef="CurrentYearDuration" unitRef="JPY" decimals="-6">1000000</jppfs_cor:NetSales>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let result = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
            #expect(result.method == "not_found")
            #expect(result.tables.isEmpty)
            #expect(result.facts.isEmpty)
        }
    }

    @Test func detectSingleSegmentDisclosureFindsDedicatedTag() {
        // 千葉銀行型の回帰（issue調査 2026-07-21）: 単一セグメントのため記載省略の旨は
        // EDINET/JPCRP タクソノミの専用タグ（TextBlockではない）で開示される。
        let xml = textBlockXml(
            tag: "DescriptionOfFactThatCompanysBusinessComprisesSingleSegment",
            escapedHtml: "当行グループは、銀行業の単一セグメントであるため、記載を省略しております。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let disclosure = BreakdownExtractor.detectSingleSegmentDisclosure(xbrlDir: dir)
            #expect(disclosure == "当行グループは、銀行業の単一セグメントであるため、記載を省略しております。")
        }
    }

    @Test func detectSingleSegmentDisclosureReturnsNilWhenTagAbsent() {
        let xml = XBRLTestSupport.makeXbrlDuration(
            """
            <jppfs_cor:NetSales contextRef="CurrentYearDuration" unitRef="JPY" decimals="-6">1000000</jppfs_cor:NetSales>
            """
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            #expect(BreakdownExtractor.detectSingleSegmentDisclosure(xbrlDir: dir) == nil)
        }
    }

    // MARK: - classifyNotApplicableReason（issue #130、E/F判定の検知結果明示化）

    /// E判定: 報告セグメントが地域別のみ（オークマ型 member 構成）の xbrl_facts は geographyOnly。
    @Test func classifyNotApplicableReasonDetectsGeographyOnly() {
        let segments = ExtractedBreakdown(
            method: "xbrl_facts",
            tables: [],
            facts: [
                BreakdownFact(
                    tag: "RevenuesFromExternalCustomers",
                    contextRef: "CurrentYearDuration_JapanReportableSegmentsMember",
                    dimensions: ["OperatingSegmentsAxis": "JapanReportableSegmentsMember"],
                    value: 61_753_000_000, label: nil, unitRef: "JPY", decimals: "-6"
                ),
                BreakdownFact(
                    tag: "RevenuesFromExternalCustomers",
                    contextRef: "CurrentYearDuration_AmericasReportableSegmentsMember",
                    dimensions: ["OperatingSegmentsAxis": "AmericasReportableSegmentsMember"],
                    value: 63_016_000_000, label: nil, unitRef: "JPY", decimals: "-6"
                ),
            ]
        )
        XBRLTestSupport.withXbrlDir(nil) { dir in
            let reason = BreakdownExtractor.classifyNotApplicableReason(
                segments: segments, consolidatedSales: 124_769_000_000, xbrlDir: dir)
            #expect(reason == .geographyOnly)
        }
    }

    /// 資生堂型の回帰（実データ検証2026-07-26）: 地域区分の xbrl_facts（geographyOnly の条件を満たす）
    /// と単一セグメント開示省略の説明文が両方存在する場合、より具体的な signal である
    /// singleSegmentDisclosed（F）を優先する。
    @Test func classifyNotApplicableReasonPrefersSingleSegmentDisclosedOverGeographyOnly() {
        let segments = ExtractedBreakdown(
            method: "xbrl_facts",
            tables: [],
            facts: [
                BreakdownFact(
                    tag: "RevenuesFromExternalCustomers",
                    contextRef: "CurrentYearDuration_JapanReportableSegmentsMember",
                    dimensions: ["OperatingSegmentsAxis": "JapanReportableSegmentsMember"],
                    value: 61_753_000_000, label: nil, unitRef: "JPY", decimals: "-6"
                ),
                BreakdownFact(
                    tag: "RevenuesFromExternalCustomers",
                    contextRef: "CurrentYearDuration_AmericasReportableSegmentsMember",
                    dimensions: ["OperatingSegmentsAxis": "AmericasReportableSegmentsMember"],
                    value: 63_016_000_000, label: nil, unitRef: "JPY", decimals: "-6"
                ),
            ]
        )
        let xml = textBlockXml(
            tag: "InformationAboutProductsAndServicesIFRSTextBlock",
            escapedHtml: "化粧品事業の外部顧客への売上高が連結損益計算書上の「売上高」のほとんどを占めているため、記載を省略します。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let reason = BreakdownExtractor.classifyNotApplicableReason(
                segments: segments, consolidatedSales: 124_769_000_000, xbrlDir: dir)
            #expect(reason == .singleSegmentDisclosed)
        }
    }

    /// F判定: セグメント注記自体が無く（not_found）、単一セグメント開示省略の専用タグがあれば
    /// singleSegmentDisclosed。
    @Test func classifyNotApplicableReasonDetectsSingleSegmentDisclosed() {
        let segments = ExtractedBreakdown(method: "not_found", tables: [], facts: [])
        let xml = textBlockXml(
            tag: "DescriptionOfFactThatCompanysBusinessComprisesSingleSegment",
            escapedHtml: "当行グループは、銀行業の単一セグメントであるため、記載を省略しております。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let reason = BreakdownExtractor.classifyNotApplicableReason(
                segments: segments, consolidatedSales: 1_000_000, xbrlDir: dir)
            #expect(reason == .singleSegmentDisclosed)
        }
    }

    /// 地域軸でも単一セグメント開示でもない not_found は unknown（要調査）。
    @Test func classifyNotApplicableReasonFallsBackToUnknown() {
        let segments = ExtractedBreakdown(method: "not_found", tables: [], facts: [])
        XBRLTestSupport.withXbrlDir(nil) { dir in
            let reason = BreakdownExtractor.classifyNotApplicableReason(
                segments: segments, consolidatedSales: 1_000_000, xbrlDir: dir)
            #expect(reason == .unknown)
        }
    }

    /// issue #135: html_table 経由で LLM が「地域別のみ」と判定した場合（method=="html_table"
    /// のため xbrl_facts 経路の判定は効かない）でも、llmHint 経由で geographyOnly を拾えること。
    @Test func classifyNotApplicableReasonDetectsGeographyOnlyFromLlmHint() {
        let segments = ExtractedBreakdown(
            method: "html_table",
            tables: [BreakdownTable(heading: "収益認識関係", markdown: "| 地域 | 金額 |", period: "当期")],
            facts: [])
        XBRLTestSupport.withXbrlDir(nil) { dir in
            let reason = BreakdownExtractor.classifyNotApplicableReason(
                segments: segments, consolidatedSales: 1_000_000, xbrlDir: dir,
                llmHint: "geography_only")
            #expect(reason == .geographyOnly)
        }
    }

    /// llmHint が geography_only 以外（"other" 等）のときは既存の判定（今回は unknown）へ
    /// フォールバックする。LLM の "other" 判定を無条件に geographyOnly 扱いしないことの回帰防止。
    @Test func classifyNotApplicableReasonIgnoresNonGeographyLlmHint() {
        let segments = ExtractedBreakdown(
            method: "html_table",
            tables: [BreakdownTable(heading: "セグメント情報", markdown: "| 製品 | 金額 |", period: "当期")],
            facts: [])
        XBRLTestSupport.withXbrlDir(nil) { dir in
            let reason = BreakdownExtractor.classifyNotApplicableReason(
                segments: segments, consolidatedSales: 1_000_000, xbrlDir: dir, llmHint: "other")
            #expect(reason == .unknown)
        }
    }

    /// 東京エレクトロン型: 単一セグメント省略の文言があっても、製品別 html_table があれば F にしない。
    /// F は needs_review=false の not_applicable になり再試行されない。
    @Test func classifyNotApplicableReasonLeavesUnknownWhenSingleSegmentTextAndTablesExist() {
        let segments = ExtractedBreakdown(
            method: "html_table",
            tables: [BreakdownTable(
                heading: BreakdownExtractor.revenueRecognitionHeading,
                markdown: "| 新規装置 | 1817250 |\n| フィールドソリューション他 | 626282 |",
                period: "当期")],
            facts: [])
        let xml = textBlockXml(
            tag: "DescriptionOfFactThatCompanysBusinessComprisesSingleSegment",
            escapedHtml: "半導体製造装置の単一セグメントであるため、記載を省略しております。"
        )
        XBRLTestSupport.withXbrlDir(xml) { dir in
            let reason = BreakdownExtractor.classifyNotApplicableReason(
                segments: segments, consolidatedSales: 2_443_533_000_000, xbrlDir: dir)
            #expect(reason == .unknown)
        }
    }

    /// 前期表のあとに（注）段落と第84期の期見出しを挟んで当期表が続く。当期にセグメントが増えて
    /// 見出し行は一致しないが、行ラベルが同じなので同じ開示の続きとして当期表も拾う。
    /// 原本の第83期・第84期の表から資産等の行を除き、当期に1列足した形。
    // source: code=6645 fy_end=2021-03-31 doc_id=S100LLFL page=132 field=product_service.IAB
    @Test func currentTableAfterFootnotesFollowsPriorTable() {
        let html = """
            <p>セグメント情報</p>
            <p>第83期（自　2019年４月１日　至　2020年３月31日）　(単位：百万円)</p>
            <table>
              <tr><td></td><td>IAB</td><td>EMC</td><td>計</td><td>連結</td></tr>
              <tr><td>①　外部顧客に対する売上高</td><td>352,762</td><td>88,357</td><td>441,119</td><td>441,119</td></tr>
              <tr><td>②　セグメント間の内部売上高</td><td>5,120</td><td>44,061</td><td>49,181</td><td>－</td></tr>
              <tr><td>セグメント利益</td><td>53,595</td><td>918</td><td>54,513</td><td>54,513</td></tr>
            </table>
            <p>（注）１　セグメント間の内部取引における価額は、外部顧客との取引価額に準じています。</p>
            <p>２　「消去調整他」には、配賦不能費用、セグメント間の内部取引消去などが含まれています。</p>
            <p>３　環境事業のSSBへの移管およびバックライト事業の収束により、第84期より、「その他」の事業セグメントを「SSB」の事業セグメントおよび「消去調整他」に含め、IAB、EMC、SSB、HCBの４セグメントで開示しています。これに伴い、第83期を新管理区分に組み替えて表示しています。</p>
            <p>第84期（自　2020年４月１日　至　2021年３月31日）　(単位：百万円)</p>
            <table>
              <tr><td></td><td>IAB</td><td>EMC</td><td>SSB</td><td>計</td><td>連結</td></tr>
              <tr><td>①　外部顧客に対する売上高</td><td>346,446</td><td>86,028</td><td>95,663</td><td>528,137</td><td>528,137</td></tr>
              <tr><td>②　セグメント間の内部売上高</td><td>5,029</td><td>43,327</td><td>8,994</td><td>57,350</td><td>－</td></tr>
              <tr><td>セグメント利益</td><td>58,793</td><td>2,962</td><td>5,693</td><td>67,448</td><td>67,448</td></tr>
            </table>
            """
        let tables = BreakdownExtractor.keywordTablesFromHtml(
            html, keywords: ["セグメント情報"], headingLikeOnly: true, fiscalYearEnd: "2021-03-31")
        #expect(tables.count == 2)
        let periods: [String?] = tables.map(\.period)
        #expect(periods.contains("当期"))
        #expect(tables.contains { $0.markdown.contains("346,446") || $0.markdown.contains("346446") })
    }
}
