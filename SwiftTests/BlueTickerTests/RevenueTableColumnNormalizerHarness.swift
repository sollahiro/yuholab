// 収益分解表を列選択 + 行組立で BreakdownSnapshot にする経路。本番は呼ばないので本体から移した。
// 表の読み取り（`RevenueTableCandidates` / `RevenueTableStructure`）を確かめる golden テストが通る。

import Foundation

@testable import BlueTickerCore

extension RevenueTableColumnNormalizer {
    static let warningGroupSumMismatch = "revenue_recognition_group_sum_mismatch"

    static let warningTableSumMismatch = "revenue_recognition_table_sum_mismatch"

    static let warningNoCategoryRows = "revenue_recognition_no_category_rows"

    static let warningCategoryRowsDropped = "revenue_recognition_category_rows_dropped"

    static let warningCustomerOrTimingAxis = "revenue_recognition_customer_or_timing_axis_only"

    static let warningGeographyAxisOnly = "revenue_recognition_geography_axis_only"

    static let warningDenominatorUndercoverage = "revenue_recognition_denominator_undercoverage"

    static let warningPriorPeriod = "revenue_recognition_prior_period_table"

    static let warningSingleRowTable = "revenue_recognition_single_row_table"

    static let warningZeroEmittedSum = "revenue_recognition_zero_emitted_sum"

    /// 明細合計が分母の 95% を切ったら不足（表合計が無く連結売上に落ちる 6620）。
    static let coverageFloor: Double = 0.95

    /// カテゴリ行だけ。合計行・グリッドの「その他の収益（注）」ではカバー不足を免除しない。
    static let recognizedOtherRevenueMarkers = ["その他の源泉", "その他の収益", "その他収益"]

