// geography（地域別情報）の html_table を、決定論の表構造チェック + Jev の列選択で
// BreakdownSnapshot へ正規化する。Chat Completions は使わない。
// 表構造は収益認識と同じ候補列。Jev は当期の全社（または合計）金額列だけを選ぶ。
// 行・単位・うち内数・脚注はコードが組む。
// 親地域に（うち〜）が重なった列は親を segment として残し、うちは subtotal 明細にする。
// 列 Choice と最終判定は N 回並列（JevChoiceAggregate）。一致は confident（生 confidence
// の 0.5 ゲートは使わない）。不一致・成功不足は needs_review（公開面 fail-closed）。
// 行を組んだあと Jev 第二パスで最終判定する。一致した confident wrong は NR。
// 低確信 NR は一致した confident correct かつハードガード無しのときだけ回復する。
// 分母整合は既存の llm_row_sum_mismatch。アンカーは損益計算書売上、無ければ表の総合計。
// 同じ表の内部小計では満たさない。95–105% の外は NR（correct では覆さない）。
// 遡及修正で PL と表の計が食い違うときは IS（提出時点の報告ベース）をアンカーにする。
// 表の計が完全でも IS の外なら NR（6758 の比較年度）。当期が一致する提出は公開する。
// 横並び地域表の列0が日本など地域名なら金額列にする（8518）。合計列だけを Jev に出す。
// 表 markdown が reviewMarkdownLimit 字で切れたときは table_truncated を渡し、correct 回復はしない。
// docs/breakdown.md。BreakdownNormalizer.swift（xbrl_facts 経路）とは別経路。

import Foundation

/// LLM がどの表・どの期間列・どの単位を採用したかの監査情報（目視検証用）。
/// `BreakdownSnapshot` 自体（xbrl_facts 経路と共有する契約型）は汚さず、別チャネルで返す。
/// product_service 軸の正規化器（`RevenueTableColumnNormalizer` 等）と共有する型。
struct LLMBreakdownAudit {
    var sourceTableIndex: Int?
    var periodColumn: String?
    var unit: String
    /// 表がそもそも事業別/製品別の利益情報を含んでいたか。`BreakdownRow.profit == nil` だけでは
    /// 「未開示（確認済み）」と「LLM の見落とし」を区別できないため独立して持つ。
    /// geography 軸（本ファイル）は利益比較の対象外のため常に false。
    var profitDisclosed: Bool
    var notes: String
    /// `applicable=false` のときの理由種別（`geography_only` | `other`）。product_service 軸の
    /// 正規化器（`SegmentInfoLLMNormalizer`）のみが設定する
    /// （issue #135: html_table経由でLLMが地域別のみと判定したケースをE判定として拾うため）。
    /// `applicable=true` のときは無視されるフィールドのため nil のままでよい。
    var notApplicableReason: String? = nil
    /// 収益分解の列選択など、Jev を使ったときの監査。無い経路は nil。
    var jev: SegmentNoteJevAuditPayload? = nil
    /// 収益分解の列選択 Jev。`jev` は後段のセグメント注記判断で上書きされる。
    var columnJev: SegmentNoteJevAuditPayload? = nil
}

struct GeographyExtractionReviewRow: Equatable, Sendable {
    var label: String
    var amountMillionYen: Double
    var rowKind: String
}

struct GeographyReviewPeriodColumn: Equatable, Sendable {
    var key: String
    var header: String
    var priorOnly: Bool
    var amounts: [String: Double]
}

protocol GeographyExtractionReviewing: Sendable {
    func reviewExtractedGeography(
        rows: [GeographyExtractionReviewRow],
        tableMarkdown: String,
        heading: String,
        caption: String?,
        warnings: [String],
        needsReview: Bool,
        periodColumns: [GeographyReviewPeriodColumn],
        tableTruncated: Bool,
        docID: String,
        consolidatedSalesMillionYen: Double?
    ) async -> SegmentNoteConsultedChoice
}

enum GeographyBreakdownLLMNormalizer {

    /// 当期の地域表が無く前期の表だけのときの監査メモ（正当な not_found）。
    static let priorPeriodTablesOnlyNote = "prior_period_tables_only"

    /// 分母整合性チェックの許容範囲。xbrl_facts 経路と同じ 0.95...1.05。
    /// キヤノン地域別注記の計 vs 連結売上 ≈ 2.5% 差は帯の内側。
    private static let denominatorTolerance = 0.95...1.05
    /// 単位推定だけ従来どおり広め。分母整合の帯を単位判定に使わない。
    private static let unitScaleTolerance = 0.90...1.10

