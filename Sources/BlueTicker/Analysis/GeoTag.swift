// 地域ラベルの地理タグ（決定論）。開示どおりのラベルは保持し、裏側にキーを付ける。
// 方針・規則は docs/decisions/geo-tags.md。マスタと別名辞書は assets/geo/（正本）を
// GeoTagSeed.generated.swift に埋め込んで読む。Jev も LLM も使わない。
//
// 解決の順序: 別名辞書（実在ラベル）→ マスタの名称 → 構造規則（括弧・スラッシュ・並記・「その他」）。
// 解けないものは UNRESOLVED のままにして、無理にタグを付けない。

import Foundation

/// ラベル1つの解釈結果。
public struct GeoResolution: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// `keys`（並記は複数）と、任意の `parent`（文脈。キーの一部ではない）。
        case keys = "KEYS"
        /// `base` から `except` を除く（`アジア(中国除く)`）。
        case difference = "DIFFERENCE"
        /// `parent` の残余（`その他(アジア)` → parent = R:ASIA）。
        case others = "OTHERS"
        /// 国内 / 海外（`keys` に DOMESTIC / OVERSEAS）。
        case relative = "RELATIVE"
        /// 地理を表さないラベル。
        case nonGeo = "NON_GEO"
        /// 解けない。
        case unresolved = "UNRESOLVED"
    }

    public var kind: Kind
    public var keys: [String] = []
    public var parent: String?
    public var base: [String] = []
    public var except: [String] = []
    public var reason: String?

    public static func keys(_ keys: [String], parent: String? = nil) -> GeoResolution {
        GeoResolution(kind: .keys, keys: keys, parent: parent)
    }

    public static func unresolved(_ reason: String) -> GeoResolution {
        GeoResolution(kind: .unresolved, reason: reason)
    }
}

public enum GeoTags {
    public static let domestic = "DOMESTIC"
    public static let overseas = "OVERSEAS"
    public static let others = "OTHERS"
    public static let world = "R:WORLD"

    // MARK: - 解釈

    /// ラベルを解釈する。脚注・空白を除いて正規化してから、辞書→マスタ→構造規則の順に当てる。
    public static func resolve(_ label: String) -> GeoResolution {
        resolve(label, siblings: nil)
    }

    /// 同じ書類の他の行のキー（`siblings`）を文脈にして解釈する。包含関係にある並記（「中国・アジア」「アジア・中国他」）は、
    /// 含まれる側（子）が他の行に別立てであれば「親から子を除いた範囲」、なければ親だけにする。
    public static func resolve(_ label: String, siblings: Set<String>?) -> GeoResolution {
        let text = normalize(label)
        guard !text.isEmpty else { return .unresolved("空のラベル") }
        if let hit = seed.aliases[text] { return hit }
        return structural(text, depth: 0, siblings: siblings)
    }

