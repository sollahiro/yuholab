// 銀行のリスク・アセット（RWA）。MD&A の「連結自己資本比率（国際統一基準／国内基準）」表から読む。
// 数値タグは無く（Summary の EquityToAssetRatio は純資産÷総資産）、表は MD&A テキストブロックにしかない。
// 決定論だけで読み、総所要自己資本額 ÷ RWA が 8% か 4% に合わなければ nil
// （Fail-Closed。Jev は使わない）。financials の銀行 `roic` 枠に載せる RORA の分母にだけ使う。

import Foundation

enum BankRiskWeightedAssets {
    private static let textBlockTag = "ManagementAnalysisOfFinancialPositionOperatingResultsAndCashFlowsTextBlock"

    /// 自己資本比率の表から読んだ値。RWA（円）と、表の基準に応じた規制比率（％）。
    struct Capital: Equatable {
        var riskWeightedAssets: Double
        /// 連結普通株式等 Tier1 比率。国際統一基準の表だけ（国内基準の表には無い）。
        var cet1Ratio: Double?
        /// 連結自己資本比率（国内基準）。国内基準の表だけ。
        var domesticCapitalRatio: Double?
    }

    /// 期末 RWA（円）。連結の表を優先し、連結の表が無い会社だけ単体の表を使う。
    static func resolve(xbrlDir: URL) -> Double? {
        capital(xbrlDir: xbrlDir)?.riskWeightedAssets
    }

    /// RWA と規制比率。RWA の検算（総所要自己資本額 ÷ RWA が 8% か 4%）が通った表からだけ読む。
    static func capital(xbrlDir: URL) -> Capital? {
        guard let html = XBRLUtils.extractTextblockHtml(in: xbrlDir, textblockTag: textBlockTag)
        else { return nil }
        return capital(plainText: normalizedText(fromHTML: html))
    }

    static func normalizedText(fromHTML html: String) -> String {
        var text = IxbrlTableHTML.plainText(html)
        let map: [Character: Character] = [
            "，": ",", "．": ".", "（": "(", "）": ")", "：": ":", "　": " ",
        ]
        text = String(text.map { ch -> Character in
            if let m = map[ch] { return m }
            if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 {
                // 全角の数字・英字（千葉銀行の「Ｔｉｅｒ１」など）を半角へ。
                if (0xFF10...0xFF19).contains(scalar.value), let ascii = UnicodeScalar(scalar.value - 0xFF10 + 0x30) {
                    return Character(ascii)
                }
                if (0xFF21...0xFF3A).contains(scalar.value) || (0xFF41...0xFF5A).contains(scalar.value),
                   let ascii = UnicodeScalar(scalar.value - 0xFF21 + 0x41) {
                    return Character(ascii)
                }
            }
            return ch
        })
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    /// `normalizedText`（全角数字・記号を半角にし、空白を畳んだ平文）から読む。
    static func resolve(plainText text: String) -> Double? {
        capital(plainText: text)?.riskWeightedAssets
    }

    static func capital(plainText text: String) -> Capital? {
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
                standalone: scopeRange.map { text[$0] == "単体" } ?? false,
                international: text[all].contains("国際統一基準"))
        }
        guard !headers.isEmpty else { return nil }
        // 連結（見出しに「連結」が無い持株の表を含む）を文書順で先に、単体は連結が無い会社だけ。
        let ordered = headers.filter { !$0.standalone } + headers.filter(\.standalone)
        for header in ordered {
            let next = headers.first { $0.start > header.start }?.start ?? text.endIndex
            let window = String(text[header.end..<next].prefix(1200))
            guard let value = rwa(inWindow: window) else { continue }
            return Capital(
                riskWeightedAssets: value,
                cet1Ratio: header.international ? cet1Ratio(inWindow: window, rwaYen: value) : nil,
                domesticCapitalRatio: header.international ? nil : domesticCapitalRatio(inWindow: window))
        }
        return nil
    }

    private struct Header {
        let end: String.Index
        let start: String.Index
        let standalone: Bool
        let international: Bool
    }

    /// 比率の行（「連結普通株式等 Tier1 比率(6/7) 12.47」「…(①/⑥) ⑨ 13.23 ％ 13.16 ％ △0.07 ％」）。
    /// ラベル直後の数値列（各数値の後ろの「％」は読み飛ばす）。複数期の表は右端が当期、「比較／増減」列がある表は 1 つ手前。
    /// 項目番号（1 桁の整数）は捨てる。0 より大きく 100 未満でなければ nil。
    private static func ratio(afterLabelPattern label: String, in window: String) -> Double? {
        let number = #"[△▲]?[0-9][0-9,]*(?:\.[0-9]+)?(?![0-9,.])"#
        // 「(6/7)」「((B)/(C))」「(％)」のような括弧（入れ子は 1 段）を何個か読み飛ばす。
        let parens = #"(?:\((?:[^()]|\([^()]*\))*\)\s?)*"#
        let pattern = label + #"\s?"# + parens + #"(?:[①-⑳]\s?)?[％%]?\s?((?:"# + number + #"\s?[％%]?\s?)+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: window, range: NSRange(window.startIndex..., in: window)),
              let whole = Range(m.range, in: window),
              let numbers = Range(m.range(at: 1), in: window) else { return nil }
        let before = String(window[..<whole.lowerBound])
        let tokens: [Double] = window[numbers].split(whereSeparator: { $0 == " " || $0 == "％" || $0 == "%" })
            .filter { $0.contains(".") }
            .compactMap { token in
                let negative = token.hasPrefix("△") || token.hasPrefix("▲")
                let digits = token.replacingOccurrences(of: "△", with: "").replacingOccurrences(of: "▲", with: "")
                    .replacingOccurrences(of: ",", with: "")
                return Double(digits).map { negative ? -$0 : $0 }
            }
        let hasDifferenceColumn = before.contains("比較") || before.contains("増減")
        let index = hasDifferenceColumn ? tokens.count - 2 : tokens.count - 1
        guard tokens.indices.contains(index), tokens[index] > 0, tokens[index] < 100 else { return nil }
        return tokens[index]
    }

    /// 国際統一基準の表の連結普通株式等 Tier1 比率。表に普通株式等 Tier1 資本の額があれば
    /// 「資本の額 ÷ RWA」で検算し、合わなければ nil（読み違い）。
    private static func cet1Ratio(inWindow window: String, rwaYen: Double) -> Double? {
        guard let ratio = ratio(
            afterLabelPattern: #"(?<!総)(?:連結)?普通株式等\s?Tier\s?1\s?比率"#, in: window)
        else { return nil }
        if let capital = number(afterLabelPattern: #"普通株式等\s?Tier\s?1\s?資本の額"#, in: window),
           let unit = capital.unit ?? capital.leadingUnit {
            let computed = capital.value * multiplier(forUnit: unit) / rwaYen * 100
            guard abs(computed - ratio) <= 0.3 else { return nil }
        }
        return ratio
    }

    /// 国内基準の表の連結自己資本比率（連結が無い会社は単体の「自己資本比率」）。
    private static func domesticCapitalRatio(inWindow window: String) -> Double? {
        ratio(afterLabelPattern: #"(?<![総])(?:連結|単体)?自己資本比率"#, in: window)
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