    /// geography の ExtractedBreakdown（html_table）と連結外部売上から BreakdownSnapshot を組み立てる。
    /// 列が選べない・非該当・パース不能の場合は snapshot=nil。
    static func normalize(
        _ result: ExtractedBreakdown,
        consolidatedSales: Double?,
        decider: any RevenueTableColumnDeciding,
        fiscalYearEnd: String?,
        docID: String,
        salesLabel: String? = nil
    ) async -> (snapshot: BreakdownSnapshot?, audit: LLMBreakdownAudit?) {
        // 純収益（金融費用控除後）の表で「収益合計…：」「税引前当期純利益：」等の指標セクションが
        // 縦に積まれたもの（野村 S100YC5C［地域別情報］）は、最初の売上相当セクションだけを残す。
        var result = result
        result.tables = result.tables.map { table in
            var copy = table
            copy.markdown = trimToSalesMetricSection(table.markdown)
            return copy
        }
        guard !result.tables.isEmpty,
              let consolidatedSales, consolidatedSales != 0 else { return (nil, nil) }

        var parsed = RevenueTableCandidates.parse(tables: result.tables)
            .map(collapsingSingleYearHeader)
        var nestedHeaderNotes: [String] = []
        if let headerDecider = decider as? any NestedGeographyHeaderDeciding {
            let resolved = await NestedGeographyHeaderJevPicker.resolve(
                tables: parsed, decider: headerDecider, docID: docID)
            parsed = resolved.tables
            nestedHeaderNotes = resolved.notes
        }
        let columns = RevenueTableCandidates.amountColumns(in: parsed)
        guard !columns.isEmpty else { return (nil, nil) }

        let afterFilters = dropAssetTables(
            dropProductGeographyMatricesWhenSimpleExists(
                dropNonGeographyTables(
                    SegmentInfoLLMNormalizer.dropPriorEraTables(
                        parsed, among: parsed, fiscalYearEnd: fiscalYearEnd)
                )
            )
        )
        let currentGeography = afterFilters.filter { $0.period != "前期" }
        // 前期 TextBlock に当期行がある表（1887 S100YXXI / 4568 S100YEY0）は落とさない。
        // 前期だけの地域表は当期内訳に使わない（2146 S100YKK1 / 1968 S100TU63）。
        let priorWithCurrentRow = afterFilters.filter {
            $0.period == "前期" && tableHasCurrentPeriodRow($0)
        }
        if currentGeography.isEmpty, afterFilters.contains(where: { $0.period == "前期" }),
           priorWithCurrentRow.isEmpty
        {
            // 当期は本邦90％等で表が無く、前期の表だけ残る（6706 S100YH6S）。列を選ぶ前に
            // 決まる正当な欠測なので audit を返し、呼び出し側で not_found にする（unknown で再試行しない）。
            return (nil, LLMBreakdownAudit(
                sourceTableIndex: nil, periodColumn: nil, unit: "", profitDisclosed: false,
                notes: priorPeriodTablesOnlyNote))
        }
        let scopedTables =
            currentGeography.isEmpty
            ? (priorWithCurrentRow.isEmpty ? afterFilters : priorWithCurrentRow)
            : currentGeography
        let scopedColumns = columns.filter { column in
            scopedTables.contains { $0.tableIndex == column.tableIndex }
        }
        let tablesForChoice = scopedTables.isEmpty ? parsed : scopedTables
        let columnsForChoice = scopedColumns.isEmpty ? columns : scopedColumns
        let offered = dropColumnsContradictingConsolidatedSales(
            offeredColumns(columnsForChoice, tables: tablesForChoice),
            tables: tablesForChoice, consolidatedSales: consolidatedSales)
        let offeredTables = tablesForChoice.filter { table in
            offered.contains { $0.tableIndex == table.tableIndex }
        }
        guard !offered.isEmpty else { return (nil, nil) }

        let columnSamples = await sampleColumnChoices(
            decider: decider, columns: offered, tables: offeredTables,
            fiscalYearEnd: fiscalYearEnd, docID: docID)
        let columnAggregate = JevChoiceAggregate.combine(
            columnSamples.map(JevChoiceAggregate.fromColumn))
        let choice = JevChoiceAggregate.columnChoice(from: columnAggregate)
        let resolved = RevenueTableColumnNormalizer.resolveSelection(choice, columns: offered)
        let columnJev = jevPayload(
            docID: docID, samples: columnSamples, aggregate: columnAggregate)
        let pNoneNote = choice.pNone.map { String($0) } ?? "nil"
        let medianNote = columnAggregate.probability.map { String($0) } ?? "nil"
        var notes =
            "jev_column=\(choice.selected ?? "nil") samples=\(columnSamples.count) \(columnAggregate.outcome.rawValue) median=\(medianNote) p_none=\(pNoneNote)"
        if let resolved, resolved.forceReview {
            notes += " overridden=\(resolved.key)"
        }
        if !nestedHeaderNotes.isEmpty {
            notes += " nested_header=\(nestedHeaderNotes.joined(separator: ","))"
        }
        var audit = LLMBreakdownAudit(
            sourceTableIndex: nil, periodColumn: resolved?.key ?? choice.selected, unit: "",
            profitDisclosed: false, notes: notes, jev: columnJev, columnJev: columnJev)

        guard let resolved else { return (nil, audit) }
        guard let selectedColumn = columns.first(where: { $0.key == resolved.key }),
              let selectedTable = parsed.first(where: { $0.tableIndex == selectedColumn.tableIndex })
        else { return (nil, audit) }

        // 解けなかった入れ子見出しは、値を取る表にあるときだけ要確認にする
        // （小松 S100YD25 の延滞債権の表のように、使わない表の見出しで地域別を隠さない）。
        let nestedHeaderNeedsReview = !selectedTable.unresolvedNestedGeographyHeaders.isEmpty
        let wholeCompanyColumn = preferredWholeCompanyColumn(
            selectedTable, selected: selectedColumn.column)
        let regionCols = regionColumnCount(selectedTable)
        var built: [RevenueTableCandidates.BuiltRow] = []
        var transposedWhole: Double?
        if regionCols >= 2 {
            let transposed = RevenueTableCandidates.transposeMetricRow(
                table: selectedTable, wholeCompanyColumn: wholeCompanyColumn,
                geographySales: true)
            built = dropNonGeographyMetricRows(transposed.rows)
            transposedWhole = transposed.wholeCompanyAmount
        } else {
            (built, _) = RevenueTableCandidates.buildRows(
                table: selectedTable, column: wholeCompanyColumn, applyParallelDimension: false,
                keepOfWhichPartials: true)
            built = dropNonGeographyMetricRows(built)
            if built.isEmpty {
                let transposed = RevenueTableCandidates.transposeMetricRow(
                    table: selectedTable, wholeCompanyColumn: wholeCompanyColumn,
                    geographySales: true)
                built = dropNonGeographyMetricRows(transposed.rows)
                transposedWhole = transposed.wholeCompanyAmount
            }
        }
        if built.isEmpty {
            stampJev(&audit, applied: false, needsReview: true)
            return (nil, audit)
        }

        let columnUncertain = !columnAggregate.isConfident
        let priorPeriod = (
            selectedTable.period == "前期" && !tableHasCurrentPeriodRow(selectedTable)
        ) || RevenueTableColumnNormalizer.isPriorOnlyColumn(
            selectedColumn, table: selectedTable)
        var warnings: [String] = []
        var needsReview =
            columnUncertain || resolved.forceReview || priorPeriod || nestedHeaderNeedsReview
        switch columnAggregate.outcome {
        case .disagreement:
            warnings.append(warningColumnSampleDisagreement)
        case .insufficient:
            warnings.append(warningColumnSampleInsufficient)
        case .allFailed, .agreed:
            break
        }
        if resolved.forceReview {
            warnings.append(RevenueTableColumnNormalizer.warningNoneOfTheseOverridden)
        }
        if priorPeriod { warnings.append(warningPriorPeriodColumn) }
        if nestedHeaderNeedsReview { warnings.append(warningNestedGeographyHeaderUnresolved) }

        let tableTotalAmount = RevenueTableCandidates.tableTotal(
            table: selectedTable, column: wholeCompanyColumn)?.amount
        let scaleRef = transposedWhole
            ?? tableTotalAmount
            ?? built.filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
                .reduce(0) { $0 + $1.amount }
        let declaredUnit = inferredDeclaredUnit(
            tableTotal: scaleRef == 0 ? nil : scaleRef,
            consolidatedSales: consolidatedSales)
        let scale = BreakdownLLMAmountScale.scaling(
            declaredUnit: declaredUnit,
            tables: result.tables,
            sourceTableIndex: selectedTable.tableIndex,
            rawAmounts: built.map(\.amount),
            consolidatedSales: consolidatedSales
        )
        BreakdownLLMAmountScale.applyPublicFlags(
            scale, needsReview: &needsReview, warnings: &warnings)
        let unitMultiplier = scale.multiplier

        var strippedFootnotes: [String] = []
        var rows: [BreakdownRow] = []
        for row in built {
            if row.rowKind == "subtotal", let category = row.category, !category.isEmpty {
                let group = stripGeographyLabelFootnotes(
                    stripStackedOfWhichAnnotation(row.categoryGroup))
                let child = stripGeographyLabelFootnotes(category)
                rows.append(BreakdownRow(
                    labelRaw: child,
                    amount: row.amount * unitMultiplier,
                    share: nil,
                    profit: nil,
                    rowKind: "subtotal",
                    categoryGroup: group,
                    category: child
                ))
                continue
            }
            let rawLabel = geographyPublishedLabel(row)
            let label = stripGeographyLabelFootnotes(rawLabel)
            if label != rawLabel {
                strippedFootnotes.append("\(rawLabel)→\(label)")
            }
            rows.append(BreakdownRow(
                labelRaw: label,
                amount: row.amount * unitMultiplier,
                share: nil,
                profit: nil,
                rowKind: geographyRowKind(label: label, fallback: row.rowKind)
            ))
        }
        appendSubtotalRows(
            from: selectedTable, column: wholeCompanyColumn, multiplier: unitMultiplier,
            into: &rows, strippedFootnotes: &strippedFootnotes)

        if !strippedFootnotes.isEmpty {
            let suffix = "label_footnotes_stripped: " + strippedFootnotes.joined(separator: "; ")
            notes = notes.isEmpty ? suffix : notes + " / " + suffix
            audit.notes = notes
        }

        rows = keepOfWhichSubsetAsSubtotals(rows)
        rows = dropCoarseOverseasWhenFinerRegionsExist(rows)
        rows = rows.filter { row in
            guard row.rowKind == "segment" else { return true }
            if RevenueTableCandidates.isPeriodHeadingLabel(row.labelRaw) { return false }
            if row.labelRaw.contains("金額") { return false }
            if RevenueTableCandidates.isGeographySalesMetricLabel(row.labelRaw),
               !looksLikeGeographyLabel(row.labelRaw)
                && !row.labelRaw.contains("その他の地域") && !row.labelRaw.contains("その他地域")
            {
                return false
            }
            return true
        }
        rows = dropDuplicateSegmentLabels(rows)
        rows = dropMismatchedSubtotals(rows)
        rows = demotingDoubleCountedRows(
            rows, targets: [tableTotalAmount.map { $0 * unitMultiplier }, consolidatedSales])

        if extractedMatchesPriorYearColumn(
            rows: rows, table: selectedTable, selectedColumn: selectedColumn,
            multiplier: unitMultiplier)
        {
            needsReview = true
            if !warnings.contains(warningPriorPeriodColumn) {
                warnings.append(warningPriorPeriodColumn)
            }
        } else if extractedMismatchesSelectedColumn(
            rows: rows, table: selectedTable, selectedColumn: selectedColumn,
            multiplier: unitMultiplier)
        {
            // 組立額が選んだ列のセルに無いとき。原本 S100XRTH の当期は 155,330。
            // 本番 137,712 は訂正 130 S100YTNF の当期列であり、原本表へ載せると不一致。
            needsReview = true
            if !warnings.contains(warningSelectedColumnMismatch) {
                warnings.append(warningSelectedColumnMismatch)
            }
        }

        if extractedSubtotalsMismatch(rows) {
            needsReview = true
            warnings.append(subtotalMismatchWarning)
        }

        let segmentLabels = rows.filter { $0.rowKind == "segment" }.map(\.labelRaw)
        // 国名だけの表（ブラジル・ガイアナなど）は地域語を含まないので、地理の辞書でも判定する。
        let hasGeographyLikeLabel = segmentLabels.contains { label in
            Xbrl.segmentGeographyLabelKeywordsJa.contains { label.contains($0) }
                || isDictionaryCountryName(label)
        }
        if !hasGeographyLikeLabel {
            needsReview = true
            warnings.append("geography_label_mismatch")
        }

        let segmentSum = rows.filter { $0.rowKind == "segment" }.reduce(0.0) { $0 + $1.amount }
        let reconcilingSum = rows.filter { $0.rowKind == "reconciling" }.reduce(0.0) { $0 + $1.amount }
        let internalSum = segmentSum + reconcilingSum
        let segmentShare = segmentSum / consolidatedSales

        var denominator = consolidatedSales
        var denominatorTag = "income_statement.sales"
        let fromPublishedSubtotals = tableGrandTotalAmount(
            rows: rows, transposedWhole: transposedWhole, unitMultiplier: unitMultiplier,
            netRevenueTable: gridHasNetRevenueCell(selectedTable.grid))
        let fromTableTotal = tableTotalAmount.map { $0 * unitMultiplier }
        let tableGrandTotal: Double? = {
            switch (fromPublishedSubtotals, fromTableTotal) {
            case let (row?, table?): return max(row, table)
            case let (row?, nil): return row
            case let (nil, table?): return table
            default: return nil
            }
        }()
        let publishedCoversGrandTotal = tableGrandTotal.map {
            denominatorTolerance.contains(internalSum / $0)
        } ?? false

        // 公開分母の同一報告ベース切替は表の総合計だけ。公開行に近い内部小計では満たさない。
        if let grand = tableGrandTotal, grand != 0, publishedCoversGrandTotal {
            let isGap = relativeGap(internalSum, consolidatedSales)
            let tableGap = relativeGap(internalSum, grand)
            let closerThanSales = isGap > sameBasisGapFloor && tableGap + 1e-12 < isGap
            if !denominatorTolerance.contains(segmentShare) || closerThanSales {
                denominator = grand
                denominatorTag = "llm_table_subtotal"
                warnings.append("llm_denominator_from_internal_subtotal")
            }
        }

        // 既存の分母整合。アンカーは損益計算書売上、無ければ表の総合計。
        // 経常収益／営業収益／保険収益（売上高と並ぶ営業収益トップラインを含む）は表の総合計。
        if let anchor = coverageCheckAnchor(
            table: selectedTable, consolidatedSales: consolidatedSales,
            tableGrandTotal: tableGrandTotal, salesLabel: salesLabel), anchor != 0
        {
            // 調整額（reconciling）があるときは、地域の和に足した値が合計と照らす対象。
            let coverageShare = (segmentSum + reconcilingSum) / anchor
            if !denominatorTolerance.contains(coverageShare) {
                needsReview = true
                if !warnings.contains("llm_row_sum_mismatch") {
                    warnings.append("llm_row_sum_mismatch")
                }
            }
        } else if tableUsesNonSalesRevenueLine(selectedTable)
            || isNonSalesRevenueLabel(salesLabel)
        {
            let suffix = "coverage_anchor=skipped_non_sales_line"
            notes = notes.isEmpty ? suffix : notes + " / " + suffix
            audit.notes = notes
        }

        let rowsWithShare = rows.map { row -> BreakdownRow in
            var copy = row
            copy.share = copy.amount / denominator
            return copy
        }

        audit.sourceTableIndex = selectedTable.tableIndex
        audit.periodColumn = selectedColumn.key
        audit.unit = scale.headerToken ?? selectedTable.unitCaption ?? ""
        stampJev(&audit, applied: columnAggregate.isConfident, needsReview: needsReview)

        var snapshot = BreakdownSnapshot(
            axis: "geography",
            denominator: denominator,
            denominatorTag: denominatorTag,
            rows: rowsWithShare,
            sourceKind: "html_table",
            needsReview: needsReview,
            warnings: warnings
        )
        if let reviewer = decider as? any GeographyExtractionReviewing {
            (snapshot, audit) = await applyFinalReview(
                snapshot: snapshot, audit: audit, table: selectedTable,
                reviewer: reviewer, docID: docID,
                consolidatedSales: consolidatedSales)
        }
        return (snapshot, audit)
    }

    /// 純収益（金融費用控除後）の表見出し・行ラベル。証券業（野村）の注記表だけに出る。
    /// product_service の期間積み上げ表（StackedSegmentPnLNormalizer）も同じ判定を使う。
    static func isNetRevenueCell(_ text: String) -> Bool {
        let compact = text.filter { !$0.isWhitespace }
        return compact.contains("金融費用控除後")
    }

