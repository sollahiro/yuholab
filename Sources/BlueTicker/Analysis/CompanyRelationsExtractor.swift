// 関係（顧客・大株主）の抽出。材料は最新有報 1 件の XBRL。
// - 主要な顧客ごとの情報（`InformationForEachOfMainCustomersTextBlock`、当期 context の HTML 表）
// - 大株主の状況（`NameMajorShareholders` 等。当期 `CurrentYearInstant_No{N}MajorShareholdersMember`）
// 関係会社の状況（親会社・子会社）と政策保有株式は 2026-12 に廃止した。
// 社名を直書きした辞書・例外は作らない。区分語・法人格語・単位語などの一般規則だけを使う。

import Foundation
import SwiftSoup

#if canImport(FoundationXML)
    import FoundationXML
#endif

enum CompanyRelationsExtractor {
    static let mainCustomersTag = "InformationForEachOfMainCustomersTextBlock"

    struct Result: Sendable, Equatable {
        var extraction: CompanyRelationsExtraction
    }

    /// 書類 1 件分を抽出する（Jev は使わない）。
    static func extract(xbrlDir: URL) -> Result {
        var rows: [CompanyRelationDraft] = []
        rows += extractMainCustomers(xbrlDir: xbrlDir)
        rows += extractMajorShareholders(xbrlDir: xbrlDir)
        let warnings = readOverlayRegressions(in: xbrlDir).map(\.warningToken)
        return Result(
            extraction: CompanyRelationsExtraction(
                rows: rows, fyEnd: BreakdownExtractor.currentFiscalYearEnd(fromXbrlDir: xbrlDir),
                warnings: warnings))
    }

    // MARK: - 主要な顧客

    static func extractMainCustomers(xbrlDir: URL) -> [CompanyRelationDraft] {
        let blocks = textBlocksByContext(in: xbrlDir, tag: mainCustomersTag)
        guard let html = currentPeriodBlock(blocks) else {
            return [.status(section: relationSectionMainCustomers, relationSectionStatusNotFound)]
        }
        let rows = parseMainCustomers(html: html)
        if !rows.isEmpty { return rows }
        return [.status(section: relationSectionMainCustomers, omissionStatus(html))]
    }

    /// 顧客表 HTML（TextBlock 1 つ）から行を作る。表が無い・顧客列が無いときは空。
    static func parseMainCustomers(html: String) -> [CompanyRelationDraft] {
        let segments = splitTables(html)
        let candidates = segments.enumerated().compactMap { index, segment -> (Int, CustomerTable)? in
            guard let table = segment.table, let parsed = customerTable(table.grid) else { return nil }
            return (index, parsed)
        }
        guard !candidates.isEmpty else { return [] }
        // 前期・当期の 2 表が 1 つの TextBlock にあるときは当期だけ（直前の見出しで判定。無ければ最後の表）。
        let chosen: [(Int, CustomerTable)]
        if candidates.count >= 2 {
            let current = candidates.filter { index, _ in
                isCurrentPeriodHeading(segments[index].precedingText)
            }
            chosen = current.isEmpty ? [candidates[candidates.count - 1]] : current
        } else {
            chosen = candidates
        }
        var result: [CompanyRelationDraft] = []
        for (index, table) in chosen {
            let unitText = segments[index].precedingText + " " + table.header.joined(separator: " ")
            let tableUnit = amountUnitMultiplier(in: unitText)
                ?? amountUnitMultiplier(in: table.grid.prefix(table.headerRow).flatMap { $0 }.joined(separator: " "))
            for row in table.body {
                let name = cleanCounterpartyName(row[table.nameColumn])
                guard isCounterpartyName(name) else { continue }
                var amount: Double?
                if let col = table.amountColumn {
                    let cell = row[col]
                    if let value = XBRLUtils.parseHtmlNumber(compactCell(cell)) {
                        let unit = amountUnitMultiplier(inCell: cell) ?? tableUnit
                        amount = unit.map { value * $0 }
                    }
                }
                let segment = table.segmentColumn.map { compactLabel(row[$0]) }.flatMap {
                    $0.isEmpty || isDash($0) ? nil : $0
                }
                // 相手先・金額を rowspan で縦に結合し、セグメントだけを行ごとに書いた表は 1 行にまとめる。
                if let last = result.last, last.nameRaw == name, last.amountYen == amount {
                    if let segment, !(last.segmentLabel ?? "").split(separator: "、").contains(Substring(segment)) {
                        result[result.count - 1].segmentLabel =
                            last.segmentLabel.map { $0 + "、" + segment } ?? segment
                    }
                    continue
                }
                result.append(
                    CompanyRelationDraft(
                        section: relationSectionMainCustomers, kind: relationKindCustomer,
                        position: result.count, nameRaw: name, amountYen: amount,
                        segmentLabel: segment))
            }
        }
        return result
    }

