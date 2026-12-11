// segment-v3 スナップショット組立。売上・利益・CE・NAA を member 和集合の
// 1 行骨格に載せ、設備投資概要は別ブロック、連結は無 dimension タグ。
// セグメント資産と持分法投資残高は 2026-12 に廃止した（外部売上・利益・設備投資の 3 本に絞る）。
// 丸め幅の差額は差額行に出さず rounding_gaps に生値だけ残す。値自体は丸めない。

import Foundation

enum SegmentV3 {
    static let warningDifference = "segment_metric_differs_from_consolidated"

    static func assemble(
        segment: BreakdownSnapshotPayload,
        capitalExpenditures: BreakdownSnapshot?,
        noncurrentAssetAdditions: BreakdownSnapshot?,
        overview: BreakdownSnapshot?,
        overviewTotal: BreakdownMetricCellPayload?,
        external: BreakdownSnapshot?,
        externalSalesBasis: String? = nil,
        priorYearExternal: BreakdownSnapshot? = nil,
        edinetCode: String,
        memberPrefixes: [String: String],
        labelsByTag: [String: String]
    ) -> BreakdownSnapshotPayload {
        var index: [String: Int] = [:]
        var rows: [BreakdownRowPayload] = []

        func ensureRow(localName: String, label: String, rowKind: String) -> Int {
            if let existing = index[localName] { return existing }
            let prefix = memberPrefixes[localName]
            let keyPrefix: String?
            if localName == Xbrl.entityTotalMemberName {
                keyPrefix = prefix ?? "jpcrp_cor"
            } else {
                keyPrefix = prefix
            }
            var row = BreakdownRowPayload(
                labelRaw: localName, label: label, amount: 0, profit: nil,
                rowKind: rowKind)
            row.segmentKey = SegmentKey.make(
                edinetCode: edinetCode, localName: localName, prefix: keyPrefix).description
            row.prefix = prefix
            index[localName] = rows.count
            rows.append(row)
            return rows.count - 1
        }

        // 骨格が表由来（LLM）のとき、ラベルが XBRL member と揃わず同じセグメントが二重に足される。
        // 照合は末尾のラベルでも行い、照合できない segment 行は新しく作らない。
        // Normalizer が返す snapshot の sourceKind は "segment_info"（公開 source の segment_info_llm とは別）。
        let llmSkeleton = segment.sourceKind == breakdownSourceSegmentInfoLLM
            || segment.sourceKind == "segment_info"

        let salesBasis: String
        if let externalSalesBasis, let external, !external.rows.isEmpty {
            salesBasis = externalSalesBasis
        } else {
            salesBasis = Self.salesBasis(of: segment, external: external)
        }
        // 表から業務粗利益を読んだ骨格は、行の金額がそのまま売上セルになる。
        let tableReadBank = segment.salesBasis == segmentSalesBasisBank
        var externalSource = external ?? (
            tableReadBank || salesBasis == segmentSalesBasisExternal ? snapshotFromPayload(segment)
                : salesBasis == segmentSalesBasisBank ? bankGrossProfitSnapshot(segment) : nil)
        // 収益の分解注記から読んだ売上（`RevenueNoteSegmentSales`）はタグ付き fact ではない。
        // 利益などの出どころ（骨格の sourceKind）は変えず、売上セルだけ表由来にする。
        if external == nil, Xbrl.revenueRecognitionTextBlockTags.contains(segment.denominatorTag) {
            externalSource?.sourceKind = "html_table"
        }

        for source in segment.rows {
            let kind = SegmentMemberKind.classify(localName: source.labelRaw, label: source.label)
            // 上流（親子の二重計上の判定）が小計へ落とした行を、名称分類で segment に戻さない。
            let upstreamSubtotal = kind == .segment && source.rowKind == "subtotal"
            let position = ensureRow(
                localName: source.labelRaw, label: source.label,
                rowKind: upstreamSubtotal ? "subtotal" : SegmentMemberKind.rowKind(kind))
            rows[position].amount = source.amount
            rows[position].profit = source.profit
            rows[position].segmentBasis = source.segmentBasis
            rows[position].disclosureBasis = source.disclosureBasis
            if let profit = source.profit {
                rows[position].profitCell = cell(
                    value: profit, basis: segment.sourceKind, source: "profit",
                    decimals: source.profitCell?.decimals)
            }
        }

        if let externalSource {
            mergeMetric(
                externalSource, into: &rows, index: &index, edinetCode: edinetCode,
                memberPrefixes: memberPrefixes, labelsByTag: labelsByTag, llmSkeleton: llmSkeleton
            ) { row, amount, basis, source, decimals in
                row.externalSales = cell(
                    value: amount, basis: basis, source: source, decimals: decimals)
                if row.amount == 0 { row.amount = amount }
            }
        }

        if let priorYearExternal {
            mergeMetric(
                priorYearExternal, into: &rows, index: &index, edinetCode: edinetCode,
                memberPrefixes: memberPrefixes, labelsByTag: labelsByTag,
                createMissingRows: false, llmSkeleton: llmSkeleton
            ) { row, amount, basis, source, decimals in
                row.priorYearExternalSales = cell(
                    value: amount, basis: basis, source: source, decimals: decimals)
            }
        }

        mergeMetric(
            capitalExpenditures, into: &rows, index: &index, edinetCode: edinetCode,
            memberPrefixes: memberPrefixes, labelsByTag: labelsByTag, llmSkeleton: llmSkeleton
        ) { row, amount, basis, source, decimals in
            row.capitalExpenditures = cell(
                value: amount, basis: basis, source: source, decimals: decimals)
        }
        mergeMetric(
            noncurrentAssetAdditions, into: &rows, index: &index, edinetCode: edinetCode,
            memberPrefixes: memberPrefixes, labelsByTag: labelsByTag, llmSkeleton: llmSkeleton
        ) { row, amount, basis, source, decimals in
            row.noncurrentAssetAdditions = cell(
                value: amount, basis: basis, source: source, decimals: decimals)
        }
        if capitalExpenditures == nil, let overview {
            let operatingOverview = overview.rows.filter { $0.rowKind == "segment" }
            if !operatingOverview.isEmpty {
                mergeMetric(
                    overview, into: &rows, index: &index, edinetCode: edinetCode,
                    memberPrefixes: memberPrefixes, labelsByTag: labelsByTag,
                    skipCorporateShared: true, createMissingRows: false, llmSkeleton: llmSkeleton
                ) { row, amount, basis, source, decimals in
                    if row.capitalExpenditures == nil {
                        row.capitalExpenditures = cell(
                            value: amount, basis: basis, source: source, decimals: decimals)
                    }
                }
            }
        }

        demoteAggregateParents(&rows, fallbackTotal: segment.denominator)

        applyExplicitZeros(&rows)
        let differenced = addDifferenceRows(
            rows, edinetCode: edinetCode,
            metrics: differenceMetrics(
                capitalExpenditures: capitalExpenditures,
                noncurrentAssetAdditions: noncurrentAssetAdditions,
                external: externalSource, segment: segment))
        rows = differenced.rows

        let assignment = SegmentOverviewAssign.assign(
            overview: overview, overviewTotal: overviewTotal, segmentRows: rows,
            edinetCode: edinetCode)

        var warnings = segment.warnings
        for snapshot in [capitalExpenditures, noncurrentAssetAdditions, overview, external]
            .compactMap({ $0 })
        {
            for warning in snapshot.warnings where !warnings.contains(warning) {
                warnings.append(warning)
            }
        }
        for warning in assignment.warnings where !warnings.contains(warning) {
            warnings.append(warning)
        }
        if !differenced.beyondTolerance.isEmpty, !warnings.contains(warningDifference) {
            warnings.append(warningDifference)
        }
        let needsReview = segment.needsReview
            || [capitalExpenditures, noncurrentAssetAdditions, overview]
                .compactMap { $0 }.contains { requiresReview($0) }
            || assignment.needsReview

        var out = segment
        out.rows = rows
        out.warnings = warnings
        out.needsReview = needsReview
        out.flow = nil
        out.flowMetric = nil
        out.salesBasis = salesBasis
        out.roundingGaps = differenced.roundingGaps.isEmpty ? nil : differenced.roundingGaps
        out.capitalExpendituresTotals = totals(capitalExpenditures)
        out.noncurrentAssetAdditionsTotals = totals(noncurrentAssetAdditions)
        out.overview = SegmentOverviewPayload(
            total: assignment.total, categories: assignment.categories)
        out.capitalExpendituresOverview = nil
        return out
    }

