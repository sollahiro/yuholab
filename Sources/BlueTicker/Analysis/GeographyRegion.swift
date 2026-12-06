// 地域別売上の地域ラベルを、年をまたいで比べられるコードへ寄せる。
// 決定論の辞書だけ（Jev も LLM も使わない）。辞書に無いラベルは region を nil にして、
// 開示のラベルをそのまま返す。複合ラベル（「アジア・オセアニア」など）は成分に分けて
// 成分コードを正規順に `+` でつなぐ。

import Foundation

public enum GeographyRegion {
    /// 成分の正規順。複合コードの並びと表示順に使う。
    public static let order: [String] = [
        "japan", "united_states", "north_america", "americas", "latin_america",
        "europe", "asia", "china", "oceania", "middle_east", "africa", "overseas", "other",
    ]

    /// 粗い区分への持ち上げ。段 1 は国・大国を地域へ（米国→北米、中国→アジア）、
    /// 段 2 は北米・中南米も米州へ。段 0 は何もしない。表に無いコードはそのまま。
    static let liftTables: [[String: String]] = [
        [:],
        ["united_states": "north_america", "china": "asia"],
        [
            "united_states": "americas", "north_america": "americas",
            "latin_america": "americas", "china": "asia",
        ],
    ]

    /// 先に当たったものを採る。長い語・具体的な語を前に置く。
    private static let dictionary: [(code: String, words: [String])] = [
        ("united_states", ["アメリカ合衆国", "米国", "合衆国", "USA"]),
        ("latin_america", ["中南米", "ラテンアメリカ", "南米", "中米"]),
        ("north_america", ["北米", "北アメリカ", "カナダ"]),
        ("americas", ["米州", "米洲", "米大陸", "アメリカ", "米"]),
        ("europe", ["欧州", "ヨーロッパ", "EMEA", "欧"]),
        ("china", ["中国", "中華人民共和国"]),
        ("asia", ["アジア"]),
        ("oceania", ["オセアニア", "豪州", "大洋州", "オーストラリア"]),
        ("middle_east", ["中東"]),
        ("africa", ["アフリカ"]),
        ("japan", ["日本", "国内", "本邦"]),
        ("overseas", ["海外", "国外", "外国", "在外"]),
        ("other", ["その他", "そのほか", "他"]),
    ]

    private static let separators = ["・", "･", "／", "/", "、", "，", ",", "＆", "&", "及び", "および"]

    public struct Normalized: Equatable, Sendable {
        /// 成分コードを正規順に `+` でつないだもの。辞書に無い成分が 1 つでもあれば nil。
        public var region: String?
        public var components: [String]
    }

    /// 親の見出しの下の子を「子（親）」で出した形（「タイ（アジア）」「その他（米州）」）の親になれる語。
    private static let childParents: Set<String> = [
        "アジア", "米州", "北米", "欧州", "ヨーロッパ", "中南米", "オセアニア", "中東", "アフリカ",
    ]

    /// 地理タグ（`GeoTags`）で解いてから、既存の粗い区分コードへ寄せる。
    /// 新しいリゾルバが区分コードへ寄せられないとき（解けない・国だけ）は、従来の語の辞書へ落とす。
    public static func normalize(label: String) -> Normalized {
        if let tagged = normalizeByGeoTag(label: label) { return tagged }
        return legacyNormalize(label: label)
    }

    /// 地理タグの解釈結果を区分コードへ寄せる。1つでも区分コードが無い成分があれば nil。
    static func normalizeByGeoTag(label: String) -> Normalized? {
        let resolution = GeoTags.resolve(label)
        var codes: [String] = []
        switch resolution.kind {
        case .keys, .relative:
            var keys = resolution.keys
            // 「中国(香港含む)」「中国・香港」は中国。香港・マカオ単独は区分コードを持たない。
            if keys.contains("CN") { keys.removeAll { $0 == "HK" || $0 == "MO" } }
            for key in keys {
                guard let mapped = regionCodes(forKey: key) else { return nil }
                codes += mapped
            }
        case .difference:
            // 従来どおり、除外は成分に数えず、除外前の地域で寄せる。
            for key in resolution.base {
                guard let mapped = regionCodes(forKey: key) else { return nil }
                codes += mapped
            }
        case .others:
            guard let parent = resolution.parent else { return nil }
            if parent == GeoTags.world || parent == GeoTags.overseas || parent == GeoTags.domestic {
                codes = ["other"]
            } else {
                guard let mapped = regionCodes(forKey: parent) else { return nil }
                codes = mapped
            }
        case .nonGeo, .unresolved:
            return nil
        }
        guard !codes.isEmpty else { return nil }
        let unique = Array(Set(codes)).sorted { rank($0) < rank($1) }
        return Normalized(region: unique.joined(separator: "+"), components: unique)
    }

