// 銀行のリスク・アセット（RWA）。MD&A の「連結自己資本比率（国際統一基準／国内基準）」表から読む。
// 数値タグは無く（Summary の EquityToAssetRatio は純資産÷総資産）、表は MD&A テキストブロックにしかない。
// 決定論だけで読み、総所要自己資本額 ÷ RWA が 8%（国際統一基準）／4%（国内基準）に合わなければ nil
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
        let headerPattern =
            #"(連結|単体)?\s?自己資本比率\s?\(\s?(国際統一基準|国内基準)\s?\)\s?\(\s?単位\s?:\s?(億円|百万円|千円|円)[^)]*\)"#
        guard let headerRegex = try? NSRegularExpression(pattern: headerPattern) else { return nil }
        let full = NSRange(text.startIndex..., in: text)
        let headers = headerRegex.matches(in: text, range: full).compactMap { m -> Header? in
            guard let all = Range(m.range, in: text),
                  let basisRange = Range(m.range(at: 2), in: text),
                  let unitRange = Range(m.range(at: 3), in: text) else { return nil }
            let scopeRange = Range(m.range(at: 1), in: text)
            return Header(
                end: all.upperBound,
                start: all.lowerBound,
                standalone: scopeRange.map { text[$0] == "単体" } ?? false,
                international: text[basisRange] == "国際統一基準",
                multiplier: multiplier(forUnit: String(text[unitRange])))
        }
        guard !headers.isEmpty else { return nil }
        // 連結（見出しに「連結」が無い持株の表を含む）を文書順で先に、単体は連結が無い会社だけ。
        let ordered = headers.filter { !$0.standalone } + headers.filter(\.standalone)
        for header in ordered {
            let next = headers.first { $0.start > header.start }?.start ?? text.endIndex
            let window = String(text[header.end..<next].prefix(1200))
            if let value = rwa(inWindow: window, header: header) { return value }
        }
        return nil
    }

    private struct Header {
        let end: String.Index
        let start: String.Index
        let standalone: Bool
        let international: Bool
        let multiplier: Double
    }

    private static func multiplier(forUnit unit: String) -> Double {
        switch unit {
        case "億円": return 100_000_000
        case "百万円": return 1_000_000
        case "千円": return 1_000
        default: return 1
        }
    }

    /// ラベル直後の数字列の末尾（複数期の表は右端が当期）。次の項目番号（"8." など）で切る。
    private static func lastNumber(afterLabelPattern label: String, in window: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: label + #"((?: ?[0-9][0-9,]*(?:\.[0-9]+)?(?![0-9,.]))+)"#),
              let m = regex.firstMatch(in: window, range: NSRange(window.startIndex..., in: window)),
              let r = Range(m.range(at: 1), in: window) else { return nil }
        let tokens = window[r].split(separator: " ").compactMap {
            Double($0.replacingOccurrences(of: ",", with: ""))
        }
        return tokens.last
    }

    private static func rwa(inWindow window: String, header: Header) -> Double? {
        guard let rwa = lastNumber(afterLabelPattern: #"リスク・アセット(?:等)?の額"#, in: window), rwa > 0,
              let required = lastNumber(afterLabelPattern: #"総所要自己資本額(?:\(.*?\))?"#, in: window)
        else { return nil }
        let expected = header.international ? 0.08 : 0.04
        guard abs(required / rwa - expected) / expected <= 0.05 else { return nil }
        return rwa * header.multiplier
    }
}