    /// 設備投資の内訳合計が連結総額・表の小計とずれているだけの警告は注記に留め、要確認にしない。
    /// 値は開示どおりで、ずれは「その他」「新設分」など内訳に載らない支出で起きるため。
    static func isInformationalCapexWarning(_ warning: String) -> Bool {
        warning.hasSuffix("_segment_sum_far_from_total")
            || warning == "capital_expenditures_overview_subtotal_differs_from_segment_sum"
    }

    /// スナップショットの `needsReview` のうち、注記扱いの警告だけが理由のものを除く。
    static func requiresReview(_ snapshot: BreakdownSnapshot) -> Bool {
        guard snapshot.needsReview else { return false }
        if !snapshot.warnings.isEmpty, snapshot.warnings.allSatisfy(isInformationalCapexWarning) {
            return false
        }
        return true
    }

    /// 表由来（LLM）の骨格に XBRL の member が足されたあと、子の合計に一致する親・合計の行
    /// （「連結（非継続事業調整前）」「TotalOfReportableSegments…」など）が segment のまま残り、
    /// 連結を 5% 超える二重計上になっているとき、その行を `subtotal` にする。判定は
    /// `BreakdownNormalizer.demoteAggregateParentSegments`（社名・member 名は見ない）。
    /// 子が親の売上の分解（利益は「−」）なら、親ではなく子を `subtotal` にする。
    static func demoteAggregateParents(_ rows: inout [BreakdownRowPayload], fallbackTotal: Double) {
        let entity = rows.first { $0.rowKind == breakdownRowKindEntityTotal }?.amount
        let total = (entity ?? 0) > 0 ? entity : (fallbackTotal > 0 ? fallbackTotal : nil)
        var kinds: [String: String] = [:]
        var amounts: [String: Double] = [:]
        var profits: [String: Double] = [:]
        for (index, row) in rows.enumerated()
        where row.rowKind == "segment" || row.rowKind == "reconciling" {
            kinds["\(index)"] = row.rowKind
            amounts["\(index)"] = row.amount
            if let profit = row.profit { profits["\(index)"] = profit }
        }
        let decompositionChildren = BreakdownNormalizer.demoteAggregateParentSegments(
            kinds: &kinds, amounts: amounts, total: total, profits: profits)
        for (key, kind) in kinds where kind == "subtotal" {
            if let index = Int(key) { rows[index].rowKind = "subtotal" }
        }
        // 売上の分解の列（利益は「−」）に利益 0 を出さない（開示が無いものはキーを省く）。
        for key in decompositionChildren {
            guard let index = Int(key) else { continue }
            rows[index].profit = nil
            rows[index].profitCell = nil
        }
    }