    /// NFKC・空白除去・脚注（「（注）2」「※1」）除去。辞書のキーと同じ形にする。
    public static func normalize(_ label: String) -> String {
        var text = label.precomposedStringWithCompatibilityMapping
        for pattern in [#"[(][注脚][^)]*[)]\s*[0-9]*"#, #"[※*]\s*[0-9]*"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{3000}", with: "")
    }

    // MARK: - 版

    /// ラベルの読み方を表す 8 桁の版。変わると保存済みの結果（`geo_version`）が古いと判定され、全行を付け直す。
    /// 地域に含まれる国の一覧はタグに保存しないので、一覧を変えても版は変わらない（`labelFingerprint`）。
    public static let seedFingerprint: String =
        labelFingerprint == initialLabelFingerprint ? initialSeedFingerprint : labelFingerprint

    /// 版の計算を「ラベルの読み方」に切り替えた時点の値と、そのとき保存済みだった版。切り替えだけで付け直さないための対応。
    private static let initialLabelFingerprint = "5455b8fc"
    private static let initialSeedFingerprint = "c42a2463"

    /// 解釈結果を左右するものだけの指紋: 別名辞書、読み取りに使う名称、キーどうしの包含（並記の解釈に使う）。
    static let labelFingerprint: String = {
        let names = seed.nameToKey.map { "\($0.key)=\($0.value):\(seed.entityTypes[$0.value] ?? "")" }.sorted()
        let keys = Set(seed.nameToKey.values).sorted()
        let sets = keys.map { countries(of: $0) }
        var supersets: [String] = []
        for (i, outer) in keys.enumerated() {
            for (j, inner) in keys.enumerated() where i != j && !sets[j].isEmpty && sets[i].isSuperset(of: sets[j]) {
                supersets.append("\(outer)>\(inner)")
            }
        }
        let lines = names + supersets
        return fingerprint(Array(lines.joined(separator: "\n").utf8) + Array(GeoTagSeed.aliasesJSON.utf8))
    }()

    /// `GET /v1/geo/regions` の ETag。地図だけの行も含むマスタ全体の指紋。
    public static let mapFingerprint: String = fingerprint(Array(GeoTagSeed.masterJSON.utf8))

    private static func fingerprint(_ bytes: [UInt8]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex.prefix(8)
    }

    // MARK: - マスタ

    public static func entityType(of key: String) -> String? { seed.entityTypes[key] }

    /// キーを国（ISO alpha-2）の集合へ展開する。国はそのまま、疑似キー（OTHERS 等）は空。
    public static func countries(of key: String) -> Set<String> {
        guard seed.entityTypes[key] != nil else { return [] }
        return expand(key, stack: [])
    }

    /// 地図用の展開表。地域（`R:`）・グループ（`G:`）のキーごとに、含まれる国（ISO alpha-2）を昇順で並べる。
    /// 国が空になるキーと疑似キー（DOMESTIC / OVERSEAS / OTHERS）は含めない。
    public static func regionExpansion() -> [String: [String]] {
        var table: [String: [String]] = [:]
        for (key, type) in seed.entityTypes where type == "REGION" || type == "GROUP" {
            let countries = expand(key, stack: [])
            if !countries.isEmpty { table[key] = countries.sorted() }
        }
        return table
    }

    /// 辞書にある国（ISO alpha-2）の一覧（昇順）。
    public static func allCountryKeys() -> [String] {
        seed.entityTypes.filter { $0.value == "COUNTRY" }.map(\.key).sorted()
    }

    private static func expand(_ key: String, stack: Set<String>) -> Set<String> {
        if seed.entityTypes[key] == "COUNTRY" { return [key] }
        guard !stack.contains(key) else { return [] }
        var out: Set<String> = []
        for child in seed.contains[key] ?? [] { out.formUnion(expand(child, stack: stack.union([key]))) }
        return out
    }

    // MARK: - 構造規則

    private static let exceptWords = ["を除く", "除く", "を除いた", "以外", "除"]
    private static let includeWords = ["を含む", "含む", "含め"]
    private static let separators = ["・", "、", ",", "/", "及び", "および", "と"]

    private static func structural(_ text: String, depth: Int, siblings: Set<String>? = nil) -> GeoResolution {
        guard depth < 4 else { return .unresolved("入れ子が深い") }
        if let key = seed.nameToKey[text] { return keyResolution(key) }

        // 親(子) / 子(親) / 補足の括弧: 「タイ(アジア)」「アジア(中国除く)」「中国(香港含む)」
        if let (head, inner) = bracket(text) {
            if exceptWords.contains(where: { inner.contains($0) }) {
                let base = keyList(head)
                let removed = keyList(stripExcept(inner))
                guard let base, let removed else { return .unresolved("除外の対象を解けない") }
                return GeoResolution(kind: .difference, base: base, except: removed)
            }
            if includeWords.contains(where: { inner.contains($0) }) {
                let extra = keyList(includeWords.reduce(inner) { $0.replacingOccurrences(of: $1, with: "") })
                if let headKeys = keyList(head), let extra { return .keys(unique(headKeys + extra)) }
                return .unresolved("包含の対象を解けない")
            }
            if inner == "その他" || inner == "他" {
                if let parent = seed.nameToKey[head] { return GeoResolution(kind: .others, parent: parent) }
                return .unresolved("残余の親を解けない")
            }
            if head == "その他" || head == "他" {
                if let parent = seed.nameToKey[inner] { return GeoResolution(kind: .others, parent: parent) }
                return .unresolved("残余の親を解けない")
            }
            let child = structural(head, depth: depth + 1, siblings: siblings)
            if child.kind == .keys, let parent = seed.nameToKey[inner] {
                return .keys(child.keys, parent: child.keys == [parent] ? nil : parent)
            }
            // 括弧の中が辞書にない補足（「(うち米国)」など）は、見出し語だけで読む。
            if child.kind == .keys || child.kind == .others || child.kind == .relative { return child }
            return child
        }

        // 親/子: 「東アジア/中国」
        if let slash = text.firstIndex(where: { $0 == "/" || $0 == "／" }) {
            let parentText = String(text[..<slash])
            let childText = String(text[text.index(after: slash)...])
            if let parent = seed.nameToKey[parentText] {
                if childText == "その他" { return GeoResolution(kind: .others, parent: parent) }
                if let child = seed.nameToKey[childText] {
                    return .keys([child], parent: child == parent ? nil : parent)
                }
            }
        }

        // 並記: 「中国・韓国」。すべての要素が解けるときだけ。
        if let keys = keyList(text), keys.count > 1 { return collapsed(unique(keys), siblings: siblings) }

        // 「その他X」「Xその他」
        if text.hasPrefix("その他") {
            var rest = String(text.dropFirst("その他".count))
            if rest.hasPrefix("の") { rest.removeFirst() }
            if let parent = seed.nameToKey[rest] { return GeoResolution(kind: .others, parent: parent) }
        }
        // 「アジアその他」「アジア等」は親の残り。「欧州他」「アジア・その他」は成分 + その他。
        for suffix in ["その他", "等"] where text.hasSuffix(suffix) && text.count > suffix.count {
            let head = String(text.dropLast(suffix.count))
            if let parent = seed.nameToKey[head] { return GeoResolution(kind: .others, parent: parent) }
        }
        if text.hasSuffix("他"), text.count > 1, let head = seed.nameToKey[String(text.dropLast())] {
            return .keys([head, others])
        }
        // 「アジア・中国他」: 並記（2 要素以上）に「他」が付く。包含関係があれば親（と文脈で除く子）、なければ成分 + その他。
        for suffix in ["その他", "他"] where text.hasSuffix(suffix) && text.count > suffix.count {
            let head = String(text.dropLast(suffix.count))
            if let keys = keyList(head), keys.count > 1 {
                let result = collapsed(unique(keys), siblings: siblings)
                if result.kind == .keys, result.keys == unique(keys) { return .keys(unique(keys) + [others]) }
                return result
            }
        }
        return .unresolved("辞書にない表記")
    }

    /// 並記のうち、他の要素の国集合に含まれる要素（子）を落とす。残りが親ひとつで、落とした子が同じ書類の他の行に
    /// 別立てであるとき（`siblings`）は、親から子を除いた範囲（DIFFERENCE）にする。包含関係がなければそのまま。
    private static func collapsed(_ keys: [String], siblings: Set<String>?) -> GeoResolution {
        let sets = keys.map { countries(of: $0) }
        var kept: [String] = []
        var removed: [String] = []
        for index in keys.indices {
            let own = sets[index]
            let contained = !own.isEmpty && keys.indices.contains { other in
                other != index && sets[other].isSuperset(of: own) && (sets[other] != own || other < index)
            }
            if contained { removed.append(keys[index]) } else { kept.append(keys[index]) }
        }
        if removed.isEmpty { return .keys(keys) }
        if let siblings, kept.count == 1 {
            let separate = removed.filter { siblings.contains($0) }
            if !separate.isEmpty { return GeoResolution(kind: .difference, base: kept, except: separate) }
        }
        return .keys(kept)
    }

    private static func keyResolution(_ key: String) -> GeoResolution {
        switch seed.entityTypes[key] {
        case "RELATIVE": return GeoResolution(kind: .relative, keys: [key])
        case "RESIDUAL": return GeoResolution(kind: .others, parent: world)
        default: return .keys([key])
        }
    }

    /// 「見出し(中身)」に分ける。末尾が閉じ括弧で、見出しが空でないときだけ。
    private static func bracket(_ text: String) -> (head: String, inner: String)? {
        guard text.hasSuffix(")"), let open = text.firstIndex(of: "("), open > text.startIndex else { return nil }
        let head = String(text[..<open])
        let inner = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
        return inner.isEmpty ? nil : (head, inner)
    }

    private static func stripExcept(_ text: String) -> String {
        var out = text
        for word in exceptWords.sorted(by: { $0.count > $1.count }) {
            out = out.replacingOccurrences(of: word, with: "")
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "、,・。"))
    }

