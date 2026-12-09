import Foundation

/// セグメント情報に売上（収益）が無い書類の売上を、収益の分解注記の「合計」行から読む。
///
/// セグメント情報には売上総利益・利益・資産だけがあり、区分別の収益は収益の注記で
/// 「列=報告セグメント / 行=合計」の表（タグ無し）にある型（8058 三菱商事の 2022 年提出以降）。
/// 列と member の対応はラベルの一致だけで決め、全ての報告セグメントが対応し、
/// 区分の和が表の合計列と連結売上に一致するときだけ採る。差額は埋めない。
enum RevenueNoteSegmentSales {

    static func normalize(
        xbrlDir: URL, consolidatedSales: Double?, tables segmentTables: [BreakdownTable],
        labelsByTag: [String: String]
    ) -> BreakdownSnapshot? {
        guard let consolidatedSales, consolidatedSales > 0 else { return nil }
        let facts = BreakdownExtractor.extractFactsByDimension(
            xbrlDir: xbrlDir, dimensionKeywords: Xbrl.businessSegmentDimensionKeywords,
            contextMap: BreakdownExtractor.loadDimensionContextMap(xbrlDir: xbrlDir))
        // 区分別の売上タグがある書類は対象外（タグ付きの値を使う経路が正本）。
        guard !facts.isEmpty, !BreakdownExtractor.factsContainRecognizedAmountTag(facts),
            let noteTag = noteTag(xbrlDir: xbrlDir)
        else { return nil }
        let rr = BreakdownExtractor.extractRevenueRecognitionInfo(xbrlDir: xbrlDir)
        guard let synthetic = salesFacts(
            tables: rr.tables, facts: facts, labelsByTag: labelsByTag,
            consolidatedSales: consolidatedSales, tag: noteTag)
        else { return nil }
        let input = ExtractedBreakdown(
            method: "xbrl_facts", tables: segmentTables, facts: facts + synthetic,
            rowLabelsByTag: StatementNotesResolver.segmentNoteRowLabels(xbrlDir: xbrlDir))
        return BreakdownNormalizer.normalize(
            input, consolidatedSales: consolidatedSales, labelsByTag: labelsByTag,
            reportableSegmentAxis: true, salesTagOverride: noteTag)
    }

    /// 収益の注記の TextBlock タグ。値の由来として行と分母に載せる。
    private static func noteTag(xbrlDir: URL) -> String? {
        Xbrl.revenueRecognitionTextBlockTags.sorted().first {
            XBRLUtils.extractTextblockHtml(in: xbrlDir, textblockTag: $0) != nil
        }
    }

    /// 当期の表の「合計」行を、区分 member の当期 fact に読み替える。条件を満たす表が
    /// ちょうど 1 つでなければ nil。
    static func salesFacts(
        tables: [BreakdownTable], facts: [BreakdownFact], labelsByTag: [String: String],
        consolidatedSales: Double, tag: String
    ) -> [BreakdownFact]? {
        // 区分別の当期の期間値を持つ member が、表の列と対応させる相手。
        var templates: [String: BreakdownFact] = [:]
        var entityTemplate: BreakdownFact?
        for fact in facts.sorted(by: { ($0.tag, $0.contextRef) < ($1.tag, $1.contextRef) })
        where fact.contextRef.hasPrefix("CurrentYearDuration")
            && !fact.contextRef.contains("NonConsolidatedMember")
        {
            if let member = XBRLUtils.primaryBreakdownMember(fact.dimensions) {
                if templates[member] == nil { templates[member] = fact }
            } else if entityTemplate == nil {
                entityTemplate = fact
            }
        }
        guard let entityTemplate else { return nil }
        let reportable = Set(
            templates.keys.filter {
                !Xbrl.segmentSubtotalMemberNames.contains($0)
                    && !BreakdownMemberRoles.isReconciling($0)
                    && !Xbrl.segmentOtherBusinessMemberNames.contains($0)
            })
        guard reportable.count >= 2 else { return nil }

        let matched = tables.compactMap { table -> (scale: Double, values: [(String?, Double)])? in
            guard table.period == "当期", let scale = scale(table.unitCaption) else { return nil }
            let values = columns(
                grid: StackedSegmentPnLNormalizer.parseMarkdownGrid(table.markdown),
                scale: scale, reportable: reportable, members: Set(templates.keys),
                labelsByTag: labelsByTag, consolidatedSales: consolidatedSales)
            return values.map { (scale, $0) }
        }
        guard matched.count == 1, let (scale, values) = matched.first else { return nil }
        let decimals = scale == 1_000_000 ? "-6" : "-3"
        return values.map { member, value in
            var fact = member.flatMap { templates[$0] } ?? entityTemplate
            fact.tag = tag
            fact.value = value
            fact.label = nil
            fact.unitRef = "JPY"
            fact.decimals = decimals
            return fact
        }
    }