    /// 表のどこかに純収益（金融費用控除後）のセルがあるか。指標セクションの切り詰め・
    /// 「連結」総合計・分母の表総合計切替は、この表に限る（他社の表は従来どおり）。
    static func gridHasNetRevenueCell(_ grid: [[String]]) -> Bool {
        grid.contains { row in row.contains(where: isNetRevenueCell) }
    }

    /// 指標セクション見出し行（「収益合計（金融費用控除後）(1)：」「税引前当期純利益（△損失）：」）。
    /// 非空セルが1つだけ・数値なし・末尾がコロンで、指標語を含む行。
    private static func metricSectionHeader(_ row: [String]) -> String? {
        let nonEmpty = row.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard nonEmpty.count == 1, let cell = nonEmpty.first,
              XBRLUtils.parseHtmlNumber(cell) == nil
        else { return nil }
        let compact = cell.filter { !$0.isWhitespace }
        guard compact.hasSuffix("：") || compact.hasSuffix(":") else { return nil }
        let metricWords = ["収益", "売上", "利益", "損失", "資産"]
        return metricWords.contains(where: compact.contains) ? compact : nil
    }

    /// 純収益（金融費用控除後）の表で、指標セクションが2つ以上縦に積まれたものを、最初の売上相当
    /// セクション（収益／売上を含み、利益・損失・資産を含まない見出し）だけに切り詰める。
    /// 該当しない表（純収益セルの無い表を含む）は markdown をそのまま返す。
    /// 後続セクション（税引前当期純利益 等）の「連結」行を売上の小計として拾わない。
    /// IFRS の「売上収益：」「非流動資産：」積み上げ表（リコー S100YBFF）は対象外。
    static func trimToSalesMetricSection(_ markdown: String) -> String {
        let grid = BreakdownExtractor.markdownToGrid(markdown)
        guard gridHasNetRevenueCell(grid) else { return markdown }
        let headers = grid.indices.compactMap { i in metricSectionHeader(grid[i]).map { (i, $0) } }
        guard headers.count >= 2 else { return markdown }
        guard let k = headers.firstIndex(where: { _, label in
            (label.contains("収益") || label.contains("売上"))
                && !label.contains("利益") && !label.contains("損失") && !label.contains("資産")
        }) else { return markdown }
        let start = headers[k].0
        let end = k + 1 < headers.count ? headers[k + 1].0 : grid.count
        let section = Array(grid[start..<end])
        let numericRows = section.filter { row in
            row.contains { XBRLUtils.parseHtmlNumber($0) != nil }
        }
        guard numericRows.count >= 2 else { return markdown }
        let preamble = Array(grid[..<headers[0].0])
        return BreakdownExtractor.gridToMarkdown(preamble + section)
    }

    /// 抽出済み subtotal が segment / reconciling の一部の和と一致しないときの警告。
    /// 公開面は `needs_review` で隠す。
    static let subtotalMismatchWarning = "subtotal_mismatch"
    /// Jev 最終判定が公開行を誤りとしたとき。公開面は `needs_review` で隠す。
    static let warningFinalReviewWrong = "jev_final_review_wrong"
    /// 前期列の金額を当期として組んだとき。公開面は `needs_review`。最終判定の correct では覆さない。
    static let warningPriorPeriodColumn = "geography_prior_period_column"
    /// 表の総合計の方が損益計算書売上より明らかに近いときの同一報告ベース切替。
    private static let sameBasisGapFloor = 0.05
    /// 組んだ金額が選んだ当期列と一致しないとき。最終判定の correct では覆さない。
    static let warningSelectedColumnMismatch = "geography_selected_column_mismatch"
    /// 列サンプルが同じ selected に揃わないとき。最終判定の correct では覆さない。
    static let warningColumnSampleDisagreement = JevDecision.warningSampleDisagreement
    /// 列サンプルの成功が足りないとき。最終判定の correct では覆さない。
    static let warningColumnSampleInsufficient = JevDecision.warningSampleInsufficient
    /// 入れ子見出しの Jev が合意できないとき。最終判定の correct では覆さない。
    static let warningNestedGeographyHeaderUnresolved =
        NestedGeographyHeaderJevPicker.warningUnresolved
    static let reviewCorrect = "correct"
    static let reviewWrong = "wrong"
    static let reviewOptions = [reviewCorrect, reviewWrong]
    static let reviewMarkdownLimit = 8_000

    static func clippedReviewMarkdown(_ raw: String) -> (text: String, truncated: Bool) {
        if raw.count <= reviewMarkdownLimit { return (raw, false) }
        return (String(raw.prefix(reviewMarkdownLimit)), true)
    }

    /// 小計・分母・ラベル・単位・列サンプル不一致のハードガード。最終判定の correct では覆さない。
    static func hasHardGuardWarnings(_ warnings: [String]) -> Bool {
        warnings.contains(subtotalMismatchWarning)
            || warnings.contains("llm_row_sum_mismatch")
            || warnings.contains("geography_label_mismatch")
            || warnings.contains(breakdownWarningLLMUnitUnresolved)
            || warnings.contains(warningPriorPeriodColumn)
            || warnings.contains(warningSelectedColumnMismatch)
            || warnings.contains(warningColumnSampleDisagreement)
            || warnings.contains(warningColumnSampleInsufficient)
            || warnings.contains(warningNestedGeographyHeaderUnresolved)
    }

    static func relativeGap(_ amount: Double, _ reference: Double) -> Double {
        guard reference != 0 else { return .infinity }
        return abs(amount - reference) / abs(reference)
    }

    /// 表の総合計ラベル（計／合計）。小計・海外計は総合計ではない。
    /// 素の「連結」は純収益（金融費用控除後）の表でだけ総合計とみなす（野村: 地域行の総合計「連　結」）。
    static func isTableGrandTotalLabel(_ label: String, netRevenueTable: Bool = false) -> Bool {
        let compact = RevenueTableCandidates.compactCell(label)
        if compact.contains("小計") { return false }
        if compact == "海外計" || compact == "海外合計" { return false }
        if netRevenueTable, compact.filter({ !$0.isWhitespace }) == "連結" { return true }
        return compact == "計" || compact == "合計" || compact == "連結合計"
            || compact == "連結計" || compact == "売上高合計" || compact == "総合計"
            || compact == "連結売上高" || compact == "連結売上"
    }

    /// 表の総合計（計／合計。公開行に近い内部小計ではない）。
    static func tableGrandTotalAmount(
        rows: [BreakdownRow],
        transposedWhole: Double?,
        unitMultiplier: Double,
        netRevenueTable: Bool = false
    ) -> Double? {
        let subtotals = rows.filter { $0.rowKind == "subtotal" && $0.amount > 0 }
        let grandLabeled = subtotals.filter {
            isTableGrandTotalLabel($0.labelRaw, netRevenueTable: netRevenueTable)
        }
        // 公開行に合う内部小計へフォールバックしない（計が subtotal_mismatch で落ちたあとの小計）。
        let fromRows = grandLabeled.max(by: { $0.amount < $1.amount })?.amount
        let fromTransposed: Double? = {
            guard let transposedWhole, transposedWhole != 0 else { return nil }
            return transposedWhole * unitMultiplier
        }()
        switch (fromRows, fromTransposed) {
        case let (row?, transposed?): return max(row, transposed)
        case let (row?, nil): return row
        case let (nil, transposed?): return transposed
        default: return nil
        }
    }

    /// 分母整合のアンカー。損益計算書売上があればそれ、無ければ表の総合計。
    /// 経常収益／営業収益／保険収益の表、および PL ラベルがそれら（売上高と営業収益が
    /// 並ぶときはトップラインの営業収益）のときは表の総合計を先に使う。
    /// 遡及修正で表の計と IS がずれても IS を維持する（3382 の穴を内部小計で塞がない。
    /// 6758 の比較年度は表の計が完全でも報告ベースが違うので NR）。
    static func coverageCheckAnchor(
        table: RevenueTableCandidates.ParsedTable,
        consolidatedSales: Double,
        tableGrandTotal: Double?,
        salesLabel: String? = nil
    ) -> Double? {
        if tableUsesNonSalesRevenueLine(table) || isNonSalesRevenueLabel(salesLabel) {
            if let tableGrandTotal, tableGrandTotal != 0 { return tableGrandTotal }
            return nil
        }
        if consolidatedSales != 0 { return consolidatedSales }
        if let tableGrandTotal, tableGrandTotal != 0 { return tableGrandTotal }
        return nil
    }

    /// 損益計算書の売上ラベルが経常収益／営業収益／保険収益のとき。
    static func isNonSalesRevenueLabel(_ label: String?) -> Bool {
        guard let label else { return false }
        return label.contains("経常収益") || label.contains("営業収益")
            || label.contains("保険収益") || label == "営業収入" || label == "営業総収入"
    }