    /// 応答で単一か複数かが分かるようにする。90%省略の 1 行は `disclosure_basis` が既に言うので付けない。
    static func segmentStructure(
        classification: SegmentNotePatternClass?, rows: [BreakdownRowPayload]
    ) -> String? {
        switch classification {
        case .singleSegment: return segmentStructureSingle
        case .multipleSegments: return segmentStructureMultiple
        case .omittedDominant90pct: return nil
        default:
            let segments = rows.filter { $0.rowKind == "segment" }.count
            return segments >= 2 ? segmentStructureMultiple : nil
        }
    }

    /// 設備投資等の概要の出どころ。HTML 表にカテゴリ行があるときだけ HTML、無ければタグ付き fact。
    /// HTML が総額 1 行だけのとき（5283 / 4680 / 3199）に fact のカテゴリ行を捨てない。
    static func pickOverview(html: BreakdownSnapshot?, facts: BreakdownSnapshot?) -> BreakdownSnapshot? {
        func hasCategories(_ snapshot: BreakdownSnapshot?) -> Bool {
            snapshot?.rows.contains { $0.rowKind == "segment" || $0.rowKind == "reconciling" } ?? false
        }
        if hasCategories(html) { return html }
        return facts ?? html
    }

    static func salesBasis(of segment: BreakdownSnapshotPayload, external: BreakdownSnapshot?)
        -> String
    {
        if let external, !external.rows.isEmpty { return segmentSalesBasisExternal }
        if let basis = segment.salesBasis { return basis }
        let tag = segment.denominatorTag
        if Xbrl.segmentIntersegmentInclusiveRevenueTags.contains(tag) {
            return segmentSalesBasisIntersegmentInclusive
        }
        if Xbrl.segmentBankGrossProfitTags.contains(tag) { return segmentSalesBasisBank }
        if Xbrl.segmentInsuranceRevenueTags.contains(tag) { return segmentSalesBasisInsurance }
        if Xbrl.segmentTrueExternalRevenueTags.contains(tag) { return segmentSalesBasisExternal }
        return segmentSalesBasisExternal
    }