    /// 地理タグのキー → 区分コード（複合は複数）。区分コードが無いキーは nil。
    private static func regionCodes(forKey key: String) -> [String]? {
        switch key {
        case "JP", "DOMESTIC": return ["japan"]
        case "OVERSEAS": return ["overseas"]
        case "OTHERS": return ["other"]
        case "US": return ["united_states"]
        case "CN": return ["china"]
        case "CA", "R:NORTH_AMERICA": return ["north_america"]
        case "R:CENTRAL_AMERICA", "R:SOUTH_AMERICA", "R:LATIN_AMERICA", "R:NORTH_CENTRAL_AMERICA":
            return ["latin_america"]
        case "R:AMERICAS": return ["americas"]
        case "R:EUROPE": return ["europe"]
        case "G:EMEA": return ["europe", "middle_east", "africa"]
        case "G:EURO_AMERICA": return ["europe", "north_america"]
        case "R:ASIA", "R:EAST_ASIA", "R:SOUTHEAST_ASIA", "R:SOUTH_ASIA", "R:CENTRAL_ASIA": return ["asia"]
        case "R:ASIA_OCEANIA": return ["asia", "oceania"]
        case "R:OCEANIA", "AU": return ["oceania"]
        case "R:MIDDLE_EAST": return ["middle_east"]
        case "R:AFRICA", "R:WEST_AFRICA": return ["africa"]
        default: return nil
        }
    }

    /// 従来の語の辞書（部分一致）。新しいリゾルバで区分コードに寄せられないときだけ使う。
    static func legacyNormalize(label: String) -> Normalized {
        // 「子（親）」は子の地域として読む。「その他（アジア）」はアジアの残りなのでアジア。
        // 子が辞書に無い（タイ）ときは region を nil にして、開示の名前のまま別の行にする。
        let pair = label.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
        if let open = pair.firstIndex(where: { $0 == "（" || $0 == "(" }),
            let close = pair.lastIndex(where: { $0 == "）" || $0 == ")" }),
            close == pair.index(before: pair.endIndex), open > pair.startIndex
        {
            let child = String(pair[..<open])
            let parent = String(pair[pair.index(after: open)..<close])
            if childParents.contains(parent), !child.hasPrefix("うち") {
                if child == "その他" || child == "他" { return normalize(label: parent) }
                return normalize(label: child)
            }
        }
        var text = label
        // 脚注・括弧書き（「（注）2」「（中国を除く）」「（うち米国）」）は成分に数えない。
        for pattern in [#"[（(][^）)]*[）)]"#, #"[※＊*]\s*[0-9０-９]*"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
        guard !text.isEmpty else { return Normalized(region: nil, components: []) }
        var tokens = [text]
        for separator in separators {
            tokens = tokens.flatMap { $0.components(separatedBy: separator) }
        }
        tokens = tokens.filter { !$0.isEmpty }
        var codes: [String] = []
        for token in tokens {
            // 「アジアその他」「米州その他」は、その地域の残り（親の見出しの下の「その他」）。
            // 世界のその他を足さず、その地域だけにする（足すと「その他」でアジアと米州がつながる）。
            if token.count > "その他".count, token.hasSuffix("その他"),
                let head = code(of: String(token.dropLast("その他".count)))
            {
                codes.append(head)
                continue
            }
            // 「欧州他」「アジア他」は成分 + その他。
            if token.count >= 2, token.hasSuffix("他"), token != "その他",
                let head = code(of: String(token.dropLast()))
            {
                codes.append(head)
                codes.append("other")
                continue
            }
            guard let found = code(of: token) else {
                return Normalized(region: nil, components: [])
            }
            codes.append(found)
        }
        let unique = Array(Set(codes)).sorted { rank($0) < rank($1) }
        return Normalized(region: unique.joined(separator: "+"), components: unique)
    }

    /// 地域コード（複合は「・」でつなぐ）の表示名。辞書に無い成分があれば nil。
    static func displayName(of region: String) -> String? {
        let parts = region.split(separator: "+").map { displayNames[String($0)] }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }.joined(separator: "・")
    }

    private static let displayNames: [String: String] = [
        "japan": "日本", "united_states": "米国", "north_america": "北米", "americas": "米州",
        "latin_america": "中南米", "europe": "欧州", "asia": "アジア", "china": "中国",
        "oceania": "オセアニア", "middle_east": "中東", "africa": "アフリカ", "overseas": "海外",
        "other": "その他",
    ]

    private static func code(of token: String) -> String? {
        // 「その他の地域」「その他海外」は other。「その他の米州」「その他アジア」のように、
        // 「その他」のあとに地域名が続くときは、その地域（米国を除いた米州、など）として扱う。
        if token.hasPrefix("その他") {
            var rest = String(token.dropFirst("その他".count))
            if rest.hasPrefix("の") { rest.removeFirst() }
            let regional = Set(["japan", "overseas", "other"])
            if !rest.isEmpty,
                let entry = dictionary.first(where: { entry in
                    !regional.contains(entry.code) && entry.words.contains(where: { rest.contains($0) })
                })
            {
                return entry.code
            }
            return "other"
        }
        if token == "他" || token == "そのほか" { return "other" }
        for entry in dictionary where entry.words.contains(where: { token.contains($0) }) {
            return entry.code
        }
        return nil
    }

    private static func rank(_ code: String) -> Int {
        order.firstIndex(of: code) ?? order.count
    }

    /// 成分を `level` 段の持ち上げ表で粗い区分へ寄せる。
    static func lift(_ code: String, level: Int) -> String {
        let table = liftTables[min(max(level, 0), liftTables.count - 1)]
        return table[code] ?? code
    }
}