    /// 単独の名称、または区切りで並べた名称のすべてがキーに解けるときの、キーの列。
    private static func keyList(_ text: String) -> [String]? {
        if let key = seed.nameToKey[text] { return [key] }
        var parts = [text]
        for separator in separators { parts = parts.flatMap { $0.components(separatedBy: separator) } }
        parts = parts.filter { !$0.isEmpty }
        guard parts.count > 1 else { return nil }
        let keys = parts.compactMap { seed.nameToKey[$0] }
        return keys.count == parts.count ? keys : nil
    }

    private static func unique(_ keys: [String]) -> [String] {
        var seen: Set<String> = []
        return keys.filter { seen.insert($0).inserted }
    }

    // MARK: - シード

    private struct Seed: Sendable {
        var entityTypes: [String: String]
        var nameToKey: [String: String]
        var contains: [String: [String]]
        var aliases: [String: GeoResolution]
    }

    private static let seed: Seed = {
        let decoder = JSONDecoder()
        guard let masterData = GeoTagSeed.masterJSON.data(using: .utf8),
            let aliasData = GeoTagSeed.aliasesJSON.data(using: .utf8),
            let master = try? decoder.decode(MasterFile.self, from: masterData),
            let aliasFile = try? decoder.decode(AliasFile.self, from: aliasData)
        else {
            // 生成物が壊れていると全ラベルが解けなくなる。テストで検出する。
            return Seed(entityTypes: [:], nameToKey: [:], contains: [:], aliases: [:])
        }
        var types: [String: String] = [:]
        var names: [String: String] = [:]
        for entity in master.entities {
            types[entity.key] = entity.type
            // 地図だけの国は、ラベルの解釈には使わない（使うなら `mapOnly` を外す。版が変わり付け直しになる）。
            if entity.mapOnly == true { continue }
            for name in [entity.name] + entity.names {
                let normalized = normalize(name)
                if names[normalized] == nil { names[normalized] = entity.key }
            }
        }
        var contains: [String: [String]] = [:]
        for relation in master.relations where relation.type == "CONTAINS" {
            contains[relation.from, default: []].append(relation.to)
        }
        return Seed(
            entityTypes: types, nameToKey: names, contains: contains,
            aliases: aliasFile.aliases.mapValues { $0.resolution })
    }()