    struct CustomerTable {
        var grid: [[String]]
        var headerRow: Int
        var nameColumn: Int
        var amountColumn: Int?
        var segmentColumn: Int?
        var header: [String] { grid[headerRow] }
        var body: ArraySlice<[String]> { grid[(headerRow + 1)...] }
    }

    private static let customerHeaderWords = ["顧客", "相手先", "販売先", "得意先"]

    static func customerTable(_ grid: [[String]]) -> CustomerTable? {
        for (r, row) in grid.enumerated() {
            guard let nameCol = row.firstIndex(where: { cell in
                let c = compactCell(cell)
                return customerHeaderWords.contains { c.contains($0) }
            }) else { continue }
            let amountCol = row.indices.first { c in
                c != nameCol && ["売上", "金額", "収益", "販売高", "取引高"].contains {
                    compactCell(row[c]).contains($0)
                }
            }
            let segmentCol = row.indices.first { c in
                c != nameCol && compactCell(row[c]).contains("セグメント")
            }
            guard r + 1 < grid.count else { return nil }
            return CustomerTable(
                grid: grid, headerRow: lastHeaderRow(grid, from: r, nameColumn: nameCol),
                nameColumn: nameCol, amountColumn: amountCol, segmentColumn: segmentCol)
        }
        return nil
    }

    /// rowspan で見出しが続く行（名称列が同じ文字列）までを見出しとみなす。
    private static func lastHeaderRow(_ grid: [[String]], from row: Int, nameColumn: Int) -> Int {
        var last = row
        while last + 1 < grid.count, grid[last + 1][nameColumn] == grid[row][nameColumn] {
            last += 1
        }
        return last
    }

    // MARK: - 大株主の状況

    static let majorShareholderNameTag = "NameMajorShareholders"
    static let majorShareholderAddressTag = "AddressMajorShareholders"
    static let majorShareholderSharesTag = "NumberOfSharesHeld"
    static let majorShareholderRatioTag = "ShareholdingRatio"

    private static let majorShareholderContextPattern = try! NSRegularExpression(
        pattern: "^CurrentYearInstant_No([0-9]+)MajorShareholdersMember$")

    static func majorShareholderRank(_ contextRef: String) -> Int? {
        captureInt(majorShareholderContextPattern, contextRef)
    }

    /// 構造化タグから上位株主を順位順に作る（当期 context だけ。表の HTML は読まない）。
    static func extractMajorShareholders(xbrlDir: URL) -> [CompanyRelationDraft] {
        let textFacts = textFactsByContext(in: xbrlDir) {
            $0 == majorShareholderNameTag || $0 == majorShareholderAddressTag
        }
        let numeric = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let names = textFacts[majorShareholderNameTag] ?? [:]
        let addresses = textFacts[majorShareholderAddressTag] ?? [:]
        let shares = numeric[majorShareholderSharesTag] ?? [:]
        let ratios = numeric[majorShareholderRatioTag] ?? [:]
        let ordered = names.compactMap { ctx, name -> (Int, String, String)? in
            majorShareholderRank(ctx).map { ($0, ctx, name) }
        }.sorted { $0.0 < $1.0 }
        var rows: [CompanyRelationDraft] = []
        for (rank, ctx, name) in ordered {
            let cleaned = singleLine(name)
            guard !cleaned.isEmpty else { continue }
            rows.append(
                CompanyRelationDraft(
                    section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                    position: rows.count, nameRaw: cleaned, shares: shares[ctx], ratio: ratios[ctx],
                    rank: rank, address: addresses[ctx].map(singleLine)))
        }
        if !rows.isEmpty { return rows }
        return [.status(section: relationSectionMajorShareholders, relationSectionStatusNoTags)]
    }