    /// 銀行は外部顧客への売上高を持たないので、セグメント表の業務粗利益（`segmentBankGrossProfitTags`）を
    /// `external_sales` のセルに載せる（`sales_basis=bank`。経常収益ではない）。報告セグメントの行が
    /// すべて揃い、行の和が分母（連結の業務粗利益）に一致するときだけ採る。
    static func bankGrossProfitSnapshot(_ payload: BreakdownSnapshotPayload) -> BreakdownSnapshot? {
        guard Xbrl.segmentBankGrossProfitTags.contains(payload.denominatorTag),
            payload.denominator != 0
        else { return nil }
        let additive = payload.rows.filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
        guard additive.contains(where: { $0.rowKind == "segment" }),
            SegmentExternalSales.matches(additive.reduce(0) { $0 + $1.amount }, payload.denominator)
        else { return nil }
        // 業務粗利益セルの丸め幅は同じ表の利益セルの decimals に揃える（差額が丸めか実差かを見分けるため）。
        var snapshot = snapshotFromPayload(payload)
        snapshot.rows = zip(snapshot.rows, payload.rows).map { row, source in
            var row = row
            row.decimals = row.decimals ?? source.profitCell?.decimals
            return row
        }
        return snapshot
    }

    private static func snapshotFromPayload(_ payload: BreakdownSnapshotPayload) -> BreakdownSnapshot {
        BreakdownSnapshot(
            axis: payload.axis, denominator: payload.denominator,
            denominatorTag: payload.denominatorTag,
            rows: payload.rows.map {
                BreakdownRow(
                    labelRaw: $0.labelRaw, label: $0.label, amount: $0.amount, share: nil,
                    profit: $0.profit, rowKind: $0.rowKind, decimals: $0.externalSales?.decimals)
            },
            sourceKind: payload.sourceKind, needsReview: payload.needsReview,
            warnings: payload.warnings)
    }

    private static func cell(
        value: Double, basis: String, source: String, decimals: Int? = nil
    ) -> BreakdownMetricCellPayload {
        BreakdownMetricCellPayload(value: value, basis: basis, source: source, decimals: decimals)
    }

    private static func totals(_ snapshot: BreakdownSnapshot?) -> CapexMetricTotalsPayload? {
        guard let snapshot, snapshot.denominator != 0 else { return nil }
        let decimals = snapshot.rows.first { $0.labelRaw == Xbrl.entityTotalMemberName }?.decimals
        return CapexMetricTotalsPayload(
            denominator: snapshot.denominator, denominatorTag: snapshot.denominatorTag,
            decimals: decimals)
    }