    private struct MasterFile: Decodable {
        struct Entity: Decodable {
            var key: String
            var type: String
            var name: String
            var names: [String]
            var mapOnly: Bool?
        }
        struct Relation: Decodable {
            var from: String
            var type: String
            var to: String
        }
        var entities: [Entity]
        var relations: [Relation]
    }

    private struct AliasFile: Decodable {
        var aliases: [String: AliasEntry]
    }

    private struct AliasEntry: Decodable {
        var kind: String
        var keys: [String]?
        var key: String?
        var parent: String?
        var base: StringOrList?
        var except: [String]?
        var reason: String?

        var resolution: GeoResolution {
            let kind = GeoResolution.Kind(rawValue: kind) ?? .unresolved
            switch kind {
            case .keys: return GeoResolution(kind: .keys, keys: keys ?? [], parent: parent)
            case .difference:
                return GeoResolution(kind: .difference, base: base?.values ?? [], except: except ?? [])
            case .others: return GeoResolution(kind: .others, parent: parent)
            case .relative: return GeoResolution(kind: .relative, keys: key.map { [$0] } ?? [])
            case .nonGeo: return GeoResolution(kind: .nonGeo)
            case .unresolved: return GeoResolution(kind: .unresolved, reason: reason)
            }
        }
    }

    private struct StringOrList: Decodable {
        var values: [String]
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let one = try? container.decode(String.self) {
                values = [one]
            } else {
                values = try container.decode([String].self)
            }
        }
    }
}
