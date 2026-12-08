// 関係（大株主）の抽出。材料は最新有報 1 件の XBRL。
// - 大株主の状況（`NameMajorShareholders` 等。当期 `CurrentYearInstant_No{N}MajorShareholdersMember`）
// 関係会社の状況（親会社・子会社）・政策保有株式・主要な顧客は 2026-12 に廃止した。
// 社名を直書きした辞書・例外は作らない。区分語・法人格語・単位語などの一般規則だけを使う。

import Foundation
import SwiftSoup

#if canImport(FoundationXML)
    import FoundationXML
#endif

enum CompanyRelationsExtractor {
    struct Result: Sendable, Equatable {
        var extraction: CompanyRelationsExtraction
    }

    /// 書類 1 件分を抽出する（Jev は使わない）。
    static func extract(xbrlDir: URL) -> Result {
        var rows: [CompanyRelationDraft] = []
        rows += extractMajorShareholders(xbrlDir: xbrlDir)
        let warnings = readOverlayRegressions(in: xbrlDir).map(\.warningToken)
        return Result(
            extraction: CompanyRelationsExtraction(
                rows: rows, fyEnd: BreakdownExtractor.currentFiscalYearEnd(fromXbrlDir: xbrlDir),
                warnings: warnings))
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
