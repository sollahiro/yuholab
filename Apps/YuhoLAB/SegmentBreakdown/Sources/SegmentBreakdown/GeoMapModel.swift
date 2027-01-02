import Foundation

/// 世界地図の塗り分け。地域別の各行の地理タグ（`breakdown?axis=geography` の行の `geo`）と、
/// 展開表（`GET /v1/geo/regions`）から、国ごとにどの行で塗るかを決める。
/// 画面に出す名前は開示どおりの項目名で、タグは塗る範囲を決めるためだけに使う。

/// 地域別の 1 行（`geo` つき）。`kind` は KEYS / DIFFERENCE / OTHERS / RELATIVE / NON_GEO / UNRESOLVED。
struct GeoRowInput: Equatable {
    var label: String
    var value: Double
    var kind: String
    var keys: [String] = []
    var parent: String? = nil
    var base: [String] = []
    var except: [String] = []
}

/// `GET /v1/geo/regions` の応答。
struct GeoExpansion: Equatable {
    var countries: [String]
    var regions: [String: [String]]

    /// キー（国・地域・グループ）に含まれる国。国のキーはそのまま、知らないキーは空。
    func expand(_ key: String) -> Set<String> {
        if let list = regions[key] { return Set(list) }
        return countries.contains(key) ? [key] : []
    }
}

enum GeoMapUnavailable: Error, Equatable {
    /// 塗れない行（解けない・地理でない・国内/海外だけ）がある。グラフだけにする。
    case unpaintableRows
    /// 塗れる行が無い。
    case nothingToPaint
}

struct GeoMapModel: Equatable {
    /// 国（ISO alpha-2）→ 塗る行の添字（入力の並び）。
    var fills: [String: Int]
    /// 行ごとの国の集合（点で出す小国の判定などに使う）。
    var rowCountries: [Int: Set<String>]

    /// 地図を出せるか。出せない理由つきで返す。
    static func build(rows: [GeoRowInput], expansion: GeoExpansion) -> Result<GeoMapModel, GeoMapUnavailable> {
        let positive = rows.enumerated().filter { $0.element.value > 0 }
        guard !positive.isEmpty else { return .failure(.nothingToPaint) }

        var scopes: [Int: Set<String>] = [:]
        var othersRows: [Int] = []
        for (index, row) in positive {
            switch row.kind {
            case "KEYS":
                let set = row.keys.reduce(into: Set<String>()) { $0.formUnion(expansion.expand($1)) }
                guard !set.isEmpty else { return .failure(.unpaintableRows) }
                scopes[index] = set
            case "DIFFERENCE":
                let base = row.base.reduce(into: Set<String>()) { $0.formUnion(expansion.expand($1)) }
                let removed = row.except.reduce(into: Set<String>()) { $0.formUnion(expansion.expand($1)) }
                let set = base.subtracting(removed)
                guard !set.isEmpty else { return .failure(.unpaintableRows) }
                scopes[index] = set
            case "OTHERS":
                othersRows.append(index)
            case "RELATIVE" where row.keys.contains("DOMESTIC"):
                // 「国内」は日本（キーエンスの「国内・米国・中国・海外その他」）。
                scopes[index] = ["JP"]
            default:
                // RELATIVE（海外）/ NON_GEO / UNRESOLVED は地図に塗れない。
                return .failure(.unpaintableRows)
            }
        }
        guard !scopes.isEmpty || !othersRows.isEmpty else { return .failure(.nothingToPaint) }

        // 国が複数の行に重なるときは、範囲の狭い行（具体的な行）を優先する。
        var fills: [String: Int] = [:]
        for (index, set) in scopes.sorted(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) }) {
            for country in set where fills[country] == nil { fills[country] = index }
        }

        var rowCountries = scopes
        // 「その他」は、塗られていない領域全体（親があれば親の中の塗られていない部分）。
        for index in othersRows {
            let row = rows[index]
            let universe: Set<String> =
                row.parent.map { expansion.expand($0) } ?? Set(expansion.countries)
            var set: Set<String> = []
            for country in universe where fills[country] == nil { set.insert(country) }
            guard !set.isEmpty else { continue }
            for country in set { fills[country] = index }
            rowCountries[index] = set
        }
        return .success(GeoMapModel(fills: fills, rowCountries: rowCountries))
    }
}

