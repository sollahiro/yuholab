// 会社検索の表記そろえと順位付け（`GET /v1/companies?q=`）。
// 社名・読み（EDINET「提出者名（ヨミ）」）・英字名と、会社説明（overview）の言葉で探す。

import Foundation

enum CompanySearchText {
    /// NFKC・大文字・小書き仮名を並字に。ヂ/ヅ はジ/ズ に寄せる（ブリヂストン）。異体字は常用の形へ。
    private static let folding: [Character: Character] = {
        let from = "ァィゥェォッャュョヮヵヶヂヅ髙﨑邊邉齋德濱澤櫻國廣瀨鐵學會證"
        let to = "アイウエオツヤユヨワカケジズ高崎辺辺斎徳浜沢桜国広瀬鉄学会証"
        return Dictionary(uniqueKeysWithValues: zip(from, to))
    }()

    static func katakana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { s in
            (0x3041...0x3096).contains(s.value) ? Unicode.Scalar(s.value + 0x60) ?? s : s
        }))
    }

    private static func folded(_ text: String) -> String {
        String(text.map { folding[$0] ?? $0 })
    }

    /// 社名・読み・検索語の照合キー。記号と空白は落とし、ひらがなはカタカナにする。
    static func nameKey(_ text: String) -> String {
        let nfkc = text.precomposedStringWithCompatibilityMapping.uppercased()
        var key = folded(katakana(nfkc))
        for corporate in ["株式会社", "(株)", "カブシキガイシヤ", "カブシキカイシヤ"] {
            key = key.replacingOccurrences(of: corporate, with: "")
        }
        return key.filter { $0.isLetter || $0.isNumber }
    }

    /// 英字名の語の並び。法人格の語は落とす（"CO" で全社が当たらないようにする）。
    static func englishWords(_ text: String) -> [String] {
        let corporate: Set<String> = [
            "CO", "LTD", "INC", "CORP", "CORPORATION", "COMPANY", "LIMITED", "KK",
        ]
        return text.precomposedStringWithCompatibilityMapping.uppercased()
            .split { !($0.isLetter || $0.isNumber) }
            .map(String.init)
            .filter { !corporate.contains($0) }
    }
}

/// 1社分の社名の照合キー。
struct CompanyNameKeys: Codable {
    let name: String
    let reading: String
    /// 英字名の各語から末尾までをつないだもの（語の途中からは当てない）。
    let english: [String]

    /// 略称・通称（`assets/search/aliases.tsv`）。
    let aliases: [String]

    init(name: String, reading: String, english: String, aliases: [String] = []) {
        self.name = CompanySearchText.nameKey(name)
        self.reading = CompanySearchText.nameKey(reading)
        let words = CompanySearchText.englishWords(english)
        self.english = words.indices.map { words[$0...].joined() }
        self.aliases = aliases.map(CompanySearchText.nameKey).filter { !$0.isEmpty }
    }

    /// 小さいほど強い一致。当たらなければ nil。`key` は `nameKey` 済み。
    func rank(of key: String) -> Int? {
        guard !key.isEmpty else { return nil }
        // 略称の完全一致は社名より先（「日産」は日産自動車、ほかの「日産…」はその下）。
        if aliases.contains(key) { return 1 }
        if name == key || reading == key || english.first == key { return 2 }
        if name.hasPrefix(key) { return 3 }
        if reading.hasPrefix(key) || (english + aliases).contains(where: { $0.hasPrefix(key) }) {
            return 4
        }
        if name.contains(key) { return 5 }
        if reading.contains(key) { return 6 }
        // 漢字の後ろがまだ仮名のまま（「日本せいてつ」「松や」）。漢字は社名の先頭、仮名は読みで照合する。
        let kanji = key.prefix { isKanji($0) }
        let kana = key.dropFirst(kanji.count)
        if !kanji.isEmpty, !kana.isEmpty, kana.allSatisfy(isKatakana),
            name.hasPrefix(kanji), reading.contains(kana)
        {
            return 7
        }
        return nil
    }

    private func isKanji(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) || $0 == "々" }
    }

    private func isKatakana(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x30A1...0x30FC).contains($0.value) }
    }
}

/// 会社説明の言葉の一致。空白（と「の」）で区切った語がすべて含まれる会社を返す。
public struct CompanyOverviewSearch: Sendable {
    public struct Entry: Sendable {
        let code: String
        let text: String

        public init(code: String, overview: String) {
            self.code = code
            self.text = CompanyOverviewSearch.textKey(overview)
        }
    }

    /// 同じものの書き分け。どれで検索しても互いに当たる。
    private static let synonyms: [[String]] = [
        ["寿司", "すし", "鮨"],
        ["眼鏡", "メガネ", "めがね"],
        ["鞄", "かばん", "カバン"],
        ["煙草", "たばこ", "タバコ"],
    ]

    static func textKey(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.uppercased()
    }

    /// 検索語。各要素は「どれか1つを含めばよい」表記の一覧。
    static func terms(_ query: String) -> [[String]] {
        textKey(query)
            .split(whereSeparator: \.isWhitespace)
            .flatMap { word -> [String] in
                // 「半導体の検査装置」は2語に分ける。「きのこ」のように片側が1文字なら分けない。
                let parts = word.split(separator: "の").map(String.init)
                return parts.allSatisfy { $0.count >= 2 } ? parts : [String(word)]
            }
            // 1文字の仮名・英数字はほぼ全社に当たるので使わない（漢字1文字は使う）。
            .filter { $0.count >= 2 || $0.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } }
            .map { term in
                let group = synonyms.first { $0.contains { textKey($0) == term } }
                return (group?.map(textKey) ?? [term, CompanySearchText.katakana(term)])
            }
    }

    /// 当たった会社の code。説明の前の方（主な事業）で当たるほど先。
    public static func match(_ query: String, in entries: [Entry]) -> [String] {
        let terms = terms(query)
        guard !terms.isEmpty else { return [] }
        var hits: [(position: Int, code: String)] = []
        for entry in entries {
            var positions: [Int] = []
            for forms in terms {
                let found = forms.compactMap { form in
                    entry.text.range(of: form).map {
                        entry.text.distance(from: entry.text.startIndex, to: $0.lowerBound)
                    }
                }
                guard let first = found.min() else { break }
                positions.append(first)
            }
            if positions.count == terms.count {
                hits.append((positions.min() ?? 0, entry.code))
            }
        }
        return hits.sorted { ($0.position, $0.code) < ($1.position, $1.code) }.map(\.code)
    }
}
