// 地域ごとの情報が「〇〇事業における営業収益」のようにセグメントごとの表に分かれる書類（7162）から、
// 全社の地域別を決定論で組む。海外は各表の開示額の合計、日本は全社の売上から海外を引いた残り
// （「本邦以外の営業収益がない」と文だけで開示した事業は日本に入る）。
// 表と文の数が事業の見出しの数に合わない、行の和が表の合計に合わないなど、読み切れないときは nil。

import Foundation

enum PerSegmentGeographyComposer {

    static let denominatorTag = "income_statement.sales"

    private static let captionPattern = try! NSRegularExpression(
        pattern: "事業における(営業収益|売上高|経常収益)(?![のはがをに、。])")
    private static let noOverseasPattern = try! NSRegularExpression(
        pattern: "本邦以外の外部顧客への(営業収益|売上高|経常収益)が(ない|存在しない)")

    /// `tables` は地域の抽出結果、`section` は当期の地域ごとの情報の本文、`sales` は円の全社売上。
    static func compose(tables: [BreakdownTable], section: String, sales: Double) -> BreakdownSnapshot? {
        let range = NSRange(section.startIndex..., in: section)
        let captions = captionPattern.numberOfMatches(in: section, range: range)
        let noOverseas = noOverseasPattern.numberOfMatches(in: section, range: range)
        let current = tables.filter { $0.period == "当期" }
        guard sales > 0, captions >= 2, !current.isEmpty, captions == current.count + noOverseas
        else { return nil }

        var labels: [String] = []
        var amounts: [String: Double] = [:]
        var tableTotals = 0.0
        for table in current {
            guard let parsed = parse(table) else { return nil }
            tableTotals += parsed.total
            for (label, amount) in parsed.cells {
                if amounts[label] == nil { labels.append(label) }
                amounts[label, default: 0] += amount
            }
        }
        let domestic = labels.filter { $0 == "日本" || $0 == "本邦" }
        guard domestic.count == 1, let domesticLabel = domestic.first else { return nil }
        let abroad = labels.filter { $0 != domesticLabel }
        let abroadSum = abroad.reduce(0.0) { $0 + amounts[$1]! }
        let domesticAmount = sales - abroadSum
        // 表の合計が全社の売上を超えるのは、単位か表の取り違え。
        guard !abroad.isEmpty, domesticAmount > 0, tableTotals <= sales * 1.02 else { return nil }
        amounts[domesticLabel] = domesticAmount

        let rows = ([domesticLabel] + abroad).map { label in
            BreakdownRow(
                labelRaw: label, label: label, amount: amounts[label]!, share: amounts[label]! / sales,
                profit: nil, rowKind: "segment")
        }
        return BreakdownSnapshot(
            axis: "geography", denominator: sales, denominatorTag: denominatorTag, rows: rows,
            sourceKind: "html_table", needsReview: false,
            warnings: [breakdownWarningSummedFromSegmentTables])
    }

    /// 見出し行（地域名…と合計）と金額行1つの表を、円の地域別金額にする。
    private static func parse(_ table: BreakdownTable) -> (cells: [(String, Double)], total: Double)? {
        let unitText = (table.unitCaption ?? "") + table.markdown
        let multiplier: Double
        if unitText.contains("百万円") {
            multiplier = 1_000_000
        } else if unitText.contains("千円") {
            multiplier = 1_000
        } else {
            return nil
        }
        let rows = table.markdown.split(separator: "\n").map { line in
            line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast()
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard let header = rows.firstIndex(where: { $0.last == "合計" }) else { return nil }
        let body = rows[(header + 1)...].filter { row in
            !row.allSatisfy { $0.allSatisfy { $0 == "-" || $0 == ":" } && $0.count > 1 }
        }
        guard body.count == 1, let values = body.first, values.count == rows[header].count,
              rows[header].count >= 3
        else { return nil }
        let parsed = values.map(amount)
        guard parsed.allSatisfy({ $0 != nil }) else { return nil }
        let numbers = parsed.map { $0! }
        let parts = numbers.dropLast()
        let total = numbers.last!
        // 表は切り捨て・四捨五入なので、列の数だけのずれは許す。
        guard abs(parts.reduce(0, +) - total) <= Double(parts.count) else { return nil }
        let cells = zip(rows[header].dropLast(), parts).map { ($0, $1 * multiplier) }
        return (cells, total * multiplier)
    }

    private static func amount(_ cell: String) -> Double? {
        if ["－", "―", "-", "—", "‐"].contains(cell) { return 0 }
        var text = cell.replacingOccurrences(of: ",", with: "")
        let negative = text.hasPrefix("△") || text.hasPrefix("▲")
        if negative { text.removeFirst() }
        return Double(text).map { negative ? -$0 : $0 }
    }
}