extension GeoRowInput {
    /// 地域別（`breakdown?axis=geography`）の応答から、地図に塗る行を作る。報告セグメントの行（`row_kind=segment`）で
    /// 売上が正のものだけ（`segment` 軸では外部売上。報告セグメントが地域の会社）。地理タグが無い行は UNRESOLVED 扱い（塗れない行になり、地図は出さない）。
    static func rows(from response: BreakdownResponse) -> [GeoRowInput] {
        (response.breakdown?.rows ?? []).compactMap { row in
            guard row.rowKind == "segment", let amount = row.amount ?? row.externalSales?.value, amount > 0
            else { return nil }
            guard let geo = row.geo else {
                return GeoRowInput(label: row.label, value: amount, kind: "UNRESOLVED")
            }
            return GeoRowInput(
                label: row.label, value: amount, kind: geo.kind, keys: geo.keys ?? [],
                parent: geo.parent, base: geo.base?.values ?? [], except: geo.except ?? [])
        }
    }
}

extension GeoExpansion {
    init(_ response: GeoRegionsResponse) {
        self.init(countries: response.countries, regions: response.regions)
    }
}

/// 地域別カードの世界地図に出す中身。行は大きい順で、`fills` は国 → 行の添字（色の番号と同じ）。
struct RegionMapModel: Equatable {
    struct Item: Equatable, Identifiable {
        var id: Int
        var label: String
        var value: Double
        /// 構成比（0...1）。塗れる行の合計に対する割合。
        var share: Double
        /// 範囲の無い「その他」（塗られていない領域全体）。地図は塗らず、一覧の点も中立色にする。
        var isOthers: Bool = false
        /// 構成比の表示を決め打ちにするとき（「90%+」「<10%」）。nil は `share` から作る。
        var shareText: String? = nil
    }

    var items: [Item]
    var fills: [String: Int]
    /// 地図を、この国が枠いっぱいに入る大きさに固定して出す（日本だけ塗る会社。ISO コード）。nil は世界全体。
    var fit: String? = nil

    /// 範囲の無い「その他」（塗られていない領域全体）。親が世界全体でない（限られた地域の）「その他」は含まない。
    fileprivate static func isUnpaintedOthers(_ row: GeoRowInput) -> Bool {
        // 親が世界全体（R:WORLD）の「その他」も、範囲が無いのと同じ（塗られていない領域全体）。
        row.kind == "OTHERS" && (row.parent == nil || row.parent == "R:WORLD" || row.parent == "OVERSEAS")
    }

    /// 地域別（最新の有報）の応答と展開表から作る。塗れない行がある・塗る行が無いときは nil（地図は出さずグラフだけ）。

    static func make(response: BreakdownResponse, regions: GeoRegionsResponse) -> RegionMapModel? {
        // 構成比が 0.0% に丸まる行は、地図（塗り・数値・一覧）に出さない。
        let rows = visibleRows(GeoRowInput.rows(from: response))
        // 日本と海外（国内・海外だけの開示、日本とその他だけ）は、日本だけを大きく塗る。
        if let domestic = domesticOnly(rows: rows) { return domestic }
        guard case .success(let geo) = GeoMapModel.build(rows: rows, expansion: GeoExpansion(regions)) else {
            // 塗れない行があっても、日本の行が分かれば日本だけを塗る。
            return japanKnown(rows: rows)
        }
        let order = rows.indices.sorted { rows[$0].value > rows[$1].value }
        let total = rows.reduce(0) { $0 + $1.value }
        guard total > 0 else { return nil }
        var rankOf: [Int: Int] = [:]
        let items = order.enumerated().map { rank, index -> Item in
            rankOf[index] = rank
            return Item(
                id: rank, label: rows[index].label, value: rows[index].value,
                share: rows[index].value / total, isOthers: Self.isUnpaintedOthers(rows[index]))
        }
        // 範囲の無い「その他」は塗らない（地図では下地の色のまま）。「その他（アジア）」のように親の範囲がある行は塗る。
        var fills: [String: Int] = [:]
        for (country, index) in geo.fills where !Self.isUnpaintedOthers(rows[index]) {
            if let rank = rankOf[index] { fills[country] = rank }
        }
        return RegionMapModel(items: items, fills: fills)
    }