    private static func scale(_ unitCaption: String?) -> Double? {
        guard let unitCaption else { return nil }
        if unitCaption.contains("百万円") { return 1_000_000 }
        if unitCaption.contains("千円") { return 1_000 }
        return nil
    }

    private static func key(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
    }

    /// 表の各列を (member, 円)。member nil は連結の列。読めない列があれば表ごと採らない。
    private static func columns(
        grid: [[String]], scale: Double, reportable: Set<String>, members: Set<String>,
        labelsByTag: [String: String], consolidatedSales: Double
    ) -> [(String?, Double)]? {
        guard let header = grid.first else { return nil }
        let totalRows = grid.dropFirst().filter { $0.first.map(key) == "合計" }
        guard totalRows.count == 1, let row = totalRows.first, row.count == header.count,
            header.count > 2
        else { return nil }

        var byLabel: [String: [String]] = [:]
        for member in reportable {
            guard let label = labelsByTag[member] else { return nil }
            byLabel[key(label), default: []].append(member)
        }
        let subtotal = members.first { Xbrl.segmentSubtotalMemberNames.contains($0) }
        let other = members.sorted().first { Xbrl.segmentOtherBusinessMemberNames.contains($0) }
        let reconciling = members.first { Xbrl.segmentReconcilingMemberNames.contains($0) }

        var result: [(String?, Double)] = []
        var used: Set<String> = []
        var segmentSum = 0.0
        var restSum = 0.0
        var tableSubtotal: Double?
        var consolidated: Double?
        for index in 1..<header.count {
            let name = key(header[index])
            let cell = key(row[index])
            let value: Double
            if ["－", "-", "―", "—"].contains(cell) {
                value = 0
            } else if let number = XBRLUtils.parseHtmlNumber(cell) {
                value = number * scale
            } else {
                return nil
            }
            let member: String?
            if let candidates = byLabel[name], candidates.count == 1 {
                member = candidates[0]
                segmentSum += value
            } else if name == "合計", tableSubtotal == nil {
                tableSubtotal = value
                guard let subtotal else { continue }
                member = subtotal
            } else if name == "その他", let other {
                member = other
                restSum += value
            } else if name.contains("調整") || name.contains("消去"), let reconciling {
                member = reconciling
                restSum += value
            } else if name.hasPrefix("連結"), index == header.count - 1 {
                consolidated = value
                member = nil
            } else {
                return nil
            }
            if let member, !used.insert(member).inserted { return nil }
            result.append((member, value))
        }
        // 丸め: 開示単位 × 足した列数まで。
        let tolerance = scale * Double(header.count)
        guard used.isSuperset(of: reportable), let consolidated,
            SegmentExternalSales.matches(consolidated, consolidatedSales),
            abs(segmentSum + restSum - consolidated) <= tolerance,
            tableSubtotal.map({ abs($0 - segmentSum) <= tolerance }) ?? true
        else { return nil }
        return result
    }
}