    private static func mergeMetric(
        _ snapshot: BreakdownSnapshot?,
        into rows: inout [BreakdownRowPayload],
        index: inout [String: Int],
        edinetCode: String,
        memberPrefixes: [String: String],
        labelsByTag: [String: String],
        skipCorporateShared: Bool = false,
        createMissingRows: Bool = true,
        llmSkeleton: Bool = false,
        write: (inout BreakdownRowPayload, Double, String, String, Int?) -> Void
    ) {
        guard let snapshot else { return }
        for source in snapshot.rows {
            if skipCorporateShared, source.labelRaw == "CorporateSharedMember" { continue }
            if skipCorporateShared, SegmentLabelMatch.isOverviewCorporateShared(source.label ?? "") {
                continue
            }
            let kind = SegmentMemberKind.classify(
                localName: source.labelRaw, label: source.label ?? labelsByTag[source.labelRaw])
            let label = source.label ?? labelsByTag[source.labelRaw] ?? source.labelRaw
            let position: Int
            if let existing = index[source.labelRaw] {
                position = existing
            } else if let matched = rows.firstIndex(where: { row in
                // 骨格が本文・Jev 由来（labelRaw が日本語ラベル）のとき、同じ表示名の member を
                // 別の行にしない（3909: 同じセグメントが 2 行になり、和が連結の 2 倍近くになる）。
                row.prefix == nil && row.rowKind == SegmentMemberKind.rowKind(kind)
                    && SegmentLabelMatch.compact(row.label) == SegmentLabelMatch.compact(label)
                    && !SegmentLabelMatch.compact(label).isEmpty
            }) ?? (llmSkeleton && kind == .segment
                ? SegmentLabelMatch.uniqueLeafMatch(
                    label: label, rows: rows, rowKind: SegmentMemberKind.rowKind(kind))
                : nil) {
                position = matched
                index[source.labelRaw] = matched
                if let prefix = memberPrefixes[source.labelRaw] {
                    rows[matched].prefix = prefix
                    rows[matched].segmentKey = SegmentKey.make(
                        edinetCode: edinetCode, localName: source.labelRaw, prefix: prefix
                    ).description
                }
            } else if !createMissingRows || (llmSkeleton && kind == .segment)
                || (llmSkeleton && Self.isExtensionSegmentNamedMember(source.labelRaw, kind: kind))
            {
                // 概要のカテゴリは報告セグメントとは限らない（「新設によるもの」、概要だけの member）。
                // 既にある行にだけセルを載せ、行は増やさない。載らなかった分は overview.categories に残る。
                continue
            } else {
                let prefix = memberPrefixes[source.labelRaw]
                var row = BreakdownRowPayload(
                    labelRaw: source.labelRaw, label: label, amount: 0, profit: nil,
                    rowKind: SegmentMemberKind.rowKind(kind))
                row.segmentKey = SegmentKey.make(
                    edinetCode: edinetCode, localName: source.labelRaw, prefix: prefix).description
                row.prefix = prefix
                position = rows.count
                index[source.labelRaw] = position
                rows.append(row)
            }
            write(
                &rows[position], source.amount, snapshot.sourceKind, snapshot.denominatorTag,
                source.decimals)
        }
    }

    /// 会社拡張の報告セグメント member（`...ReportableSegmentMember`）が、名前に Corporate を含むだけで
    /// 調整・全社に分類されたもの（8303 の CorporateBusiness＝法人業務）。表由来の骨格には行を足さない。
    private static func isExtensionSegmentNamedMember(_ localName: String, kind: SegmentMemberKind) -> Bool {
        switch kind {
        case .reconciling, .corporate, .elimination:
            return localName.hasSuffix("ReportableSegmentMember")
        default:
            return false
        }
    }

    private static func applyExplicitZeros(_ rows: inout [BreakdownRowPayload]) {
        for index in rows.indices {
            if let sales = rows[index].externalSales, sales.value == 0 {
                rows[index].externalSales?.basis = breakdownMetricCellBasisExplicitZero
            }
            if let ce = rows[index].capitalExpenditures, ce.value == 0 {
                rows[index].capitalExpenditures?.basis = breakdownMetricCellBasisExplicitZero
            }
            if let naa = rows[index].noncurrentAssetAdditions, naa.value == 0 {
                rows[index].noncurrentAssetAdditions?.basis = breakdownMetricCellBasisExplicitZero
            }
        }
    }

    private struct DifferenceSpec {
        var key: String
        var read: (BreakdownRowPayload) -> Double?
        var decimals: (BreakdownRowPayload) -> Int?
        var write: (inout BreakdownRowPayload, BreakdownMetricCellPayload) -> Void
        var consolidated: Double?
        var consolidatedDecimals: Int?
        var source: String
    }

    struct DifferenceResult {
        var rows: [BreakdownRowPayload]
        var roundingGaps: [String: Double]
        var beyondTolerance: [String]
    }

