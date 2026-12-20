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
    var base: String? = nil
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
                guard let base = row.base else { return .failure(.unpaintableRows) }
                let removed = row.except.reduce(into: Set<String>()) { $0.formUnion(expansion.expand($1)) }
                let set = expansion.expand(base).subtracting(removed)
                guard !set.isEmpty else { return .failure(.unpaintableRows) }
                scopes[index] = set
            case "OTHERS":
                othersRows.append(index)
            default:
                // RELATIVE（国内・海外）/ NON_GEO / UNRESOLVED は地図に塗れない。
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
                parent: geo.parent, base: geo.base, except: geo.except ?? [])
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
    }

    var items: [Item]
    var fills: [String: Int]

    /// 範囲の無い「その他」（塗られていない領域全体）。親が世界全体でない（限られた地域の）「その他」は含まない。
    private static func isUnpaintedOthers(_ row: GeoRowInput) -> Bool {
        // 親が世界全体（R:WORLD）の「その他」も、範囲が無いのと同じ（塗られていない領域全体）。
        row.kind == "OTHERS" && (row.parent == nil || row.parent == "R:WORLD")
    }

    /// 地域別（最新の有報）の応答と展開表から作る。塗れない行がある・塗る行が無いときは nil（地図は出さずグラフだけ）。

    static func make(response: BreakdownResponse, regions: GeoRegionsResponse) -> RegionMapModel? {
        let rows = GeoRowInput.rows(from: response)
        guard case .success(let geo) = GeoMapModel.build(rows: rows, expansion: GeoExpansion(regions)) else {
            return nil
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
}
