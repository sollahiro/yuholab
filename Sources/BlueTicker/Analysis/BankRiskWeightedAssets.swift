// 銀行のリスク・アセット（RWA）。MD&A の「連結自己資本比率（国際統一基準／国内基準）」表から読む。
// 数値タグは無く（Summary の EquityToAssetRatio は純資産÷総資産）、表は MD&A テキストブロックにしかない。
// 決定論だけで読み、総所要自己資本額 ÷ RWA が 8% か 4% に合わなければ nil
// （Fail-Closed。Jev は使わない）。financials の銀行 `roic` 枠に載せる RORA の分母にだけ使う。

import Foundation

enum BankRiskWeightedAssets {
    private static let textBlockTag = "ManagementAnalysisOfFinancialPositionOperatingResultsAndCashFlowsTextBlock"

    /// 期末 RWA（円）。連結の表を優先し、連結の表が無い会社だけ単体の表を使う。
    static func resolve(xbrlDir: URL) -> Double? {
        guard let html = XBRLUtils.extractTextblockHtml(in: xbrlDir, textblockTag: textBlockTag)
        else { return nil }
        return resolve(plainText: normalizedText(fromHTML: html))
    }

    static func normalizedText(fromHTML html: String) -> String {
        var text = IxbrlTableHTML.plainText(html)
        let map: [Character: Character] = [
            "，": ",", "．": ".", "（": "(", "）": ")", "：": ":", "　": " ",
        ]
        text = String(text.map { ch -> Character in
            if let m = map[ch] { return m }
            if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1,
               (0xFF10...0xFF19).contains(scalar.value),
               let ascii = UnicodeScalar(scalar.value - 0xFF10 + 0x30) {
                return Character(ascii)
            }
            return ch
        })
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    /// `normalizedText`（全角数字・記号を半角にし、空白を畳んだ平文）から読む。
    static func resolve(plainText text: String) -> Double? {
        // 見出しは「連結自己資本比率(国内基準)」など。単位は見出しの直後か表の中（行の途中の「百万円」、
        // 「金額（億円）」）にあるので、見出しの形では縛らない。
        let headerPattern = #"(連結|単体)?\s?自己資本比率\s?\(\s?(?:国際統一基準|国内基準)\s?\)"#
        guard let headerRegex = try? NSRegularExpression(pattern: headerPattern) else { return nil }
        let full = NSRange(text.startIndex..., in: text)
        let headers = headerRegex.matches(in: text, range: full).compactMap { m -> Header? in
            guard let all = Range(m.range, in: text) else { return nil }
            let scopeRange = Range(m.range(at: 1), in: text)
            return Header(
                end: all.upperBound, start: all.lowerBound,
                standalone: scopeRange.map { text[$0] == "単体" } ?? false)
        }
        guard !headers.isEmpty else { return nil }
        // 連結（見出しに「連結」が無い持株の表を含む）を文書順で先に、単体は連結が無い会社だけ。
        let ordered = headers.filter { !$0.standalone } + headers.filter(\.standalone)
        for header in ordered {
            let next = headers.first { $0.start > header.start }?.start ?? text.endIndex
            let window = String(text[header.end..<next].prefix(1200))
            if let value = rwa(inWindow: window) { return value }
        }
        return nil
    }

    private struct Header {
        let end: String.Index
        let start: String.Index
        let standalone: Bool
    }

    private static func multiplier(forUnit unit: String) -> Double {
        switch unit {
        case "億円": return 100_000_000
        case "百万円": return 1_000_000
        case "千円": return 1_000
        default: return 1
        }
    }

    private struct LabeledNumber {
        let value: Double
        let unit: String?
        /// ラベルより前（見出しから）に出た単位。
        let leadingUnit: String?
    }

    /// ラベル直後の金額列。複数期の表は右端が当期。「前年比較／増減」の列がある表は右端が差なので 1 つ手前。
    /// 項目番号（"4" など、カンマも小数点も無い 1 桁）は金額ではないので捨てる。
    /// ラベルと金額の間の丸数字の項目番号（みずほの「リスク・アセットの額 ⑥」）は読み飛ばす。
    private static func number(afterLabelPattern label: String, in window: String) -> LabeledNumber? {
        let pattern = label + #"\s?(?:[①-⑳]\s?)?(億円|百万円|千円)?((?: ?[△▲]?[0-9][0-9,]*(?:\.[0-9]+)?(?![0-9,.]))+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: window, range: NSRange(window.startIndex..., in: window)),
              let whole = Range(m.range, in: window),
              let numbers = Range(m.range(at: 2), in: window) else { return nil }
        let unit = Range(m.range(at: 1), in: window).map { String(window[$0]) }
        let before = String(window[..<whole.lowerBound])
        let leadingUnit = ["億円", "百万円", "千円"].compactMap { u in
            before.range(of: u).map { (u, $0.lowerBound) }
        }.min { $0.1 < $1.1 }?.0
        let tokens: [Double] = window[numbers].split(separator: " ")
            .filter { $0.count > 1 || $0 == "0" }
            .compactMap { token in
                let negative = token.hasPrefix("△") || token.hasPrefix("▲")
                let digits = token.replacingOccurrences(of: "△", with: "").replacingOccurrences(of: "▲", with: "")
                    .replacingOccurrences(of: ",", with: "")
                return Double(digits).map { negative ? -$0 : $0 }
            }
        let hasDifferenceColumn = before.contains("比較") || before.contains("増減")
        let index = hasDifferenceColumn ? tokens.count - 2 : tokens.count - 1
        guard tokens.indices.contains(index) else { return nil }
        return LabeledNumber(value: tokens[index], unit: unit, leadingUnit: leadingUnit)
    }

    private static func rwa(inWindow window: String) -> Double? {
        // 内訳の「信用リスク・アセットの額」は合計ではないので拾わない。
        guard let rwa = number(afterLabelPattern: #"(?<!信用)リスク・?アセット(?:等)?の額"#, in: window), rwa.value > 0,
              let required = number(afterLabelPattern: #"総所要自己資本額(?:\(.*?\))?"#, in: window),
              let unit = rwa.unit ?? rwa.leadingUnit
        else { return nil }
        // 国際統一基準は 8%、国内基準は 4%。ただし国内基準でも 8% で掛けて載せる銀行がある（りそな・FFG）。
        let ratio = required.value / rwa.value
        guard [0.08, 0.04].contains(where: { abs(ratio - $0) / $0 <= 0.05 }) else { return nil }
        return rwa.value * multiplier(forUnit: unit)
    }
}