    /// 銀行・保険など、地理注記の行が売上高ではなく経常収益／営業収益／保険収益のとき。
    /// 証券業の「収益合計（金融費用控除後）」（純収益。損益計算書の収益合計＝総額とは基準が違う）
    /// も同じく表の総合計をアンカーにする（野村 S100YC5C: 収益合計の下に「金融費用控除後」の純収益行がある表）。
    static func tableUsesNonSalesRevenueLine(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Bool {
        if gridHasNetRevenueCell(table.grid) {
            return true
        }
        let labels = [table.heading, table.precedingCaption ?? ""]
            + Array(table.columnHeaders.values)
            + table.items.map(\.label) + table.totals.map(\.label)
        return labels.contains { label in
            let compact = RevenueTableCandidates.compactCell(label)
            return compact.contains("経常収益") || compact.contains("営業収益")
                || compact.contains("保険収益")
        }
    }

    /// 組んだ金額が当期列ではなく、同じ表の前期列と一致するとき。
    /// 列キーが当期でもセルが前期なら公開しない。
    static func extractedMatchesPriorYearColumn(
        rows: [BreakdownRow],
        table: RevenueTableCandidates.ParsedTable,
        selectedColumn: RevenueTableCandidates.AmountColumn,
        multiplier: Double
    ) -> Bool {
        let segments = rows.filter { $0.rowKind == "segment" }
        guard !segments.isEmpty else { return false }
        let priorColumns = RevenueTableCandidates.amountColumns(in: [table]).filter {
            $0.column != selectedColumn.column
                && RevenueTableColumnNormalizer.isPriorOnlyColumn($0, table: table)
        }
        guard !priorColumns.isEmpty else { return false }
        if amountsMatchColumn(
            segments, table: table, column: selectedColumn.column, multiplier: multiplier)
        {
            return false
        }
        return priorColumns.contains {
            amountsMatchColumn(segments, table: table, column: $0.column, multiplier: multiplier)
        }
    }

    /// 選んだ列に同じラベルがあるのに金額が違うとき（原本 120 の 155,330 列へ訂正 130 の 137,712 を載せた形）。
    /// 同一ラベルが売上と資産で二度出る表は、どれか1つの出現に一致すれば足りる。
    static func extractedMismatchesSelectedColumn(
        rows: [BreakdownRow],
        table: RevenueTableCandidates.ParsedTable,
        selectedColumn: RevenueTableCandidates.AmountColumn,
        multiplier: Double
    ) -> Bool {
        let segments = rows.filter { $0.rowKind == "segment" }
        guard !segments.isEmpty else { return false }
        let map = allAmountsByCompactLabel(
            table: table, column: selectedColumn.column, multiplier: multiplier)
        let comparable = segments.filter { !(map[compactGeographyLabel($0.labelRaw)] ?? []).isEmpty }
        guard !comparable.isEmpty else { return false }
        return comparable.contains { row in
            let candidates = map[compactGeographyLabel(row.labelRaw)] ?? []
            return candidates.allSatisfy { expected in
                abs(expected - row.amount) > max(1.0, abs(expected) * subtotalRelativeTolerance)
            }
        }
    }

    private static func amountsMatchColumn(
        _ segments: [BreakdownRow],
        table: RevenueTableCandidates.ParsedTable,
        column: Int,
        multiplier: Double
    ) -> Bool {
        let map = allAmountsByCompactLabel(table: table, column: column, multiplier: multiplier)
        return segments.allSatisfy { row in
            let candidates = map[compactGeographyLabel(row.labelRaw)] ?? []
            return candidates.contains { expected in
                abs(expected - row.amount) <= max(1.0, abs(expected) * subtotalRelativeTolerance)
            }
        }
    }

    private static func allAmountsByCompactLabel(
        table: RevenueTableCandidates.ParsedTable,
        column: Int,
        multiplier: Double
    ) -> [String: [Double]] {
        let amounts = RevenueTableCandidates.dataAmounts(table: table, column: column)
        var map: [String: [Double]] = [:]
        for item in table.items {
            guard let value = amounts[item.row] else { continue }
            map[compactGeographyLabel(item.label), default: []].append(value * multiplier)
        }
        for total in table.totals {
            guard let value = amounts[total.row] else { continue }
            map[compactGeographyLabel(total.label), default: []].append(value * multiplier)
        }
        return map
    }

    static func reviewPeriodColumnValues(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> [GeographyReviewPeriodColumn] {
        RevenueTableCandidates.amountColumns(in: [table]).map { column in
            let amounts = RevenueTableCandidates.dataAmounts(
                table: table, column: column.column)
            var byLabel: [String: Double] = [:]
            for item in table.items {
                guard let value = amounts[item.row] else { continue }
                byLabel[item.label] = value
            }
            return GeographyReviewPeriodColumn(
                key: column.key,
                header: column.header,
                priorOnly: RevenueTableColumnNormalizer.isPriorOnlyColumn(
                    column, table: table),
                amounts: byLabel)
        }
    }

    static func canRecoverLowConfidence(_ snapshot: BreakdownSnapshot) -> Bool {
        snapshot.needsReview
            && snapshot.warnings.contains(RevenueTableColumnNormalizer.warningLowConfidence)
            && !snapshot.warnings.contains(RevenueTableColumnNormalizer.warningNoneOfTheseOverridden)
            && !hasHardGuardWarnings(snapshot.warnings)
            && snapshot.rows.contains { $0.rowKind == "segment" }
    }

    /// 相対 0.5%。百万円表の行丸めは通すが、1 桁のコピー誤り（約 1.4% 以上）は落とす。
    private static let subtotalRelativeTolerance = 0.005

    static func offeredColumns(
        _ columns: [RevenueTableCandidates.AmountColumn],
        tables: [RevenueTableCandidates.ParsedTable]
    ) -> [RevenueTableCandidates.AmountColumn] {
        let byIndex = Dictionary(uniqueKeysWithValues: tables.map { ($0.tableIndex, $0) })
        let usable = columns.filter { column in
            guard let table = byIndex[column.tableIndex] else { return true }
            if RevenueTableColumnNormalizer.isPriorOnlyColumn(column, table: table) {
                return false
            }
            let header = RevenueTableCandidates.collapsedCell(column.header)
            if RevenueTableCandidates.isOfWhichColumnHeader(column.header) { return false }
            // 2021年度 / 日本 は年スライス。裸の 2025年度 は前期/当期列として残す（6758）。
            if RevenueTableCandidates.isYearSlicedGeographyColumnHeader(header) {
                return false
            }
            if header.contains("％") || header.contains("%") || header.contains("構成比") {
                return false
            }
            return true
        }
        let regionColumnTables = tables.filter {
            regionColumnCount($0) >= 2 && tableHasGeographySalesMetric($0)
        }
        let tablesForOffer = regionColumnTables.isEmpty ? tables : regionColumnTables
        var preferred: [RevenueTableCandidates.AmountColumn] = []
        for table in tablesForOffer {
            let tableCols = usable.filter { $0.tableIndex == table.tableIndex }
            let totals = tableCols.filter {
                RevenueTableCandidates.isAggregateColumnHeader($0.header)
            }
            let rowGeo = (table.items.map(\.label) + table.totals.map(\.label)).filter { label in
                looksLikeGeographyLabel(label)
            }
            if regionColumnCount(table) >= 2 {
                preferred.append(contentsOf: totals.isEmpty ? tableCols : totals)
            } else if rowGeo.count >= 2, !totals.isEmpty {
                // 3659: 行=地域、列=事業＋合計。合計列だけを選ぶ。
                preferred.append(contentsOf: totals)
            } else {
                preferred.append(contentsOf: tableCols)
            }
        }
        return preferred.isEmpty ? (usable.isEmpty ? columns : usable) : preferred
    }

    /// 全社列の表合計が連結売上と食い違う列を、Jev に聞く前に外す。
    /// 本田技研の IFRS（S100OBEJ / S100R1U9 / S100LLW5）は「地域ごとの情報」に、外部顧客の売上表（日本・米国・その他）と、
    /// セグメント間を含む所在地別の表（計 / 消去又は全社 / 連結）が並ぶ。後者の「計」「消去又は全社」列は合計が
    /// 連結売上と一致せず、Jev がそれと正しい表の間で割れて `jev_column_sample_disagreement` になっていた。
    /// 表合計が連結売上と一致する列（円 / 千円 / 百万円のどれかで ±10%）が候補に1つでもあるときだけ、
    /// 合計がどの単位でも合わない列を外す。合計が読めない列は触らない。一致する列が無ければ何も外さない
    /// （候補が空になる・正しい表が合計の定義違いで落ちる害を避ける）。
    static func dropColumnsContradictingConsolidatedSales(
        _ offered: [RevenueTableCandidates.AmountColumn],
        tables: [RevenueTableCandidates.ParsedTable],
        consolidatedSales: Double
    ) -> [RevenueTableCandidates.AmountColumn] {
        guard offered.count > 1, consolidatedSales != 0 else { return offered }
        enum Fit { case matches, contradicts, unknown }
        func fit(_ column: RevenueTableCandidates.AmountColumn) -> Fit {
            guard let table = tables.first(where: { $0.tableIndex == column.tableIndex }),
                let total = RevenueTableCandidates.tableTotal(table: table, column: column.column)?.amount,
                total != 0
            else { return .unknown }
            let inBand = ["yen", "thousand_yen", "million_yen"].contains { unit in
                unitScaleTolerance.contains(
                    abs(total * (AmountUnit.llmDeclaredYenMultipliers[unit] ?? 1) / consolidatedSales))
            }
            return inBand ? .matches : .contradicts
        }
        let fits = offered.map(fit)
        guard fits.contains(.matches) else { return offered }
        let kept = zip(offered, fits).filter { $0.1 != .contradicts }.map(\.0)
        guard kept.count < offered.count else { return offered }
        // 合計の食い違いで外した列がある書類に限り、セグメント間の行を持つ表（所在地別セグメント表。
        // 「連結」列は合計が合っても行は内部取引込みの「計」から作る）の列も、外部顧客の売上表が残るなら外す。
        func hasInterSegmentRow(_ column: RevenueTableCandidates.AmountColumn) -> Bool {
            tables.first(where: { $0.tableIndex == column.tableIndex })?
                .items.contains { $0.label.contains("セグメント間") } ?? false
        }
        let withoutInterSegment = kept.filter { !hasInterSegmentRow($0) }
        return withoutInterSegment.isEmpty ? kept : withoutInterSegment
    }

    static func regionColumnCount(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Int {
        let headerBlock = table.grid.prefix(table.headerRowCount)
        let yearSlicedHeader = headerFiscalYearLabels(table).count >= 2
        // 行ラベル列（本体の全セルに数字が無い列）の見出し「地域」は地域列に数えない。
        // 5016 JX金属: 行=地域（c0/c1 は 地域・アジア/中国…）、列=事業＋合計。行ラベル列の「地域」と
        // 事業列の「その他」を地域列と数えて転置し、事業名の行を作っていた。
        let labelColumns = rowLabelColumns(table)
        let headerValues = table.columnHeaders.filter { !labelColumns.contains($0.key) }.values.filter {
            !RevenueTableCandidates.isYearSlicedGeographyColumnHeader($0)
        }
        // 2021年度 / 日本・2022年度 / 日本 と年をまたぐ表の下段セル「日本」を地域列に数えると、
        // 年スライス表が offeredColumns を独占して単純な 当連結会計年度 表が落ちる。
        // 年が1つだけの見出しは `collapsingSingleYearHeader` で期間見出しとして外してある。
        let gridValues: [String] = yearSlicedHeader
            ? []
            : headerBlock.flatMap { row in
                row.enumerated().filter { !labelColumns.contains($0.offset) }.map(\.element)
            }
        let headers = Array(headerValues) + gridValues
        return Set(headers.filter {
            RevenueTableCandidates.isGeographyRegionColumnHeader($0)
                && !RevenueTableCandidates.isOfWhichColumnHeader($0)
        }.map { RevenueTableCandidates.collapsedCell($0) }).count
    }

    /// 本体行の全セルに数字が無い列（行ラベル列）。
    static func rowLabelColumns(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Set<Int> {
        let body = table.grid.dropFirst(table.headerRowCount)
        guard !body.isEmpty else { return [] }
        var result = Set<Int>()
        for column in 0..<(table.grid.first?.count ?? 0) {
            let hasDigit = body.contains { row in
                column < row.count && row[column].contains { $0.isNumber }
            }
            if !hasDigit { result.insert(column) }
        }
        return result
    }

    /// 見出し行に出る YYYY年度 の種類。
    static func headerFiscalYearLabels(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Set<String> {
        var years = Set<String>()
        for row in table.grid.prefix(table.headerRowCount) {
            for cell in row {
                let compact = RevenueTableCandidates.collapsedCell(cell)
                guard let range = compact.range(
                    of: #"[0-9０-９]{4}年度"#, options: .regularExpression)
                else { continue }
                years.insert(String(compact[range]))
            }
        }
        return years
    }

    /// 見出しの年が1つだけの表（6762 S100LMH9: 全列に 2021年度、その下に 日本／米州／…／合計）は、
    /// 年は表の期間見出しであって列を分ける軸ではない。列見出しから年を外し、地域列として読む。
    /// 年が2つ以上並ぶ年スライス表は変えない（`offeredColumns` が YYYY年度 / 日本 を出さない）。
    static func collapsingSingleYearHeader(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> RevenueTableCandidates.ParsedTable {
        let years = headerFiscalYearLabels(table)
        guard years.count == 1, let year = years.first else { return table }
        var copy = table
        var changed = false
        for (column, header) in table.columnHeaders {
            let parts = table.columnHeaderParts[column]
                ?? header.components(separatedBy: " / ")
            let kept = parts.filter { RevenueTableCandidates.collapsedCell($0) != year }
            guard kept.count < parts.count, !kept.isEmpty else { continue }
            let join = RevenueTableCandidates.headerJoin(kept)
            copy.columnHeaders[column] = join.joined
            copy.columnHeaderParts[column] = join.parts
            changed = true
        }
        if changed {
            var joins: [Int: RevenueTableCandidates.ColumnHeaderJoin] = [:]
            for (column, header) in copy.columnHeaders {
                let parts = copy.columnHeaderParts[column]
                    ?? header.components(separatedBy: " / ")
                joins[column] = RevenueTableCandidates.headerJoin(parts)
            }
            copy.unresolvedNestedGeographyHeaders =
                RevenueTableCandidates.applyNestedGeographyHeaderSiblingRepair(
                    headers: &copy.columnHeaders, joins: joins)
        }
        return copy
    }

    static func preferredWholeCompanyColumn(
        _ table: RevenueTableCandidates.ParsedTable, selected: Int
    ) -> Int {
        guard regionColumnCount(table) >= 2 else { return selected }
        let totals = table.columnHeaders.filter {
            RevenueTableCandidates.isAggregateColumnHeader($0.value)
        }
        return totals.keys.sorted().last ?? selected
    }

    /// ラベル全体が辞書の国（の並記）と読めるか。1 文字の別名（「米」はコメの意味でも出る）は数えない。
    static func isDictionaryCountryName(_ label: String) -> Bool {
        guard GeoTags.normalize(label).count >= 2 else { return false }
        let resolution = GeoTags.resolve(label)
        return resolution.kind == .keys && !resolution.keys.isEmpty
            && resolution.keys.allSatisfy { GeoTags.entityType(of: $0) == "COUNTRY" }
    }

    static func looksLikeGeographyLabel(_ label: String) -> Bool {
        let compact = RevenueTableCandidates.collapsedCell(label)
        return Xbrl.segmentGeographyLabelKeywordsJa.contains { compact.contains($0) }
    }

    static func tableHasGeographySalesMetric(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Bool {
        let labels = table.items.map(\.label) + table.totals.map(\.label)
            + table.grid.prefix(6).compactMap(\.first)
        if labels.contains(where: { $0.contains("政府債") || $0.contains("有価証券") }) {
            return false
        }
        return labels.contains { RevenueTableCandidates.isGeographySalesMetricLabel($0) }
            || RevenueTableCandidates.geographySalesMetricRowIndex(table) != nil
    }

    static func dropAssetTables(
        _ tables: [RevenueTableCandidates.ParsedTable]
    ) -> [RevenueTableCandidates.ParsedTable] {
        let sales = tables.filter { !isAssetMetricTable($0) && !isUnitStubTable($0) }
        return sales.isEmpty ? tables : sales
    }

    /// 顧客別表など、地域ラベルが無い表は列候補から外す（4575 の主要顧客表）。
    static func dropNonGeographyTables(
        _ tables: [RevenueTableCandidates.ParsedTable]
    ) -> [RevenueTableCandidates.ParsedTable] {
        let geo = tables.filter(isGeographyContentTable)
        return geo.isEmpty ? tables : geo
    }

    /// 製品×地域マトリクスは、同じ合計の地域行テーブルがあるときだけ落とす（6762）。
    /// 任天堂型はマトリクスの合計行が地域内訳なので、近い単純表が無いときは残す。
    static func dropProductGeographyMatricesWhenSimpleExists(
        _ tables: [RevenueTableCandidates.ParsedTable]
    ) -> [RevenueTableCandidates.ParsedTable] {
        let matrices = tables.filter(isProductGeographyMatrix)
        let simple = tables.filter(isSimpleGeographyTable)
        guard !matrices.isEmpty, !simple.isEmpty else { return tables }
        let matrixMax = matrices.compactMap(tableMaxAmount).max() ?? 0
        let matchingSimple = simple.contains { table in
            guard let amount = tableMaxAmount(table), matrixMax != 0 else { return false }
            return relativeGap(amount, matrixMax) <= sameBasisGapFloor
        }
        guard matchingSimple else { return tables }
        return tables.filter { !isProductGeographyMatrix($0) }
    }

    static func isSimpleGeographyTable(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Bool {
        guard !isProductGeographyMatrix(table) else { return false }
        let geoItems = table.items.filter { looksLikeGeographyLabel($0.label) }
        return geoItems.count >= 2
    }

    static func isProductGeographyMatrix(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Bool {
        guard regionColumnCount(table) >= 2 else { return false }
        let nonGeo = table.items.filter { item in
            let label = item.label
            return !looksLikeGeographyLabel(label)
                && !RevenueTableCandidates.isTotalLabel(label)
                && !RevenueTableCandidates.isGeographySalesMetricLabel(label)
                && !RevenueTableCandidates.isPeriodHeadingLabel(label)
                && !RevenueTableCandidates.isAssetMetricLabel(label)
        }
        return nonGeo.count >= 2
    }

    static func tableMaxAmount(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Double? {
        var maxAmount: Double?
        for row in table.grid.dropFirst(table.headerRowCount) {
            for cell in row {
                guard let amount = RevenueTableCandidates.parseAmount(cell) else { continue }
                maxAmount = max(maxAmount ?? amount, amount)
            }
        }
        return maxAmount
    }

    static func isGeographyContentTable(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Bool {
        var labels = [table.precedingCaption ?? ""]
            + Array(table.columnHeaders.values)
            + table.items.map(\.label) + table.totals.map(\.label)
        if table.headerRowCount > 0 {
            labels.append(contentsOf: table.grid.prefix(table.headerRowCount).flatMap { $0 })
        }
        if labels.contains(where: {
            $0.contains("期日内") || $0.contains("30日") || $0.contains("90日")
                || $0.contains("税引前当期純利益")
        }) {
            return false
        }
        return labels.contains { label in
            looksLikeGeographyLabel(label)
                || label.contains("その他の地域") || label.contains("その他地域")
        }
    }

    /// dedicated の Prior コンテキストでも、表内に当期行があれば当期内訳に使う。
    static func tableHasCurrentPeriodRow(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Bool {
        RevenueTableCandidates.tableHasCurrentPeriodRow(table)
    }

    static func dropNonGeographyMetricRows(
        _ rows: [RevenueTableCandidates.BuiltRow]
    ) -> [RevenueTableCandidates.BuiltRow] {
        var skippingAsset = false
        var kept: [RevenueTableCandidates.BuiltRow] = []
        for row in rows {
            let label = RevenueTableCandidates.displayLabel(
                categoryGroup: row.categoryGroup, category: row.category)
            let group = row.categoryGroup
            if RevenueTableCandidates.isAssetMetricLabel(label)
                || RevenueTableCandidates.isAssetMetricLabel(group)
            {
                skippingAsset = true
                continue
            }
            if skippingAsset { continue }
            if RevenueTableCandidates.isPeriodHeadingLabel(label) { continue }
            if RevenueTableCandidates.isPercentMetricLabel(label) { continue }
            if label.contains("単位") || label.contains("金額") || label.hasPrefix("Ⅰ")
                || label.hasPrefix("Ⅱ") || label.hasPrefix("I．") || label.hasPrefix("I.")
            {
                continue
            }
            if RevenueTableCandidates.isGeographySalesMetricLabel(label),
               !looksLikeGeographyLabel(label)
                && !label.contains("その他の地域") && !label.contains("その他地域")
            {
                continue
            }
            if label.contains("セグメント損失") || label.contains("セグメント利益") {
                continue
            }
            if group.contains("政府債") || label.contains("政府債") { continue }
            kept.append(row)
        }
        return kept
    }

    static func isAssetMetricTable(_ table: RevenueTableCandidates.ParsedTable) -> Bool {
        // 直前キャプションの「売上高」で PPE 表を残さない（6758）。
        let labels = table.items.map(\.label) + table.totals.map(\.label)
            + Array(table.columnHeaders.values)
            + table.grid.prefix(6).compactMap(\.first)
        let body = labels.joined(separator: " ")
        if body.contains("固定資産") || body.contains("非流動資産") || body.contains("長期性資産") {
            let hasSales = labels.contains { label in
                let compact = RevenueTableCandidates.compactCell(label)
                return compact.contains("売上") || compact.contains("外部顧客")
                    || compact.contains("営業収益") || compact == "収益"
            }
            if !hasSales { return true }
        }
        return false
    }

    static func isUnitStubTable(_ table: RevenueTableCandidates.ParsedTable) -> Bool {
        let labels = table.items.map(\.label) + table.totals.map(\.label)
            + Array(table.columnHeaders.values)
        let stub = labels.contains { label in
            let compact = RevenueTableCandidates.compactCell(label)
            return compact.contains("単位") || compact.hasPrefix("Ⅰ") || compact.hasPrefix("I．")
                || compact.hasPrefix("I.")
        }
        if !stub { return false }
        let geo = labels.contains { label in
            Xbrl.segmentGeographyLabelKeywordsJa.contains { label.contains($0) }
        }
        return !geo
    }

    /// 親地域の内数（「うち」）を segment から外し、親の subtotal 明細として残す。
    /// 親は加算対象のまま。child は category_group=親 / category=子。
    /// 親候補が複数あるときは金額が子以上で最も近い親を使う（うち中国→アジア、日本ではない）。
    static func keepOfWhichSubsetAsSubtotals(_ rows: [BreakdownRow]) -> [BreakdownRow] {
        let parentIndices = rows.indices.filter { rows[$0].rowKind == "segment" }
        guard parentIndices.count >= 1 else { return rows }
        return rows.enumerated().map { idx, row in
            if let slashChild = slashParentChildSubtotal(
                row, among: rows, parentIndices: parentIndices, excluding: idx)
            {
                return slashChild
            }
            let childForMatch: BreakdownRow
            if row.rowKind == "segment" {
                childForMatch = row
            } else if isOfWhichDetailRow(row) {
                childForMatch = row
            } else {
                return row
            }
            guard let parentIdx = bestOfWhichParentIndex(
                child: childForMatch, among: rows, parentIndices: parentIndices, excluding: idx)
            else { return row }
            let parentLabel = stripStackedOfWhichAnnotation(rows[parentIdx].labelRaw)
            let childLabel = RevenueTableCandidates.strippedOfWhichDetailName(row.labelRaw)
            var copy = row
            copy.rowKind = "subtotal"
            copy.categoryGroup = parentLabel
            copy.category = childLabel
            copy.labelRaw = childLabel
            return copy
        }
    }

    /// 2段見出しで「その他 | その他/エジプト」と並ぶ列（親の合計列＋子の列）。ラベルが「親/子」で、
    /// 親が同じ表の地域行にあり金額が親以下なら、子は親の内数（6363 S100TQTO）。
    private static func slashParentChildSubtotal(
        _ row: BreakdownRow, among rows: [BreakdownRow], parentIndices: [Int], excluding: Int
    ) -> BreakdownRow? {
        guard row.rowKind == "segment", row.amount > 0 else { return nil }
        let compact = compactGeographyLabel(row.labelRaw)
        guard let slash = compact.firstIndex(where: { $0 == "/" || $0 == "／" }) else { return nil }
        let parentPart = String(compact[..<slash])
        let childPart = String(compact[compact.index(after: slash)...])
        // 親は「その他」だけ（ORIX の「セグメント区分/…」見出しを親にしない）。
        guard parentPart == "その他", !childPart.isEmpty else { return nil }
        guard let parentIdx = parentIndices.first(where: {
            $0 != excluding && compactGeographyLabel(rows[$0].labelRaw) == parentPart
                && rows[$0].amount >= row.amount
        }) else { return nil }
        var copy = row
        copy.rowKind = "subtotal"
        copy.categoryGroup = rows[parentIdx].labelRaw
        copy.category = childPart
        copy.labelRaw = childPart
        return copy
    }

    private static func bestOfWhichParentIndex(
        child: BreakdownRow, among rows: [BreakdownRow], parentIndices: [Int], excluding: Int
    ) -> Int? {
        let implied = RevenueTableCandidates.ofWhichImpliedParent(child.labelRaw)
        if let implied {
            let hits = parentIndices.filter { idx in
                idx != excluding
                    && compactGeographyLabel(rows[idx].labelRaw).contains(
                        compactGeographyLabel(implied))
            }
            if let hit = hits.min(by: { rows[$0].amount < rows[$1].amount }),
                isLikelyOfWhichChild(parent: rows[hit], child: child)
            {
                return hit
            }
        }
        if isOfWhichDetailRow(child), let group = child.categoryGroup {
            let current = parentIndices.first {
                compactGeographyLabel(rows[$0].labelRaw) == compactGeographyLabel(group)
            }
            if let current, isLikelyOfWhichChild(parent: rows[current], child: child) {
                return current
            }
        }
        let candidates = parentIndices.filter { idx in
            idx != excluding && isLikelyOfWhichChild(parent: rows[idx], child: child)
        }
        return candidates.min(by: { rows[$0].amount < rows[$1].amount })
    }

    /// 旧名。親を残し内数を subtotal 明細にする。
    static func dropOfWhichSubsetSegments(_ rows: [BreakdownRow]) -> [BreakdownRow] {
        keepOfWhichSubsetAsSubtotals(rows)
    }

    /// 同一地域ラベルの二回目以降は売上ブロックのあとに続く PPE / 重複表（8604）。
    static func dropDuplicateSegmentLabels(_ rows: [BreakdownRow]) -> [BreakdownRow] {
        var seen = Set<String>()
        return rows.filter { row in
            guard row.rowKind == "segment" else { return true }
            let key = compactGeographyLabel(row.labelRaw)
            return seen.insert(key).inserted
        }
    }

    /// 売上ブロックの `合計` は残し、後続 PPE の合わない `合計` は捨てる。
    /// `海外計` のような名前付き小計は残して subtotal_mismatch 判定に回す。
    static func dropMismatchedSubtotals(_ rows: [BreakdownRow]) -> [BreakdownRow] {
        let components = rows.compactMap { row -> Double? in
            (row.rowKind == "segment" || row.rowKind == "reconciling") ? row.amount : nil
        }
        guard !components.isEmpty else { return rows }
        var keptGeneric = false
        return rows.filter { row in
            guard row.rowKind == "subtotal", row.amount != 0 else { return true }
            let generic = row.labelRaw == "合計" || row.labelRaw == "計"
            guard generic else { return true }
            if subsetSums(to: row.amount, among: components), !keptGeneric {
                keptGeneric = true
                return true
            }
            return false
        }
    }
    /// 見出しに印の無い内数・小計の列が地域の行に混ざり、和が合計を超える表の直し（5013・5449・7453・7729・7867）。
    /// 超過分がちょうど 1 行の金額で、その行が (a) 別の行の地域に含まれる（南北アメリカとアメリカ）、または
    /// (b) ほかの 2 行以上の和（海外とインドネシア・韓国・その他）のときだけ、その行を subtotal にする。
    /// 合計と一致していない表は変えない。
    static func demotingDoubleCountedRows(_ rows: [BreakdownRow], targets: [Double?]) -> [BreakdownRow] {
        let segments = rows.indices.filter { rows[$0].rowKind == "segment" }
        let total = rows.filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
            .reduce(0.0) { $0 + $1.amount }
        for case let target? in targets where target > 0 {
            // 表の丸め（百万円単位の端数）だけを許す。
            let tolerance = target * 0.0005
            let excess = total - target
            guard excess > tolerance else { continue }
            let matching = segments.filter { rows[$0].amount > 0 && abs(rows[$0].amount - excess) <= tolerance }

            let contained = matching.compactMap { child -> (child: Int, parent: Int)? in
                let inner = regionCountries(rows[child].labelRaw)
                guard !inner.isEmpty else { return nil }
                let parents = segments.filter { parent in
                    guard parent != child, rows[parent].amount >= rows[child].amount else { return false }
                    let outer = regionCountries(rows[parent].labelRaw)
                    return inner.isStrictSubset(of: outer)
                }
                return parents.min(by: { rows[$0].amount < rows[$1].amount }).map { (child, $0) }
            }
            if contained.count == 1, let hit = contained.first {
                var out = rows
                out[hit.child].rowKind = "subtotal"
                out[hit.child].categoryGroup = rows[hit.parent].labelRaw
                out[hit.child].category = rows[hit.child].labelRaw
                return out
            }

            // 小計の列は内訳の隣に並ぶので、直前か直後の連続する行の和だけを見る。
            let aggregates = matching.filter { index in
                guard let position = segments.firstIndex(of: index) else { return false }
                let after = segments[(position + 1)...].map { rows[$0].amount }
                let before = segments[..<position].reversed().map { rows[$0].amount }
                return [after, Array(before)].contains { run in
                    var sum = 0.0
                    for (count, amount) in run.enumerated() {
                        sum += amount
                        if count >= 1, abs(sum - rows[index].amount) <= tolerance { return true }
                    }
                    return false
                }
            }
            if aggregates.count == 1, let index = aggregates.first {
                var out = rows
                out[index].rowKind = "subtotal"
                return out
            }
        }
        return rows
    }

    private static func regionCountries(_ label: String) -> Set<String> {
        var name = compactGeographyLabel(label)
        if name.hasPrefix("内") || name.hasPrefix("うち") {
            name = String(name.drop(while: { "内うち".contains($0) }))
        }
        let resolution = GeoTags.resolve(name)
        guard resolution.kind == .keys else { return [] }
        return resolution.keys.reduce(into: Set<String>()) { $0.formUnion(GeoTags.countries(of: $1)) }
    }

    static func dropCoarseOverseasWhenFinerRegionsExist(
        _ rows: [BreakdownRow]
    ) -> [BreakdownRow] {
        let fine = ["アジア", "北米", "欧州", "米州", "中国", "米国", "オセアニア"]
        let hasFine = rows.contains { row in
            row.rowKind == "segment" && fine.contains { row.labelRaw.contains($0) }
        }
        guard hasFine else { return rows }
        return rows.filter { row in
            !(row.rowKind == "segment" && (row.labelRaw == "海外" || row.labelRaw == "国外"))
        }
    }

    /// 地域ラベル末尾の脚注マーカーを決定的に除去する。
    /// 例: `米州（注）2` → `米州`、`欧州他(注1)` → `欧州他`、`アジア※１` → `アジア`。
    /// 「（注記）」のような一般語や、地域名の一部としての「注」は対象外。
    private static let footnoteStripPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"[\s　]*[（(]\s*注\s*[）)]\s*[0-9０-９]+$"#),
        try! NSRegularExpression(pattern: #"[\s　]*[（(]\s*注\s*[0-9０-９]+\s*[）)]$"#),
        try! NSRegularExpression(pattern: #"[\s　]*[（(]\s*注\s*[）)]$"#),
        try! NSRegularExpression(pattern: #"[\s　]*[※＊*]\s*[0-9０-９]+$"#),
    ]

    static func compactGeographyLabel(_ label: String) -> String {
        var token = RevenueTableCandidates.compactCell(label)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        token = token.replacingOccurrences(
            of: #"\([^)]*円[^)]*\)"#, with: "", options: .regularExpression)
        token = token.replacingOccurrences(of: "※", with: "")
        return token
    }

    static func geographyPublishedLabel(
        _ row: RevenueTableCandidates.BuiltRow
    ) -> String {
        let group = compactGeographyLabel(row.categoryGroup)
        if let category = row.category.map(compactGeographyLabel), !category.isEmpty {
            if RevenueTableCandidates.isGeographySalesMetricLabel(group)
                || RevenueTableCandidates.isAssetMetricLabel(group)
            {
                return stripStackedOfWhichAnnotation(category)
            }
            if isOfWhichGeographyLabel(category) {
                if group.isEmpty || isOfWhichGeographyLabel(group) {
                    return stripStackedOfWhichAnnotation(category)
                }
                return stripStackedOfWhichAnnotation(group)
            }
            if RevenueTableCandidates.isOtherResidualChild(category),
               !group.isEmpty, group != category,
               !RevenueTableCandidates.isGeographySalesMetricLabel(group),
               !isOfWhichGeographyLabel(group)
            {
                return stripStackedOfWhichAnnotation(group + category)
            }
            return stripStackedOfWhichAnnotation(category)
        }
        return stripStackedOfWhichAnnotation(group)
    }

    static func stripStackedOfWhichAnnotation(_ label: String) -> String {
        RevenueTableCandidates.geographyParentBeforeOfWhichAnnotation(label) ?? label
    }

    static func stripGeographyLabelFootnotes(_ label: String) -> String {
        var s = label.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for regex in footnoteStripPatterns {
                let range = NSRange(s.startIndex..<s.endIndex, in: s)
                let replaced = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "")
                if replaced != s {
                    s = replaced.trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
        }
        return s
    }

    /// 抽出された subtotal 行それぞれについて、構成行の部分集合和が
    /// 丸め許容内で一致しなければ true。うち内数（category_group 付き）は加算対象外なので
    /// 親金額以下であることだけ見る。subtotal が無ければ検査しない。
    static func extractedSubtotalsMismatch(_ rows: [BreakdownRow]) -> Bool {
        for child in rows where isOfWhichDetailRow(child) {
            let group = compactGeographyLabel(child.categoryGroup ?? "")
            let parent = rows.first {
                $0.rowKind == "segment" && compactGeographyLabel($0.labelRaw) == group
            }
            guard let parent, child.amount <= parent.amount * 1.001 else { return true }
        }
        let components = rows.compactMap { row -> Double? in
            (row.rowKind == "segment" || row.rowKind == "reconciling") ? row.amount : nil
        }
        let subtotals = rows.compactMap { row -> Double? in
            row.rowKind == "subtotal" && row.amount != 0 && !isOfWhichDetailRow(row)
                ? row.amount : nil
        }
        guard !subtotals.isEmpty, !components.isEmpty else { return false }
        guard components.count <= 20 else { return false }
        for target in subtotals {
            if !subsetSums(to: target, among: components) {
                return true
            }
        }
        return false
    }

    static func isOfWhichDetailRow(_ row: BreakdownRow) -> Bool {
        row.rowKind == "subtotal" && row.categoryGroup != nil
    }

    private static func subsetSums(to target: Double, among amounts: [Double]) -> Bool {
        let tol = abs(target) * subtotalRelativeTolerance
        let n = amounts.count
        var found = false
        func dfs(_ i: Int, _ acc: Double, _ used: Bool) {
            if found { return }
            if used, abs(acc - target) <= tol { found = true; return }
            guard i < n else { return }
            dfs(i + 1, acc + amounts[i], true)
            dfs(i + 1, acc, used)
        }
        dfs(0, 0, false)
        return found
    }

    static func isOfWhichGeographyLabel(_ label: String) -> Bool {
        if RevenueTableCandidates.geographyParentBeforeOfWhichAnnotation(label) != nil {
            return false
        }
        let compact = RevenueTableCandidates.collapsedCell(label)
        return compact.contains("うち") || compact.hasPrefix("内、") || compact.hasPrefix("内,")
            || (compact.hasPrefix("(") && (compact.contains("うち") || compact.contains("米国")))
    }

    private static func isLikelyOfWhichChild(parent: BreakdownRow, child: BreakdownRow) -> Bool {
        guard child.amount > 0, parent.amount > 0 else { return false }
        guard child.amount <= parent.amount * 1.001 else { return false }
        if isOfWhichGeographyLabel(child.labelRaw) {
            return true
        }
        guard child.amount >= parent.amount * 0.80 else { return false }
        return matchesOfWhichLabelPair(parent: parent.labelRaw, child: child.labelRaw)
    }

    private static func matchesOfWhichLabelPair(parent: String, child: String) -> Bool {
        // その他欧州 は欧州の残余であり、ドイツの親大陸ではない（4228）。
        if parent.contains("その他") { return false }
        let pairs: [(parents: [String], children: [String])] = [
            (["北米", "米州", "米大陸", "アメリカ"], ["米国", "アメリカ合衆国"]),
            (["欧州", "ヨーロッパ"], ["フランス", "ドイツ", "英国", "イギリス", "イタリア", "スペイン"]),
        ]
        for pair in pairs {
            let parentHit = pair.parents.contains { parent.contains($0) }
            let childHit = pair.children.contains { child.contains($0) }
            let parentIsChildOnly = pair.children.contains { parent == $0 || parent.contains($0) }
                && !pair.parents.contains { parent.contains($0) }
            if parentHit && childHit && !parentIsChildOnly { return true }
        }
        return false
    }

    private static func geographyRowKind(label: String, fallback: String) -> String {
        if label.contains("消去") || label.contains("除去") || label.contains("調整額") {
            return "reconciling"
        }
        // 連結売上高 / 海外合計 は表の合計・グループ小計。segment に残すと分母が二重になる（7734）。
        if RevenueTableCandidates.isTotalLabel(label)
            || RevenueTableCandidates.isGroupSubtotalLabel(label)
            || label.contains("連結売上") || label == "連結" || label.contains("連結合計")
            || label == "海外計" || label == "海外合計" || label.hasSuffix("合計")
            || label.contains("海外売上収益") || label.contains("海外売上高")
        {
            return "subtotal"
        }
        return fallback
    }

    private static func appendSubtotalRows(
        from table: RevenueTableCandidates.ParsedTable,
        column: Int,
        multiplier: Double,
        into rows: inout [BreakdownRow],
        strippedFootnotes: inout [String]
    ) {
        let amounts = RevenueTableCandidates.dataAmounts(table: table, column: column)
        var existing = Set(rows.map(\.labelRaw))
        let firstAssetRow = table.grid.enumerated().dropFirst(table.headerRowCount)
            .compactMap { index, row -> Int? in
                let label = RevenueTableCandidates.compactCell(row.first ?? "")
                return RevenueTableCandidates.isAssetMetricLabel(label) ? index : nil
            }.first
        for total in table.totals {
            if let firstAssetRow, total.row >= firstAssetRow { continue }
            let raw = stripGeographyLabelFootnotes(total.label)
            if raw != total.label {
                strippedFootnotes.append("\(total.label)→\(raw)")
            }
            if RevenueTableCandidates.isGeographySalesMetricLabel(raw),
               !looksLikeGeographyLabel(raw)
            {
                continue
            }
            guard existing.insert(raw).inserted, let amount = amounts[total.row] else { continue }
            rows.append(BreakdownRow(
                labelRaw: raw, amount: amount * multiplier, share: nil, profit: nil,
                rowKind: "subtotal"
            ))
        }
    }

    private static func inferredDeclaredUnit(
        tableTotal: Double?,
        consolidatedSales: Double?
    ) -> String {
        AmountUnit.inferredLlmDeclaredUnit(
            tableTotal: tableTotal, consolidatedSales: consolidatedSales, tolerance: unitScaleTolerance)
    }

    private static func jevPayload(
        docID: String, samples: [RevenueTableColumnChoice],
        aggregate: JevChoiceAggregate.Result
    ) -> SegmentNoteJevAuditPayload {
        let calls = samples.map { sample in
            SegmentNoteJevCallPayload(
                question: RevenueTableColumnNormalizer.question,
                options: sample.options.isEmpty ? aggregate.options : sample.options,
                selected: sample.selected,
                probability: sample.confidence,
                sentences: [],
                applied: false)
        }
        return SegmentNoteJevAuditPayload(
            code: "", docID: docID, axis: breakdownAxisGeography,
            model: aggregate.model.isEmpty
                ? (samples.first?.model ?? "") : aggregate.model,
            threshold: RevenueTableColumnNormalizer.confidenceThreshold,
            applied: false, needsReview: false, sentences: [],
            calls: calls)
    }

    private static func stampJev(
        _ audit: inout LLMBreakdownAudit, applied: Bool, needsReview: Bool
    ) {
        func apply(_ payload: SegmentNoteJevAuditPayload?) -> SegmentNoteJevAuditPayload? {
            guard var payload else { return nil }
            payload.applied = applied
            payload.needsReview = needsReview
            for index in payload.calls.indices
            where payload.calls[index].question == RevenueTableColumnNormalizer.question {
                payload.calls[index].applied = applied
            }
            return payload
        }
        audit.jev = apply(audit.jev)
        audit.columnJev = apply(audit.columnJev)
    }

    private static func sampleColumnChoices(
        decider: any RevenueTableColumnDeciding,
        columns: [RevenueTableCandidates.AmountColumn],
        tables: [RevenueTableCandidates.ParsedTable],
        fiscalYearEnd: String?,
        docID: String
    ) async -> [RevenueTableColumnChoice] {
        await JevDecisionSampler.collect {
            await decider.chooseColumn(
                columns: columns, tables: tables,
                fiscalYearEnd: fiscalYearEnd, docID: docID)
        }
    }

    /// 組んだ行が当期全社の地域別売上として正しいか Jev に聞く。
    /// 公開直前の一致した confident wrong は NR。低確信 NR の一致した confident correct は
    /// ハードガード無しのときだけ回復。表 markdown が切れているときは correct 回復をしない
    /// （wrong の降格はする）。呼び出し失敗・不一致・低信頼は提案を維持する。
    static func applyFinalReview(
        snapshot: BreakdownSnapshot,
        audit: LLMBreakdownAudit,
        table: RevenueTableCandidates.ParsedTable,
        reviewer: any GeographyExtractionReviewing,
        docID: String,
        consolidatedSales: Double
    ) async -> (BreakdownSnapshot, LLMBreakdownAudit) {
        let shouldAsk = !snapshot.needsReview || canRecoverLowConfidence(snapshot)
        guard shouldAsk else { return (snapshot, audit) }

        let rows = snapshot.rows.map {
            GeographyExtractionReviewRow(
                label: $0.labelRaw,
                amountMillionYen: $0.amount / Financial.millionYen,
                rowKind: $0.rowKind)
        }
        let clipped = clippedReviewMarkdown(BreakdownExtractor.gridToMarkdown(table.grid))
        let periodColumns = reviewPeriodColumnValues(table)
        let reviewSamples = await JevDecisionSampler.collect {
            await reviewer.reviewExtractedGeography(
                rows: rows,
                tableMarkdown: clipped.text,
                heading: table.heading,
                caption: table.precedingCaption,
                warnings: snapshot.warnings,
                needsReview: snapshot.needsReview,
                periodColumns: periodColumns,
                tableTruncated: clipped.truncated,
                docID: docID,
                consolidatedSalesMillionYen: consolidatedSales / Financial.millionYen)
        }
        let aggregate = JevChoiceAggregate.combine(reviewSamples.map(JevChoiceAggregate.fromReview))

        var next = snapshot
        var nextAudit = audit
        let high = SegmentNoteDecision.meetsThreshold(aggregate.probability)
        var applied = false
        if aggregate.isConfident, high, aggregate.selected == reviewWrong, !snapshot.needsReview {
            next.needsReview = true
            next.warnings.append(warningFinalReviewWrong)
            applied = true
        } else if aggregate.isConfident, high, aggregate.selected == reviewCorrect,
            canRecoverLowConfidence(snapshot), !clipped.truncated
        {
            next.needsReview = false
            applied = true
        }
        let reviewCalls = reviewSamples.map { sample in
            SegmentNoteJevCallPayload(
                question: OpenRouterSegmentNoteDecider.reviewDecisionQuestion,
                options: sample.options.isEmpty ? reviewOptions : sample.options,
                selected: sample.selected,
                probability: sample.probability,
                sentences: sample.sentences,
                applied: applied && sample.selected == aggregate.selected)
        }
        if var jev = nextAudit.jev {
            jev.calls.append(contentsOf: reviewCalls)
            jev.needsReview = next.needsReview
            if applied {
                jev.applied = true
                jev.decisionSource = SegmentNoteDecision.reviewDecisionSource
            }
            nextAudit.jev = jev
        } else {
            nextAudit.jev = SegmentNoteJevAuditPayload(
                code: "", docID: docID, axis: breakdownAxisGeography,
                model: Api.openrouterDecisionsModel,
                threshold: SegmentNoteDecision.applyProbabilityThreshold,
                applied: applied, needsReview: next.needsReview, sentences: [],
                calls: reviewCalls,
                decisionSource: applied ? SegmentNoteDecision.reviewDecisionSource : nil)
        }
        let selected = aggregate.selected ?? "nil"
        let pNote = aggregate.probability.map { String($0) } ?? "nil"
        let suffix =
            "final_review=\(selected) samples=\(reviewSamples.count) \(aggregate.outcome.rawValue) p=\(pNote) applied=\(applied)"
        nextAudit.notes = nextAudit.notes.isEmpty ? suffix : nextAudit.notes + " / " + suffix
        return (next, nextAudit)
    }
}

struct OpenRouterGeographyColumnDecider: RevenueTableColumnDeciding, GeographyExtractionReviewing,
    NestedGeographyHeaderDeciding
{
    let client: any DecisionsCompleting
    var model: String = Api.openrouterDecisionsModel

    func classifyNestedGeographyHeader(
        table: RevenueTableCandidates.ParsedTable,
        header: RevenueTableCandidates.UnresolvedNestedGeographyHeader,
        docID: String
    ) async -> JevChoiceAggregate.Sample {
        await OpenRouterNestedGeographyHeaderDecider(client: client, model: model)
            .classifyNestedGeographyHeader(table: table, header: header, docID: docID)
    }

    func chooseColumn(
        columns: [RevenueTableCandidates.AmountColumn],
        tables: [RevenueTableCandidates.ParsedTable],
        fiscalYearEnd: String?,
        docID: String
    ) async -> RevenueTableColumnChoice {
        let options = columns.map(\.key) + [RevenueTableColumnNormalizer.noneOfThese]
        let unavailable = RevenueTableColumnChoice(
            selected: nil, confidence: nil, model: model, options: options)
        guard let body = Self.requestJSON(
            model: model, columns: columns, tables: tables,
            fiscalYearEnd: fiscalYearEnd, docID: docID)
        else { return unavailable }
        guard let data = await JevDecisionTransport.decide(
            client: client, requestJSON: body,
            retries: RevenueTableColumnNormalizer.jevPolicy.transportRetries,
            onFailure: "GeographyBreakdownLLMNormalizer: Jev呼び出し失敗")
        else { return unavailable }
        let answer = OpenRouterDecisionsCodec.answers(from: data)[
            RevenueTableColumnNormalizer.question]
        let choice = answer?.choice
        let probabilities = choice?.probabilities ?? [:]
        let selected = choice?.selected
        let fromProbabilities = selected.flatMap { probabilities[$0] }
        return RevenueTableColumnChoice(
            selected: selected,
            confidence: choice?.confidence ?? fromProbabilities,
            pNone: probabilities[RevenueTableColumnNormalizer.noneOfThese],
            probabilities: probabilities,
            model: model,
            options: options)
    }

    static func requestJSON(
        model: String,
        columns: [RevenueTableCandidates.AmountColumn],
        tables: [RevenueTableCandidates.ParsedTable],
        fiscalYearEnd: String?,
        docID: String
    ) -> Data? {
        let fy = fiscalYearEnd ?? "不明"
        var criteria: [String: String] = [:]
        for column in columns {
            let caption = column.caption ?? "none"
            let header = column.header.isEmpty ? "none" : column.header
            let unit = column.unit ?? "none"
            criteria[column.key] = """
                table t\(column.tableIndex) (caption above the table: \(caption), unit: \(unit)), \
                column \(column.column) (column header: \(header))
                """
        }
        criteria[RevenueTableColumnNormalizer.noneOfThese] =
            "No column holds current-fiscal-year geography external-sales amounts."
        var tableState: [[String: Any]] = []
        for table in tables {
            tableState.append([
                "table_id": "t\(table.tableIndex)",
                "caption_above_table": table.precedingCaption ?? "",
                "unit": table.unitCaption ?? "",
                "table_markdown": BreakdownExtractor.gridToMarkdown(table.grid),
            ])
        }
        let instructions = """
            The state lists 地域ごとの情報 (geographic information) table(s) from a Japanese \
            annual securities report (有価証券報告書) for the fiscal year ending \(fy), or a \
            収益の分解 table whose rows are regions. Which single column holds CURRENT \
            fiscal year (当連結会計年度 / 当事業年度, the year ending \(fy)) external sales \
            (売上高 / 外部顧客) by geography? The period can be in the caption above a table \
            or in the column header. Prior-year columns (前連結会計年度 / 前事業年度) are \
            wrong. Non-current assets / property, plant and equipment columns are wrong. \
            うち / (うち〜) inner columns are not parallel regions. Composition-ratio \
            columns are wrong. If regions are columns, choose the 合計 / 連結 total column \
            (the code expands the other columns into region rows). If regions are rows, \
            choose the current-year amount column (or 合計 when the table also has \
            business-segment columns). Do not choose none_of_these when a current-year \
            geography sales column exists.
            """
        let questions: [String: Any] = [
            RevenueTableColumnNormalizer.question: OpenRouterDecisionsCodec.choiceQuestion(
                instructions: instructions, criteria: criteria),
        ]
        return OpenRouterDecisionsCodec.requestJSON(
            model: model,
            state: [
                "doc_id": docID,
                "fiscal_year_end": fy,
                "tables": tableState,
            ],
            questions: questions)
    }

    func reviewExtractedGeography(
        rows: [GeographyExtractionReviewRow],
        tableMarkdown: String,
        heading: String,
        caption: String?,
        warnings: [String],
        needsReview: Bool,
        periodColumns: [GeographyReviewPeriodColumn],
        tableTruncated: Bool,
        docID: String,
        consolidatedSalesMillionYen: Double?
    ) async -> SegmentNoteConsultedChoice {
        let unavailable = SegmentNoteConsultedChoice(
            question: OpenRouterSegmentNoteDecider.reviewDecisionQuestion,
            selected: nil, probability: nil,
            options: GeographyBreakdownLLMNormalizer.reviewOptions, sentences: [])
        guard let body = Self.reviewRequestJSON(
            model: model, rows: rows, tableMarkdown: tableMarkdown, heading: heading,
            caption: caption, warnings: warnings, needsReview: needsReview,
            periodColumns: periodColumns, tableTruncated: tableTruncated, docID: docID,
            consolidatedSalesMillionYen: consolidatedSalesMillionYen)
        else {
            return unavailable
        }
        guard let data = await JevDecisionTransport.decide(
            client: client, requestJSON: body,
            retries: RevenueTableColumnNormalizer.jevPolicy.transportRetries,
            onFailure: "GeographyBreakdownLLMNormalizer: 最終判定のJev呼び出し失敗")
        else { return unavailable }
        return OpenRouterSegmentNoteDecider.consultedChoice(
            from: data, question: OpenRouterSegmentNoteDecider.reviewDecisionQuestion,
            options: GeographyBreakdownLLMNormalizer.reviewOptions, sentences: [])
    }

    static func reviewRequestJSON(
        model: String,
        rows: [GeographyExtractionReviewRow],
        tableMarkdown: String,
        heading: String,
        caption: String?,
        warnings: [String],
        needsReview: Bool,
        periodColumns: [GeographyReviewPeriodColumn] = [],
        tableTruncated: Bool = false,
        docID: String,
        consolidatedSalesMillionYen: Double? = nil
    ) -> Data? {
        let criteria: [String: String] = [
            GeographyBreakdownLLMNormalizer.reviewCorrect: """
                抽出された行は、当期の全社（合計／連結）列から組んだ仕向地または地域ごとの \
                外部顧客売上高の内訳である。日本のみ・単一地域も正しい。うち内数は親の \
                subtotal（非加算）として残してよい。 \
                有形固定資産・長期性資産・事業別・顧客別ではない。前期列の金額ではない。
                """,
            GeographyBreakdownLLMNormalizer.reviewWrong: """
                抽出された行は正しくない。前期列の金額、有形固定資産／長期性資産、事業別、顧客別、 \
                うち内数を加算対象の segment にしたこと、合計や列の取り違えなど、当期・全社の地域別売上ではない。 \
                period_columns の prior_only=true の金額と抽出行が一致するなら wrong。 \
                表にある地域が抽出から欠け、合計が consolidated_sales_million_yen より明らかに足りないなら wrong。
                """,
        ]
        let rowState: [[String: Any]] = rows.map {
            [
                "label": $0.label,
                "amount_million_yen": $0.amountMillionYen,
                "row_kind": $0.rowKind,
            ]
        }
        let columnState: [[String: Any]] = periodColumns.map {
            [
                "key": $0.key,
                "header": $0.header,
                "prior_only": $0.priorOnly,
                "amounts": $0.amounts,
            ]
        }
        let questions: [String: Any] = [
            OpenRouterSegmentNoteDecider.reviewDecisionQuestion: OpenRouterDecisionsCodec.choiceQuestion(
                instructions: """
                    抽出された行は、当期・会社全体の仕向地／地域別（外部顧客への売上高）の内訳として正しいか。 \
                    正しいなら correct、誤りなら wrong。前期列の金額なら wrong。 \
                    period_columns に当期列と前期列の金額がある。抽出行が前期列と一致し当期列と一致しないなら wrong。 \
                    表の地域が欠け、抽出合計が consolidated_sales_million_yen より明らかに足りないなら wrong。 \
                    欠落を correct で回復してはいけない。自信が無いときは probabilities を下げる。
                    """,
                criteria: criteria),
        ]
        var state: [String: Any] = [
            "doc_id": docID,
            "heading": heading,
            "caption_above_table": caption ?? "",
            "warnings": warnings,
            "needs_review": needsReview,
            "extracted_rows": rowState,
            "period_columns": columnState,
            "table_markdown": tableMarkdown,
            "table_truncated": tableTruncated,
        ]
        if let sales = consolidatedSalesMillionYen {
            state["consolidated_sales_million_yen"] = sales
        }
        return OpenRouterDecisionsCodec.requestJSON(
            model: model,
            state: state,
            questions: questions)
    }
}