    /// 構成比を小数 1 桁で出したとき 0.0% になる行を除く。
    static func visibleRows(_ rows: [GeoRowInput]) -> [GeoRowInput] {
        let total = rows.reduce(0) { $0 + $1.value }
        guard total > 0 else { return rows }
        return rows.filter { $0.value / total >= 0.0005 }
    }

    /// 日本と海外だけの開示（「日本」「海外」・「国内」「海外」・「日本」「その他」）。日本だけを塗り、地図は日本が枠いっぱいに入る大きさにする。
    /// 日本・海外以外の行があるときは nil。
    static func domesticOnly(rows: [GeoRowInput]) -> RegionMapModel? {
        func isDomestic(_ row: GeoRowInput) -> Bool {
            (row.kind == "KEYS" && row.keys == ["JP"]) || (row.kind == "RELATIVE" && row.keys.contains("DOMESTIC"))
        }
        // 海外（RELATIVE）のほか、日本以外の全体を指す範囲の無い「その他」も、日本だけを塗る表示の対象。
        func isOverseas(_ row: GeoRowInput) -> Bool {
            (row.kind == "RELATIVE" && row.keys.contains("OVERSEAS")) || RegionMapModel.isUnpaintedOthers(row)
        }
        guard rows.contains(where: isDomestic), rows.allSatisfy({ isDomestic($0) || isOverseas($0) }) else {
            return nil
        }
        return paintJapan(rows: rows, isOverseas: isOverseas)
    }

    /// 全部の行は塗れないが、日本の行が分かる開示。日本の行だけを塗り、ほかの行は塗らない（一覧の点は中立色）。
    /// 日本の行が無いときは nil。
    static func japanKnown(rows: [GeoRowInput]) -> RegionMapModel? {
        func isJapan(_ row: GeoRowInput) -> Bool {
            (row.kind == "KEYS" && row.keys == ["JP"])
                || (row.kind == "RELATIVE" && row.keys.contains("DOMESTIC"))
                || (row.kind == "OTHERS" && row.parent == "DOMESTIC")
        }
        guard rows.contains(where: isJapan) else { return nil }
        return paintJapan(rows: rows, isOverseas: { !isJapan($0) })
    }

    private static func paintJapan(
        rows: [GeoRowInput], isOverseas: (GeoRowInput) -> Bool
    ) -> RegionMapModel? {
        let total = rows.reduce(0) { $0 + $1.value }
        guard total > 0 else { return nil }
        let order = rows.indices.sorted { rows[$0].value > rows[$1].value }
        var fills: [String: Int] = [:]
        let items = order.enumerated().map { rank, index -> Item in
            let overseas = isOverseas(rows[index])
            if !overseas { fills["JP"] = rank }
            return Item(
                id: rank, label: rows[index].label, value: rows[index].value,
                share: rows[index].value / total, isOthers: overseas)
        }
        return RegionMapModel(items: items, fills: fills, fit: "JP")
    }

    /// 地域別の開示がない会社のうち、国内が9割超（「90%+」「<10%」）・海外売上なし（「100%」）。日本だけを塗る。
    enum DomesticShare: Equatable, Sendable {
        /// 国内が9割超（「90%+」「<10%」）。
        case over90
        /// 海外売上なし（「100%」）。
        case all
        /// 海外は重要性が乏しいと述べるだけで割合は書かれていない（「≤100%」）。
        case upTo100
    }

    static func domesticDominant(over90: Bool) -> RegionMapModel {
        domesticDominant(share: over90 ? .over90 : .all)
    }

    static func domesticDominant(share: DomesticShare) -> RegionMapModel {
        let over90 = share == .over90
        let text: String
        switch share {
        case .over90: text = "90%+"
        case .all: text = "100%"
        case .upTo100: text = "≤100%"
        }
        var items = [Item(id: 0, label: "日本", value: 0, share: over90 ? 0.9 : 1, shareText: text)]
        if over90 {
            items.append(Item(id: 1, label: "海外", value: 0, share: 0.1, isOthers: true, shareText: "<10%"))
        }
        return RegionMapModel(items: items, fills: ["JP": 0], fit: "JP")
    }
}