    // MARK: - TextBlock / text fact（訂正 overlay 込み）

    /// 指定 TextBlock の HTML を contextRef 別に返す（エンティティ復号済み）。
    /// 訂正 overlay に同じ tag + context があれば提出が新しい訂正で置き換える。
    static func textBlocksByContext(in xbrlDir: URL, tag: String) -> [String: String] {
        var result = textBlocksByContextUnlayered(in: xbrlDir, tag: tag)
        for overlay in overlayDirectoryEntries(in: xbrlDir) {
            for (ctx, html) in textBlocksByContextUnlayered(in: overlay.url, tag: tag) {
                result[ctx] = html
            }
        }
        return result
    }

    private static func textBlocksByContextUnlayered(in dir: URL, tag: String) -> [String: String] {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        guard let pattern = try? NSRegularExpression(
            pattern: "<[^>]*:" + escaped + "\\s([^>]*)>(.*?)</[^>]*:" + escaped + "\\s*>",
            options: [.dotMatchesLineSeparators])
        else { return [:] }
        var result: [String: String] = [:]
        for file in XBRLUtils.findXbrlFiles(in: dir) {
            guard let raw = try? String(contentsOf: file, encoding: .utf8), raw.contains(tag) else { continue }
            let ns = raw as NSString
            for match in pattern.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let attrs = ns.substring(with: match.range(at: 1))
                guard let ctx = attributeValue("contextRef", in: attrs) else { continue }
                result[ctx] = ns.substring(with: match.range(at: 2)).htmlEntityDecoded
            }
        }
        return result
    }

    /// 当期の TextBlock（連結 → 個別 → その他の当期 context）。当期が無ければ nil。
    static func currentPeriodBlock(_ blocks: [String: String]) -> String? {
        if let html = blocks["CurrentYearDuration"] { return html }
        if let html = blocks["CurrentYearDuration_NonConsolidatedMember"] { return html }
        return blocks.keys.sorted().first { $0.hasPrefix("CurrentYear") }.flatMap { blocks[$0] }
    }

    /// 提出日時点の TextBlock（関係会社の状況・親会社等の情報）。無ければ当期・最初の context。
    static func filingDateBlock(_ blocks: [String: String]) -> String? {
        if let html = blocks["FilingDateInstant"] { return html }
        if let html = currentPeriodBlock(blocks) { return html }
        return blocks.keys.sorted().first.flatMap { blocks[$0] }
    }

    /// 指定条件に一致するテキスト fact を {tag: {contextRef: text}} で集める（訂正 overlay 込み。
    /// `Row{N}Member` / `No{N}MajorShareholdersMember` の表は訂正にその表があれば行ごと置換）。
    static func textFactsByContext(
        in xbrlDir: URL, isRelevantTag: @escaping (String) -> Bool
    ) -> [String: [String: String]] {
        var result = textFactsUnlayered(in: xbrlDir, isRelevantTag: isRelevantTag)
        for overlay in overlayDirectoryEntries(in: xbrlDir) {
            result = overlayKeyedFacts(
                base: result, overlay: textFactsUnlayered(in: overlay.url, isRelevantTag: isRelevantTag))
        }
        return result
    }

    private static func textFactsUnlayered(
        in dir: URL, isRelevantTag: @escaping (String) -> Bool
    ) -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for file in XBRLUtils.findXbrlFiles(in: dir) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let delegate = RelationTextFactParser(isRelevantTag: isRelevantTag)
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            parser.parse()
            for (tag, ctxMap) in delegate.results {
                for (ctx, text) in ctxMap { result[tag, default: [:]][ctx] = text }
            }
        }
        return result
    }

    // MARK: - HTML 表

    struct ParsedTable {
        var grid: [[String]]
        var columnCount: Int { grid.first?.count ?? 0 }
    }

    struct HTMLSegment {
        /// この表の直前（前の表の後ろから）の段落テキスト。
        var precedingParagraphs: [String]
        var table: ParsedTable?
        var precedingText: String { precedingParagraphs.joined(separator: " ") }
    }

    /// TextBlock を「直前の段落＋表」の並びに分ける。最後の要素は表の後ろの段落だけ（`table == nil`）。
    static func splitTables(_ html: String) -> [HTMLSegment] {
        let ns = html as NSString
        var segments: [HTMLSegment] = []
        var cursor = 0
        for range in HTMLTables.topLevelRanges(in: html) {
            let before = ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
            let tableHTML = HTMLTables.flattenNested(ns.substring(with: range))
            segments.append(
                HTMLSegment(precedingParagraphs: paragraphs(before), table: parseTable(tableHTML)))
            cursor = range.upperBound
        }
        segments.append(HTMLSegment(precedingParagraphs: paragraphs(ns.substring(from: cursor)), table: nil))
        return segments
    }

    private static func paragraphs(_ html: String) -> [String] {
        guard let doc = try? SwiftSoup.parseBodyFragment(html), let body = doc.body() else { return [] }
        let ps = (try? body.select("p, h1, h2, h3, h4, h5, h6"))?.array() ?? []
        let texts = ps.map { BreakdownExtractor.bs4Text($0, strip: true) }.filter { !$0.isEmpty }
        if !texts.isEmpty { return texts }
        let whole = BreakdownExtractor.bs4Text(body, strip: true)
        return whole.isEmpty ? [] : [whole]
    }

    /// rowspan / colspan を展開したセル文字列の二次元グリッド（セル内の改行・段落は空白 1 つに潰す）。
    static func parseTable(_ html: String) -> ParsedTable? {
        guard let doc = try? SwiftSoup.parseBodyFragment(html),
            let table = try? doc.select("table").first(),
            let trs = try? table.select("tr")
        else { return nil }
        var grid: [Int: [Int: String]] = [:]
        var rowIdx = 0
        for tr in trs {
            let cells = (try? tr.select("td, th"))?.array() ?? []
            var colIdx = 0
            for cell in cells {
                while grid[rowIdx]?[colIdx] != nil { colIdx += 1 }
                let text = cellText(cell)
                let rowspan = max(XBRLUtils.parseHtmlIntAttribute(cell, "rowspan"), 1)
                let colspan = max(XBRLUtils.parseHtmlIntAttribute(cell, "colspan"), 1)
                for r in 0..<rowspan {
                    for c in 0..<colspan { grid[rowIdx + r, default: [:]][colIdx + c] = text }
                }
                colIdx += colspan
            }
            rowIdx += 1
        }
        guard let maxRow = grid.keys.max(), let maxCol = grid.values.compactMap({ $0.keys.max() }).max()
        else { return nil }
        return ParsedTable(
            grid: (0...maxRow).map { r in (0...maxCol).map { c in grid[r]?[c] ?? "" } })
    }

    private static func cellText(_ cell: Element) -> String {
        let paragraphs = (try? cell.select("p"))?.array() ?? []
        let parts = paragraphs.isEmpty
            ? [BreakdownExtractor.bs4Text(cell, strip: false)]
            : paragraphs.map { BreakdownExtractor.bs4Text($0, strip: false) }
        return parts.map(singleLine).filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - 文字列の小道具

    /// 改行・連続空白（全角空白・NBSP 含む）を半角空白 1 つにする。
    static func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// 比較用（NFKC・空白なし）。
    static func compactCell(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .components(separatedBy: .whitespacesAndNewlines).joined()
    }

    /// 表示用ラベル（空白を 1 つに潰すだけ。NFKC はかけない）。
    static func compactLabel(_ text: String) -> String { singleLine(text) }

    private static let noteMarkerPatterns: [NSRegularExpression] = [
        // （注）４，６ / (注)2 / （注１） / (注) / 注１
        try! NSRegularExpression(pattern: #"[（(]\s*注\s*[0-9０-９]*\s*[）)][\s0-9０-９,，、．.・]*"#),
        // ※１、※４ / ※1
        try! NSRegularExpression(pattern: #"※\s*[0-9０-９]*[\s,，、]*"#),
        // *1 / ＊２
        try! NSRegularExpression(pattern: #"[*＊]\s*[0-9０-９]+[\s,，、]*"#),
    ]

    /// 名称セルから注記マーカー（「(注)４，６」「※１、※４」「*1」）を落とし、空白を潰す。
    static func cleanCounterpartyName(_ text: String) -> String {
        var s = singleLine(text)
        for pattern in noteMarkerPatterns {
            let ns = s as NSString
            s = pattern.stringByReplacingMatches(
                in: s, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        }
        return singleLine(s)
    }

    private static let aggregateRowPattern = try! NSRegularExpression(
        pattern: #"^(その他|他)(の)?[0-9０-９]+社|^[0-9０-９]+社$|^\(.*\)[0-9０-９]+社$|^その他.*[0-9０-９]+社$"#)

    private static let countRowPattern = try! NSRegularExpression(pattern: #"[0-9]+社\)?$"#)
    /// 会社の法人格の表記（社名を含む行かを見るだけ。特定の社名は持たない）。
    private static let legalFormPattern = try! NSRegularExpression(
        pattern: #"㈱|㈲|\(株\)|\(有\)|株式会社|有限会社|合同会社|合資会社|合名会社|(?i:inc|ltd|llc|llp|gmbh|corp|limited|plc|pte|sdn|bhd|b\.v|n\.v|s\.a|s\.r\.o|co\.)|(?<![A-Za-z])(?:AS|AG|SE|KG|SA|LP)(?![A-Za-z])"#)

    /// 相手の名前として採るか（合計・計・その他・単位行・注記行・数字だけを落とす）。
    static func isCounterpartyName(_ name: String) -> Bool {
        let c = compactCell(name)
        guard !c.isEmpty, !isDash(c) else { return false }
        if ["合計", "計", "小計", "総計", "その他", "その他計"].contains(c) { return false }
        if c.hasSuffix("合計") && c.count <= 6 { return false }
        if c.contains("単位") { return false }
        if c.hasPrefix("注") || c.hasPrefix("(注") || c.hasPrefix("※") { return false }
        // 表の中に入った注記の文（「…を記載しております。」）。社名は句点で終わらない。
        if c.hasSuffix("。") { return false }
        if c.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." }) { return false }
        let ns = c as NSString
        if aggregateRowPattern.firstMatch(in: c, range: NSRange(location: 0, length: ns.length)) != nil {
            return false
        }
        // 社数で終わる集計の行（「合計127社」「持分法適用関連会社2社」「その他(27社)」）。
        // 「㈱不二家その他6社」「X GmbH及びグループ会社1社」のように社名を含む行は残す。
        if countRowPattern.firstMatch(in: c, range: NSRange(location: 0, length: ns.length)) != nil,
            !c.contains("及び"),
            legalFormPattern.firstMatch(in: c, range: NSRange(location: 0, length: ns.length)) == nil
        {
            return false
        }
        if c.first.map({ ("①"..."⑳").contains($0) }) == true { return false }
        return true
    }

    static func isDash(_ text: String) -> Bool {
        ["―", "－", "-", "−", "—", "─", "‐", "ー"].contains(compactCell(text))
    }

    private static let unitPattern = try! NSRegularExpression(
        pattern: #"単位\s*[:：]?\s*(千円|百万円|億円|円)"#)
    private static let headerUnitPattern = try! NSRegularExpression(
        pattern: #"[（(]\s*(千円|百万円|億円|円)\s*[）)]"#)

    /// 「(単位：千円)」「売上高(百万円)」を円への倍率にする。
    static func amountUnitMultiplier(in text: String) -> Double? {
        let t = text.precomposedStringWithCompatibilityMapping
        let ns = t as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let m = unitPattern.firstMatch(in: t, range: range) {
            return unitMultiplier(ns.substring(with: m.range(at: 1)))
        }
        if let m = headerUnitPattern.firstMatch(in: t, range: range) {
            return unitMultiplier(ns.substring(with: m.range(at: 1)))
        }
        return nil
    }

    /// 金額セルの末尾の単位（「89,058百万円」）。
    static func amountUnitMultiplier(inCell cell: String) -> Double? {
        let c = compactCell(cell)
        for unit in ["百万円", "千円", "億円"] where c.hasSuffix(unit) { return unitMultiplier(unit) }
        return nil
    }

    private static func unitMultiplier(_ unit: String) -> Double? {
        AmountUnit.yenMultiplier(forToken: unit)
    }

    private static let numberPattern = try! NSRegularExpression(pattern: #"[0-9]+(?:\.[0-9]+)?"#)

    /// セルの最初の数値（「100.0 (25.0)」→ 100.0。「―」は nil）。
    static func firstNumber(_ text: String) -> Double? {
        let t = text.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: ",", with: "")
        let ns = t as NSString
        guard let m = numberPattern.firstMatch(in: t, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        return Double(ns.substring(with: m.range))
    }

    private static func isCurrentPeriodHeading(_ text: String) -> Bool {
        let t = compactCell(text)
        return t.contains("当連結会計年度") || t.contains("当事業年度") || t.contains("当期")
    }

    /// 表が無いときの状態。省略文（「記載を省略」「該当事項はありません」等）は omitted、それ以外の文は no_table。
    static func omissionStatus(_ html: String) -> String {
        let body = (try? SwiftSoup.parseBodyFragment(html))?.body()
        let text = compactCell(body.map { BreakdownExtractor.bs4Text($0, strip: true) } ?? html)
        let omission = ["省略", "該当事項はありません", "該当事項はない", "ありません", "ないため", "なし"]
        return omission.contains { text.contains($0) }
            ? relationSectionStatusOmitted : relationSectionStatusNoTable
    }

    private static func attributeValue(_ name: String, in attrs: String) -> String? {
        guard let pattern = try? NSRegularExpression(pattern: name + #"\s*=\s*["']([^"']+)["']"#)
        else { return nil }
        let ns = attrs as NSString
        guard let m = pattern.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func captureInt(_ pattern: NSRegularExpression, _ text: String) -> Int? {
        let ns = text as NSString
        guard let m = pattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
        else { return nil }
        return Int(ns.substring(with: m.range(at: 1)))
    }
}

/// 指定条件に一致するタグの生テキストを contextRef 別に集める XMLParserDelegate。
private final class RelationTextFactParser: NSObject, XMLParserDelegate {
    var results: [String: [String: String]] = [:]
    private let isRelevantTag: (String) -> Bool
    private var currentTag = ""
    private var currentCtx = ""
    private var currentText = ""
    private var capturing = false

    init(isRelevantTag: @escaping (String) -> Bool) {
        self.isRelevantTag = isRelevantTag
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String]
    ) {
        capturing = false
        let localTag = XBRLUtils.localName(of: elementName)
        guard isRelevantTag(localTag), let ctx = attributeDict["contextRef"], !ctx.isEmpty else { return }
        currentTag = localTag
        currentCtx = ctx
        currentText = ""
        capturing = true
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturing { currentText += string }
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard capturing else { return }
        capturing = false
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        results[currentTag, default: [:]][currentCtx] = trimmed
    }
}