    private static func differenceMetrics(
        capitalExpenditures: BreakdownSnapshot?,
        noncurrentAssetAdditions: BreakdownSnapshot?, external: BreakdownSnapshot?,
        segment: BreakdownSnapshotPayload
    ) -> [DifferenceSpec] {
        [
            DifferenceSpec(
                key: segmentCellExternalSales,
                read: { $0.externalSales?.value },
                decimals: { $0.externalSales?.decimals },
                write: { $0.externalSales = $1 },
                consolidated: entityAmount(external?.rows.map(payloadRow) ?? [])
                    ?? nonzero(external?.denominator)
                    ?? (external == nil && (Xbrl.segmentTrueExternalRevenueTags.contains(
                        segment.denominatorTag)
                        || Xbrl.segmentBankGrossProfitTags.contains(segment.denominatorTag))
                        ? entityAmount(segment.rows) ?? nonzero(segment.denominator) : nil),
                consolidatedDecimals: entityDecimals(external?.rows ?? []),
                source: external?.denominatorTag ?? segment.denominatorTag),
            DifferenceSpec(
                key: segmentCellCapitalExpenditures,
                read: { $0.capitalExpenditures?.value },
                decimals: { $0.capitalExpenditures?.decimals },
                write: { $0.capitalExpenditures = $1 },
                consolidated: entityAmount(capitalExpenditures?.rows.map(payloadRow) ?? [])
                    ?? nonzero(capitalExpenditures?.denominator),
                consolidatedDecimals: entityDecimals(capitalExpenditures?.rows ?? []),
                source: capitalExpenditures?.denominatorTag ?? segmentCellCapitalExpenditures),
            DifferenceSpec(
                key: segmentCellNoncurrentAssetAdditions,
                read: { $0.noncurrentAssetAdditions?.value },
                decimals: { $0.noncurrentAssetAdditions?.decimals },
                write: { $0.noncurrentAssetAdditions = $1 },
                consolidated: entityAmount(noncurrentAssetAdditions?.rows.map(payloadRow) ?? [])
                    ?? nonzero(noncurrentAssetAdditions?.denominator),
                consolidatedDecimals: entityDecimals(noncurrentAssetAdditions?.rows ?? []),
                source: noncurrentAssetAdditions?.denominatorTag
                    ?? segmentCellNoncurrentAssetAdditions),
            DifferenceSpec(
                key: segmentWaterfallMetricProfit,
                read: { $0.profitCell?.value ?? $0.profit },
                decimals: { $0.profitCell?.decimals },
                write: { $0.profitCell = $1; $0.profit = $1.value },
                consolidated: entityProfit(segment.rows),
                consolidatedDecimals: nil,
                source: "profit"),
        ]
    }

    private static func payloadRow(_ row: BreakdownRow) -> BreakdownRowPayload {
        BreakdownRowPayload(
            labelRaw: row.labelRaw, label: row.label ?? row.labelRaw, amount: row.amount,
            profit: row.profit, rowKind: row.rowKind)
    }

    private static func entityAmount(_ rows: [BreakdownRowPayload]) -> Double? {
        rows.first {
            $0.labelRaw == Xbrl.entityTotalMemberName || $0.rowKind == breakdownRowKindEntityTotal
        }?.amount
    }

    private static func entityProfit(_ rows: [BreakdownRowPayload]) -> Double? {
        rows.first {
            $0.labelRaw == Xbrl.entityTotalMemberName || $0.rowKind == breakdownRowKindEntityTotal
        }?.profit
    }

    private static func nonzero(_ value: Double?) -> Double? {
        guard let value, value != 0 else { return nil }
        return value
    }

    private static func entityDecimals(_ rows: [BreakdownRow]) -> Int? {
        rows.first {
            $0.labelRaw == Xbrl.entityTotalMemberName || $0.rowKind == breakdownRowKindEntityTotal
        }?.decimals
    }

    private static func addDifferenceRows(
        _ rows: [BreakdownRowPayload], edinetCode: String, metrics: [DifferenceSpec]
    ) -> DifferenceResult {
        var out = rows
        var difference = BreakdownRowPayload(
            labelRaw: "差額", label: "差額", amount: 0, profit: nil,
            rowKind: breakdownRowKindDifference)
        difference.segmentKey = SegmentKey.text(edinetCode: edinetCode, label: "差額").description
        var anyVisible = false
        var roundingGaps: [String: Double] = [:]
        var beyond: [String] = []
        for metric in metrics {
            guard let consolidated = metric.consolidated else { continue }
            let additiveRows = out.filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
            let parts = additiveRows.compactMap(metric.read)
            guard !parts.isEmpty else { continue }
            let additive = parts.reduce(0, +)
            let gap = consolidated - additive
            if gap == 0 { continue }
            let decimals = metric.consolidatedDecimals
                ?? additiveRows.compactMap(metric.decimals).min()
            if isSegmentRoundingGap(
                gap: gap, decimals: decimals, summedRowCount: parts.count)
            {
                roundingGaps[metric.key] = gap
                continue
            }
            anyVisible = true
            beyond.append(metric.key)
            metric.write(
                &difference,
                BreakdownMetricCellPayload(
                    value: gap, basis: breakdownSourceXbrlFacts, source: metric.source,
                    decimals: decimals))
        }
        if anyVisible { out.append(difference) }
        return DifferenceResult(rows: out, roundingGaps: roundingGaps, beyondTolerance: beyond)
    }
}