    static func normalize(
        _ result: ExtractedBreakdown,
        consolidatedSales: Double?,
        decider: any RevenueTableColumnDeciding,
        fiscalYearEnd: String?,
        docID: String,
        denominatorTag: String? = nil,
        rowRoleDecider: (any RevenueTableRowRoleDeciding)? = nil
    ) async -> (snapshot: BreakdownSnapshot?, audit: LLMBreakdownAudit?) {
        guard !result.tables.isEmpty else { return (nil, nil) }
        let parsed = RevenueTableCandidates.parse(tables: result.tables)
        let columns = RevenueTableCandidates.amountColumns(in: parsed)
        guard !columns.isEmpty else { return (nil, nil) }

        let constraint = RevenueTableStructure.axisConstraint(tables: parsed)
        let offered = offeredColumns(columns, tables: parsed, constraint: constraint)
        let offeredTables = parsed.filter { table in
            offered.contains { $0.tableIndex == table.tableIndex }
        }
        let columnSamples = await JevDecisionSampler.collect(count: jevPolicy.sampling.sampleCount) {
            await decider.chooseColumn(
                columns: offered, tables: offeredTables, fiscalYearEnd: fiscalYearEnd, docID: docID)
        }
        let columnAggregate = JevChoiceAggregate.combine(
            columnSamples.map(JevChoiceAggregate.fromColumn))
        let choice = JevChoiceAggregate.columnChoice(from: columnAggregate)
        var resolved = resolveSelection(choice, columns: offered)
        resolved = preferProductAxis(
            resolved, columns: offered, tables: parsed, constraint: constraint)
        let jev = SegmentNoteJevAuditPayload(
            code: "", docID: docID, axis: breakdownAxisProductService,
            model: choice.model, threshold: jevPolicy.auditThreshold,
            applied: false, needsReview: false, sentences: [],
            calls: publishedColumnCalls(
                samples: columnSamples.map(JevChoiceAggregate.fromColumn),
                options: choice.options.isEmpty
                    ? offered.map(\.key) + [noneOfThese] : choice.options,
                resolved: resolved))
        let pNoneNote = choice.pNone.map { String($0) } ?? "nil"
        let medianNote = columnAggregate.probability.map { String($0) } ?? "nil"
        var notes =
            "jev_column=\(choice.selected ?? "nil") samples=\(columnSamples.count) \(columnAggregate.outcome.rawValue) median=\(medianNote) p_none=\(pNoneNote)"
        if let resolved, resolved.forceReview {
            notes += " overridden=\(resolved.key)"
        }
        var audit = LLMBreakdownAudit(
            sourceTableIndex: nil, periodColumn: resolved?.key ?? choice.selected, unit: "",
            profitDisclosed: false,
            notes: notes,
            jev: jev,
            columnJev: jev)

        guard let resolved else {
            return (nil, audit)
        }
        guard let column = columns.first(where: { $0.key == resolved.key }),
              var table = parsed.first(where: { $0.tableIndex == column.tableIndex })
        else { return (nil, audit) }
        // 品目の直後の金額なし行で、見出しか直前品目の説明かが構造で決まらないものは Jev に聞く。
        if let rowRoleDecider {
            let (descriptions, roleNotes) = await RevenueTableRowRoleJev.descriptionRows(
                grid: table.grid, decider: rowRoleDecider, docID: docID)
            if !roleNotes.isEmpty {
                audit.notes += " row_role=\(roleNotes.joined(separator: ","))"
            }
            if !descriptions.isEmpty,
               let reparsed = RevenueTableCandidates.parse(
                   tables: result.tables, descriptionRows: [table.tableIndex: descriptions]
               ).first(where: { $0.tableIndex == table.tableIndex })
            {
                table = reparsed
                audit.notes += " description_rows=\(descriptions.sorted())"
            }
        }

        let sourceHadCategoryRows = !table.items.isEmpty
        let confidence = choice.confidence
        let belowThreshold = confidence.map { $0 < confidenceThreshold } ?? true
        let columnUncertain = !columnAggregate.isConfident
        var (built, groupSumReview) = RevenueTableCandidates.buildRows(
            table: table, column: column.column)
        let parallelUnresolved = RevenueTableCandidates.parallelDimensionsUnresolved(
            table: table, column: column.column)
        var transposedWholeCompany: Double?
        if built.isEmpty && !parallelUnresolved {
            let transposed = RevenueTableCandidates.transposeMetricRow(
                table: table, wholeCompanyColumn: column.column)
            built = transposed.rows
            transposedWholeCompany = transposed.wholeCompanyAmount
            groupSumReview = false
        }
        let tableTotal = RevenueTableCandidates.tableTotal(
            table: table, column: column.column)
        let tableSumReview = transposedWholeCompany == nil
            && RevenueTableCandidates.tableSumMismatch(
                rows: built, table: table, column: column.column, cap: tableTotal?.amount)

        let scale = BreakdownLLMAmountScale.scaling(
            declaredUnit: "other",
            tables: result.tables,
            sourceTableIndex: table.tableIndex,
            rawAmounts: built.isEmpty ? [tableTotal?.amount].compactMap { $0 } : built.map(\.amount),
            consolidatedSales: consolidatedSales
        )
        var warnings: [String] = []
        let selectedAxis = RevenueTableStructure.tableAxis(of: table)
        let customerReview = selectedAxis == .customer || selectedAxis == .timing
            || constraint == .customerOrTimingOnly
        let geographyReview = selectedAxis == .geography || constraint == .geographyOnly
        let priorReview = table.period == "前期" || isPriorOnlyColumn(column, table: table)
        let droppedCategoryRows = built.isEmpty && sourceHadCategoryRows
        var needsReview = belowThreshold || columnUncertain || groupSumReview || tableSumReview
            || resolved.forceReview || built.isEmpty || parallelUnresolved
            || customerReview || geographyReview || priorReview
        if belowThreshold { warnings.append(warningLowConfidence) }
        switch columnAggregate.outcome {
        case .disagreement:
            warnings.append(JevDecision.warningSampleDisagreement)
        case .insufficient:
            warnings.append(JevDecision.warningSampleInsufficient)
        case .allFailed, .agreed:
            break
        }
        if resolved.forceReview { warnings.append(warningNoneOfTheseOverridden) }
        if groupSumReview && !parallelUnresolved { warnings.append(warningGroupSumMismatch) }
        if tableSumReview { warnings.append(warningTableSumMismatch) }
        if parallelUnresolved { warnings.append(warningParallelDimensions) }
        if built.isEmpty { warnings.append(warningNoCategoryRows) }
        if droppedCategoryRows { warnings.append(warningCategoryRowsDropped) }
        if customerReview { warnings.append(warningCustomerOrTimingAxis) }
        if geographyReview { warnings.append(warningGeographyAxisOnly) }
        if priorReview { warnings.append(warningPriorPeriod) }
        BreakdownLLMAmountScale.applyPublicFlags(
            scale, needsReview: &needsReview, warnings: &warnings)
        let multiplier = scale.multiplier

        let denominator: Double
        let resolvedDenomTag: String
        if let transposedWholeCompany {
            denominator = transposedWholeCompany * multiplier
            resolvedDenomTag = denominatorTag ?? "llm_table_subtotal"
        } else if let tableTotal {
            denominator = tableTotal.amount * multiplier
            resolvedDenomTag = denominatorTag ?? "llm_table_subtotal"
        } else if let consolidatedSales, consolidatedSales != 0 {
            denominator = consolidatedSales
            resolvedDenomTag = denominatorTag ?? "income_statement.sales"
        } else {
            return (nil, audit)
        }
        guard denominator != 0 else { return (nil, audit) }
        if transposedWholeCompany == nil, !built.isEmpty {
            let tableUnitCap = denominator / multiplier
            if RevenueTableCandidates.emittedSumExceedsCap(built, cap: tableUnitCap) {
                needsReview = true
                if !warnings.contains(warningTableSumMismatch) {
                    warnings.append(warningTableSumMismatch)
                }
            }
        }
        if transposedWholeCompany == nil, !built.isEmpty, !hasRecognizedOtherRevenue(table),
           let tableTotal
        {
            built += RevenueTableCandidates.otherSourceRevenueRows(
                table: table, column: column.column, rows: built, grandTotal: tableTotal.amount)
        }
        if built.isEmpty {
            audit.sourceTableIndex = table.tableIndex
            audit.periodColumn = column.key
            audit.unit = scale.headerToken ?? table.unitCaption ?? ""
            stampJev(&audit, applied: false, needsReview: true)
            return (BreakdownSnapshot(
                axis: breakdownAxisProductService,
                denominator: denominator,
                denominatorTag: resolvedDenomTag,
                rows: [],
                sourceKind: "revenue_recognition",
                needsReview: true,
                warnings: warnings
            ), audit)
        }

        var rows: [BreakdownRow] = []
        for row in built {
            let yen = row.amount * multiplier
            let label = RevenueTableCandidates.displayLabel(
                categoryGroup: row.categoryGroup, category: row.category)
            rows.append(BreakdownRow(
                labelRaw: row.category ?? row.categoryGroup,
                label: label,
                amount: yen,
                share: yen / denominator,
                profit: nil,
                rowKind: row.rowKind,
                categoryGroup: row.categoryGroup,
                category: row.category
            ))
        }
        let segments = rows.filter { $0.rowKind == "segment" }
        let emitted = segments.reduce(0.0) { $0 + $1.amount }
        if isPubliclyInsufficientRevenueRecognition(
            segmentCount: segments.count, emittedSum: emitted)
        {
            needsReview = true
            if segments.count <= 1, !warnings.contains(warningSingleRowTable) {
                warnings.append(warningSingleRowTable)
            }
            if emitted == 0, !warnings.contains(warningZeroEmittedSum) {
                warnings.append(warningZeroEmittedSum)
            }
        }
        if !rows.isEmpty, !hasRecognizedOtherRevenue(table) {
            let covered = emitted + rows.filter { $0.rowKind == "reconciling" }
                .reduce(0.0) { $0 + $1.amount }
            if abs(denominator) > 0, covered / abs(denominator) < coverageFloor {
                needsReview = true
                if !warnings.contains(warningDenominatorUndercoverage) {
                    warnings.append(warningDenominatorUndercoverage)
                }
            }
        }

        SegmentInfoPublishGuards.apply(
            rows: rows, allTables: parsed, selectedTable: table, selectedColumn: column,
            fiscalYearEnd: fiscalYearEnd, needsReview: &needsReview, warnings: &warnings)

        audit.sourceTableIndex = table.tableIndex
        audit.periodColumn = column.key
        audit.unit = scale.headerToken ?? table.unitCaption ?? ""
        stampJev(&audit, applied: !belowThreshold && columnAggregate.isConfident, needsReview: needsReview)

        let snapshot = BreakdownSnapshot(
            axis: breakdownAxisProductService,
            denominator: denominator,
            denominatorTag: resolvedDenomTag,
            rows: rows,
            sourceKind: "revenue_recognition",
            needsReview: needsReview,
            warnings: warnings
        )
        return (snapshot, audit)
    }

    private static func stampJev(
        _ audit: inout LLMBreakdownAudit, applied: Bool, needsReview: Bool
    ) {
        func apply(_ payload: SegmentNoteJevAuditPayload?) -> SegmentNoteJevAuditPayload? {
            guard var payload else { return nil }
            payload.applied = applied
            payload.needsReview = needsReview
            for index in payload.calls.indices
            where payload.calls[index].question == question {
                payload.calls[index].applied = applied
            }
            return payload
        }
        audit.jev = apply(audit.jev)
        audit.columnJev = apply(audit.columnJev)
    }

    /// 免除は明細のカテゴリ行だけ。合計行やグリッドに「その他の収益（注）」があっても
    /// 付随収入 1 行だけではカバー不足を止めない（6620 本番表）。
    static func hasRecognizedOtherRevenue(
        _ table: RevenueTableCandidates.ParsedTable
    ) -> Bool {
        func hit(_ text: String) -> Bool {
            recognizedOtherRevenueMarkers.contains { text.contains($0) }
        }
        return table.items.contains { hit($0.label) || hit($0.group) }
    }
}
