import Foundation

/// 前年の同じ系列とのつなぎ。
enum BreakdownLink: Equatable {
    /// 前年の `key` の行とつなぐ（connect / rename）。
    case connect(String)
    /// 組替。前年のどの行から来たかは API に無いので、つながない。
    case reorg
    /// 前年に対応する行が無い、または結べない。
    case none
}

struct BreakdownItemInput: Equatable {
    var key: String
    var label: String
    var value: Double
    var link: BreakdownLink
    /// 組替のうち、前年の複数の旧区分が統合されたと API が示したときの旧区分のキー。
    var mergedFrom: [String] = []
}

/// 前年の旧区分と今年の新区分の、ひとまとまりの再編（API の `reorgs[]`）。
/// 旧区分（`fromKeys`）と新区分（`toKeys`）をそれぞれ隣り合わせに積み、塊から塊へ 1 本の帯でつなぐ。
struct BreakdownReorgGroup: Equatable {
    var fromKeys: [String]
    var toKeys: [String]
    /// 旧と新の合計が近い部分集合に分けた組（API の `balanced`）。regroup でも、旧の行き先の大部分が分かる。
    var balanced = false
    /// 旧も新も複数（regroup）。移り先の対応が分からない。
    var isRegroup: Bool { fromKeys.count > 1 && toKeys.count > 1 }
}

/// 複数対複数の再編で分かっている、旧区分 → 新区分の移り先（API の `reorg_links[]`）。多対多。
struct BreakdownReorgLink: Equatable {
    var fromKey: String
    var toKey: String
}

/// 前の列の区分から今の列の区分へ引く帯（API の `reorg_flows[]`）。
struct BreakdownFlow: Equatable {
    enum Style: Equatable {
        /// 続き・改称・移り先・統合や分割の組・吸収。棒の高さで結ぶ。
        case solid
        /// 前年の値が組み替えられた区分の続き。同じ形で薄く描く。
        case restated
        /// 主な移り先の無い分割の枝。太さは金額を表さない。
        case split
    }

    var fromKey: String
    var toKey: String
    var style: Style
}

struct BreakdownColumnInput: Equatable {
    var label: String
    var items: [BreakdownItemInput]
    /// 前の列からこの列への再編。
    var groups: [BreakdownReorgGroup] = []
    /// 前の列の区分の移り先。
    var links: [BreakdownReorgLink] = []
    /// 前の列との間に引く帯。
    var flows: [BreakdownFlow] = []
    /// 前の列の区分のうち、この年の区分に移っていないもの（終了）。
    var endedKeys: [String] = []
    /// 前の列の区分のうち、主な移り先が無く分かれたもの。
    var splitKeys: [String] = []
    /// この年に区分の切り方を変えた（年ラベルの下に「切り方変更」を出す）。
    var basisChanged = false
    /// この年に区分の再編があった（年ラベルの下に小さく「再編」を出す）。1 本に集約した再編も含む。
    var reorged: Bool = false

    /// 地域別が無く、連結売上高だけの年。
    var isMissingYear: Bool { items.count == 1 && items.first?.key == missingRegionKey }
}

/// 棒の中に出す文字の元。
enum BreakdownMark: Equatable {
    case none
    /// 組替で前年と結べない（前年の行が組替の元かもしれないときの「前」側も含む）。
    case reorg
    case new
    case ended
    /// サーバーが終了と判定した区分（文字を出す）。
    case closed
    /// 主な移り先が無く分かれた区分。
    case split
    /// 売上が 0 の区分（棒は無く、表だけに残す）。
    case noSales
    /// 報告セグメントが無い年（連結合計 1 本）。
    case single
    /// 地域別が取れていない年（その年の売上高 1 本。灰色）。
    case missing
}

struct BreakdownBar: Equatable, Identifiable {
    var column: Int
    var key: String
    var label: String
    var value: Double
    var mark: BreakdownMark
    /// 系列の色番号。改名してもつながっていれば同じ。
    var colorIndex: Int
    /// 0...1 に正規化した座標（原点は左上、y は下向き）。
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var id: String { "\(column)|\(key)" }
}

/// 年と年の間の帯。座標は棒と同じ 0...1。左は前の列の棒の右端、右は次の列の棒の左端。
struct BreakdownRibbon: Equatable, Identifiable {
    var fromColumn: Int
    var fromKey: String
    var toKey: String
    /// 行き先の系列の色。
    var colorIndex: Int
    var style: BreakdownFlow.Style
    var leftX: Double
    var rightX: Double
    var leftTop: Double
    var leftBottom: Double
    var rightTop: Double
    var rightBottom: Double

    var id: String { "\(fromColumn)|\(fromKey)|\(toKey)" }
}

struct BreakdownSeries: Equatable, Identifiable {
    var id: String
    var label: String
    var colorIndex: Int
}

struct BreakdownLayout: Equatable {
    var columnLabels: [String]
    /// 各列の正の区分の合計（棒の高さ。マイナスの区分は含まない）。
    var columnTotals: [Double]
    /// 各列の棒の中心 x（0...1）。
    var columnCenters: [Double]
    var bars: [[BreakdownBar]]
    /// 凡例の並び（積み上げの下から上）。
    var series: [BreakdownSeries]
    /// 合計の文字を置くための上端の余白（0...1）。棒はこの下に収まる。
    var headroom: Double
    /// 各列で、前の列からの再編があったか。
    var columnReorged: [Bool] = []
    /// 各列で、区分の切り方を変えたか。
    var columnBasisChanged: [Bool] = []
    var ribbons: [BreakdownRibbon] = []
    /// 各列の区分合計（マイナスの区分を差し引いた値。折れ線と合計ラベルの値）。
    var columnNets: [Double] = []
    /// 0 の線の y（0...1、下向き）。マイナスの区分が無ければ 1（棒の下端）。
    var zeroY: Double = 1
    /// 縦軸の上端・下端の値（正の最大の積み上げ、マイナスの最大の積み下げ。下端は 0 以下）。
    var axisMax: Double = 0
    var axisMin: Double = 0
    /// 100% 積み上げ棒（縦軸は 0〜1 の構成比）。
    var isNormalized = false
    /// マイナスの区分がある（折れ線で区分合計を重ねる）。
    var hasNegative: Bool { axisMin < 0 }

    /// 値を 0...1 の y にする（0 が `zeroY`）。
    func y(forValue value: Double) -> Double {
        let span = axisMax - axisMin
        guard span > 0 else { return zeroY }
        return zeroY - value * (1 - StackedLayout.headroom) / span
    }
}

/// 報告セグメントが無い年（単一セグメント）の棒のキー。系列の色は付けない。
let singleSegmentKey = "single|total"
/// 地域別が無い年の、連結売上高 1 本の棒。
let missingRegionKey = "missing|total"
/// 系列の色も積み順も持たない棒。
private let neutralKeys: Set<String> = [singleSegmentKey, missingRegionKey]

/// どこか特定できない「その他」の名前。地図で塗らないのと同じく、グラフと表でも灰色にする。
/// 「その他（アジア）」のように範囲が分かる区分は色を付ける。
private let othersLabels: Set<String> = ["その他", "その他の地域", "その他地域", "その他の国", "その他の国・地域"]

enum StackedLayout {
    /// 「その他」の色番号。
    static let othersColorIndex = -2
    static let barWidthRatio = 0.6
    static let headroom = 0.12
    /// 系列の色の数（`BreakdownPalette` の色数と同じ）。1 列に最大 9 区分の会社がある。
    static let paletteSize = 12
    /// 分割の枝の太さ（0...1。金額を表さない）。
    static let splitRibbonHeight = 0.012
    /// 旧も新も複数の組で、旧区分の色をそろえる先（新区分の最大）が組の新区分の合計に占める割合の下限。
    static let regroupDominantShare = 0.75

    /// `normalized` は 100% 積み上げ棒（各列の正の区分の合計を同じ高さにそろえる）。縦軸は 0〜100%。
    /// マイナスの区分がある会社は合計が定まらないので、`normalized` でも通常の積み上げで描く。
    /// `range` は縦軸を少なくともこの範囲まで広げる（2 社の目盛りをそろえるとき）。
    static func make(
        columns: [BreakdownColumnInput], normalized requested: Bool = false,
        range: (min: Double, max: Double)? = nil
    ) -> BreakdownLayout {
        let n = columns.count
        guard n > 0 else {
            return BreakdownLayout(
                columnLabels: [], columnTotals: [], columnCenters: [], bars: [], series: [],
                headroom: headroom)
        }
        // 0 の区分は棒にしない（表には残す）。マイナスの区分は 0 から下向きに積む。
        let items = columns.map { $0.items.filter { $0.value != 0 } }

        // 1. 系列の同一性。connect でつながった行は同じ系列（名称変更でも色が変わらない）。
        var seriesIDs: [[String: String]] = []
        for (k, column) in items.enumerated() {
            var ids: [String: String] = [:]
            for item in column {
                if k > 0, case .connect(let from) = item.link, let prev = seriesIDs[k - 1][from] {
                    ids[item.key] = prev
                } else if k > 0, case .reorg = item.link,
                    seriesIDs.contains(where: { $0.values.contains(item.key) })
                {
                    // 再編で生まれた区分が、過去に別の流れで消えた区分と同じキーを再利用したとき（日立: 旧モビリティ →
                    // GEM → エナジー、のちに新モビリティ）、同じ系列にしない。同じ色の組に入って別の区分が同色になる。
                    ids[item.key] = "\(item.key)#\(k)"
                } else {
                    ids[item.key] = item.key
                }
            }
            seriesIDs.append(ids)
        }

        // 2. 積み上げ順。新しい年にある系列を大きい順に下から、消えた系列はその上に（最後に見えた年が新しい順）。
        struct Seen {
            var id: String
            var label: String
            var column: Int
            var value: Double
        }
        var lastSeen: [String: Seen] = [:]
        for (k, column) in items.enumerated() {
            for item in column {
                let id = seriesIDs[k][item.key] ?? item.key
                lastSeen[id] = Seen(id: id, label: item.label, column: k, value: item.value)
            }
        }
        // 再編でつながる系列（旧区分と新区分）は同じ血筋。血筋ごとに積み、年が変わっても位置を保つ。
        var parent: [String: String] = Dictionary(uniqueKeysWithValues: lastSeen.keys.map { ($0, $0) })
        func find(_ id: String) -> String {
            var root = id
            while let next = parent[root], next != root { root = next }
            return root
        }
        func union(_ a: String, _ b: String) {
            let (ra, rb) = (find(a), find(b))
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }
        for k in 1..<max(n, 1) {
            for group in columns[k].groups {
                let ids =
                    group.fromKeys.compactMap { seriesIDs[k - 1][$0] } + group.toKeys.compactMap { seriesIDs[k][$0] }
                for id in ids.dropFirst() { if let first = ids.first { union(first, id) } }
            }
        }
        var families: [String: [Seen]] = [:]
        for seen in lastSeen.values { families[find(seen.id), default: []].append(seen) }
        // 血筋の並び: 新しい年まで続く血筋を先に、同じなら最大の系列が大きい順。
        // 血筋の中は、新しい年にある系列を大きい順、旧区分は最後。
        func inOrder(_ a: Seen, _ b: Seen) -> Bool {
            if a.column != b.column { return a.column > b.column }
            if a.value != b.value { return a.value > b.value }
            return a.id < b.id
        }
        let sortedFamilies = families.map { (root: $0.key, members: $0.value.sorted(by: inOrder)) }
            .sorted { a, b in
                guard let x = a.members.first, let y = b.members.first else { return a.root < b.root }
                return inOrder(x, y)
            }
        let ordered = sortedFamilies.flatMap(\.members)
        // 積み上げの位置（下から）。色は後で、再編元を行き先の色に寄せる。
        var position: [String: Int] = [:]
        var palette = 0
        for seen in ordered {
            if neutralKeys.contains(seen.id) {
                position[seen.id] = -1
            } else {
                position[seen.id] = palette
                palette += 1
            }
        }
        // 再編元（旧区分）は、行き先（新区分）の色にそろえる（同じ色の組）。再編が続けば最新の色にそろう。
        // 旧と新の組は大きい順に対応づけ、旧が多いときは最後の新区分に寄せる。
        var colorParent: [String: String] = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0.id) })
        func colorRoot(_ id: String) -> String {
            var root = id
            while let next = colorParent[root], next != root { root = next }
            return root
        }
        for k in stride(from: n - 1, through: 1, by: -1) {
            for group in columns[k].groups where !group.isRegroup || group.balanced {
                func ids(_ keys: [String], _ column: Int) -> [String] {
                    keys.compactMap { key in
                        items[column].first { $0.key == key }.flatMap { seriesIDs[column][$0.key] }
                    }
                }
                func value(_ id: String, _ column: Int) -> Double {
                    items[column].first { (seriesIDs[column][$0.key] ?? $0.key) == id }?.value ?? 0
                }
                let from = ids(group.fromKeys, k - 1).sorted { value($0, k - 1) > value($1, k - 1) }
                let to = ids(group.toKeys, k).sorted { value($0, k) > value($1, k) }
                guard !to.isEmpty else { continue }
                // 旧も新も複数（regroup）は対応が決まらない。値で分けた組（balanced）で、新区分の 1 つが組の大部分
                // （75% 以上）を占めるときだけ、旧区分の全部をその色にそろえる（通信＋エネルギー→通信・エネルギー＋小さな金融）。
                if group.isRegroup {
                    let total = to.reduce(0.0) { $0 + value($1, k) }
                    guard total > 0, value(to[0], k) / total >= regroupDominantShare else { continue }
                    // 旧にも新にも同じ系列がある（日本ペイント: 日本）ときは、その系列は寄せない（寄せると大きい新区分と同色になる）。
                    for id in from where position[id] != -1 && !to.contains(id) {
                        let target = colorRoot(to[0])
                        let source = colorRoot(id)
                        if source != target { colorParent[source] = target }
                    }
                    continue
                }
                for (index, id) in from.enumerated() where position[id] != -1 {
                    let target = colorRoot(to[min(index, to.count - 1)])
                    let source = colorRoot(id)
                    if source != target { colorParent[source] = target }
                }
            }
        }
        // 移り先が分かる旧区分は、いちばん大きい移り先の色にそろえる。
        for k in stride(from: n - 1, through: 1, by: -1) {
            // 吸収された旧区分（行き先は帯だけが持つ）も、受け入れた区分の色にそろえる。
            let linked = Set(columns[k].links.map(\.fromKey))
            let current = Set(items[k].map(\.key))
            let absorbed = columns[k].flows.filter {
                $0.style == .solid && !linked.contains($0.fromKey) && !current.contains($0.fromKey)
            }.map { BreakdownReorgLink(fromKey: $0.fromKey, toKey: $0.toKey) }
            let linksByFrom = Dictionary(grouping: columns[k].links + absorbed, by: \.fromKey)
            for (fromKey, links) in linksByFrom.sorted(by: { $0.key < $1.key }) {
                guard let source = seriesIDs[k - 1][fromKey], position[source] != -1 else { continue }
                let targets = items[k].filter { item in links.contains { $0.toKey == item.key } }
                guard let largest = targets.max(by: { $0.value < $1.value }),
                    let target = seriesIDs[k][largest.key]
                else { continue }
                let (from, to) = (colorRoot(source), colorRoot(target))
                if from != to { colorParent[from] = to }
            }
        }
        // 最新の列（凡例）にある色の組。それ以外の組は、移り先の分からない区分の色が凡例と紛れないよう別の色にする。
        let latestRoots = Set(items[n - 1].map { colorRoot(seriesIDs[n - 1][$0.key] ?? $0.key) })
        // 色の組どうしが同じ列に並ぶときは別の色にする（系列が多い会社でパレットを一周して、同じ棒の中や凡例で色がかぶらないように）。
        var coexisting: [String: Set<String>] = [:]
        for k in 0..<n {
            let roots = Set(items[k].map { colorRoot(seriesIDs[k][$0.key] ?? $0.key) })
            for root in roots { coexisting[root, default: []].formUnion(roots.subtracting([root])) }
        }
        var rootColor: [String: Int] = [:]
        var colorUse = Array(repeating: 0, count: paletteSize)
        for seen in ordered where !neutralKeys.contains(seen.id) {
            let root = colorRoot(seen.id)
            guard rootColor[root] == nil else { continue }
            var others = coexisting[root] ?? []
            if !latestRoots.contains(root) { others.formUnion(latestRoots) }
            let taken = Set(others.compactMap { rootColor[$0] })
            // 空きがあれば最小の番号、無ければ（1 列に paletteSize より多いとき）使用が少ない色。
            let free = (0..<paletteSize).first { !taken.contains($0) }
                ?? (0..<paletteSize).min { colorUse[$0] < colorUse[$1] } ?? 0
            rootColor[root] = free
            colorUse[free] += 1
        }
        var colorIndex: [String: Int] = [:]
        for seen in ordered {
            colorIndex[seen.id] =
                neutralKeys.contains(seen.id)
                ? -1
                : othersLabels.contains(seen.label) ? othersColorIndex : (rootColor[colorRoot(seen.id)] ?? 0)
        }
        let series = ordered.map {
            BreakdownSeries(id: $0.id, label: $0.label, colorIndex: colorIndex[$0.id] ?? 0)
        }

        // 3. 列ごとの合計と縮尺。
        let totals = items.map { $0.filter { $0.value > 0 }.reduce(0) { $0 + $1.value } }
        let negatives = items.map { $0.filter { $0.value < 0 }.reduce(0) { $0 - $1.value } }
        let normalized = requested && !negatives.contains { $0 > 0 } && totals.contains { $0 > 0 }
        let nets = items.map { $0.reduce(0) { $0 + $1.value } }
        let maxTotal = max(totals.max() ?? 0, range?.max ?? 0)
        let maxNegative = max(negatives.max() ?? 0, -(range?.min ?? 0))
        let span = maxTotal + maxNegative
        let scale = span > 0 ? (1 - headroom) / span : 0
        /// 列ごとの縮尺。100% 棒は各列の合計が同じ高さになる。
        let scales = totals.map { normalized ? ($0 > 0 ? (1 - headroom) / $0 : 0) : scale }
        let zeroY = 1 - maxNegative * scale
        let barWidth = barWidthRatio / Double(n)
        let centers = (0..<n).map { (Double($0) + 0.5) / Double(n) }

        // 4. 印（再編・新規・終了）。
        // 再編の組に入る行は、塊の帯で示すので印を出さない。
        var groupedFrom: [Set<String>] = Array(repeating: [], count: n)
        var groupedTo: [Set<String>] = Array(repeating: [], count: n)
        for k in 1..<n {
            for group in columns[k].groups {
                groupedFrom[k - 1].formUnion(group.fromKeys)
                groupedTo[k].formUnion(group.toKeys)
            }
        }
        var marks: [[String: BreakdownMark]] = Array(repeating: [:], count: n)
        for k in 1..<n where !columns[k].isMissingYear && !columns[k - 1].isMissingYear {
            let hasReorg = items[k].contains { $0.link == .reorg && !groupedTo[k].contains($0.key) }
            var referenced = Set<String>()
            for item in items[k] {
                switch item.link {
                case .connect(let from) where seriesIDs[k - 1][from] != nil:
                    referenced.insert(from)
                case .reorg:
                    marks[k][item.key] = groupedTo[k].contains(item.key) ? BreakdownMark.none : .reorg
                default:
                    marks[k][item.key] = groupedTo[k].contains(item.key) ? BreakdownMark.none : .new
                }
            }
            for previous in items[k - 1] where !referenced.contains(previous.key) {
                if groupedFrom[k - 1].contains(previous.key) { continue }
                // 組替が出た年は、消えた行が組替の元かもしれない。「終了」と断定しない。
                marks[k - 1][previous.key] = hasReorg ? .reorg : .ended
            }
        }

        // サーバーの帯・終了・分割がある区分は、その結果を印にする。
        for k in 1..<n where !columns[k].isMissingYear && !columns[k - 1].isMissingYear {
            let column = columns[k]
            for flow in column.flows {
                if marks[k - 1][flow.fromKey] == .ended || marks[k - 1][flow.fromKey] == .reorg {
                    marks[k - 1][flow.fromKey] = BreakdownMark.none
                }
                if marks[k][flow.toKey] == .new || marks[k][flow.toKey] == .reorg {
                    marks[k][flow.toKey] = BreakdownMark.none
                }
            }
            for key in column.endedKeys { marks[k - 1][key] = .closed }
            for key in column.splitKeys { marks[k - 1][key] = .split }
        }

        // 5. 棒と、つなぎ。
        // 積み上げ順: 最新の列は大きい順に下から積む。古い列は、最新の序列に合わせる
        // （各行は「つながり先の位置」に積むので、当年で順位が逆転していてもよい）。
        // つながり先が無い行（終了）は上に積む。同じ位置に重なる行は大きい順。
        // 旧も新も複数の再編（regroup）は対応が分からないので隣り合わせにしない（垣根を超えた再編は関連付けない）。
        var stacked: [[BreakdownItemInput]] = Array(repeating: [], count: n)
        for k in stride(from: n - 1, through: 0, by: -1) {
            let bySize = items[k].sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            var slot: [String: Double] = [:]
            for (rank, item) in bySize.enumerated() {
                // 位置の差が付くよう、つながり先の位置を整数、同じ先の中の大きい順を小数で足す。
                let own = Double(rank) / 1000
                // 地域別が無い年は飛ばして、その次の年の並びに合わせる。
                guard let after = (k + 1..<n).first(where: { !columns[$0].isMissingYear }) else {
                    slot[item.key] = Double(rank)
                    continue
                }
                let next = stacked[after]
                var targets: [Int] = []
                for (index, candidate) in next.enumerated() {
                    if case .connect(let from) = candidate.link, from == item.key { targets.append(index) }
                }
                // 移り先が分かる年は、その組だけに位置を合わせる。分からない行は組の全部には寄せない。
                let links = columns[after].links
                for (index, candidate) in next.enumerated()
                where links.contains(where: { $0.fromKey == item.key && $0.toKey == candidate.key }) {
                    targets.append(index)
                }
                for group in columns[after].groups
                where group.fromKeys.contains(item.key) && !(group.isRegroup && !group.balanced && !links.isEmpty) {
                    // 移り先が分かっている行は、金額で分けた組の相手には寄せない。
                    guard !links.contains(where: { $0.fromKey == item.key }) else { continue }
                    for (index, candidate) in next.enumerated() where group.toKeys.contains(candidate.key) {
                        targets.append(index)
                    }
                }
                let flows = columns[after].flows.filter { $0.fromKey == item.key }
                if targets.isEmpty {
                    for (index, candidate) in next.enumerated() where flows.contains(where: { $0.toKey == candidate.key }) {
                        targets.append(index)
                    }
                }
                // 分かれた区分は、行き先の並びの中ほどに積む（枝の交差を減らす）。
                let branches = next.indices.filter { index in
                    flows.contains { $0.style == .split && $0.toKey == next[index].key }
                }
                if !branches.isEmpty {
                    slot[item.key] = Double(branches.reduce(0, +)) / Double(branches.count) + own
                    continue
                }
                // 前年と結べない（break）行も、同じキーの行が次の列にあれば、その位置に積む。
                if targets.isEmpty, let same = next.firstIndex(where: { $0.key == item.key }) { targets.append(same) }
                slot[item.key] = targets.min().map { Double($0) + own } ?? Double(next.count) + own
            }
            var sorted = items[k].sorted { (slot[$0.key] ?? 0, $0.key) < (slot[$1.key] ?? 0, $1.key) }
            // 旧 1・新 n（split）、旧 n・新 1（merge）などの組は、旧区分どうし・新区分どうしを隣り合わせに積む。
            var clusters = columns[k].groups.filter { !$0.isRegroup }.map(\.toKeys)
            if k + 1 < n { clusters += columns[k + 1].groups.filter { !$0.isRegroup }.map(\.fromKeys) }
            sorted = clustered(sorted, clusters: clusters)
            stacked[k] = sorted
        }
        var bars: [[BreakdownBar]] = []
        for k in 0..<n {
            var cumulative = 0.0
            var cumulativeNegative = 0.0
            var column: [BreakdownBar] = []
            let sorted = stacked[k]
            for item in sorted {
                let height = abs(item.value) * scales[k]
                let top: Double
                if item.value > 0 {
                    cumulative += height
                    top = zeroY - cumulative
                } else {
                    top = zeroY + cumulativeNegative
                    cumulativeNegative += height
                }
                column.append(
                    BreakdownBar(
                        column: k, key: item.key, label: item.label, value: item.value,
                        mark: item.key == singleSegmentKey
                            ? .single : (item.key == missingRegionKey ? .missing : (marks[k][item.key] ?? .none)),
                        colorIndex: colorIndex[seriesIDs[k][item.key] ?? item.key] ?? 0,
                        x: centers[k] - barWidth / 2, y: top,
                        width: barWidth, height: height))
            }
            bars.append(column)
        }

        // 帯はサーバーが引いてよいと返した組（`flows`）だけ。位置は積み上げ順でもそろえる
        // （対応が決まる組は隣り合わせに積み、regroup は関連付けない）。

        return BreakdownLayout(
            columnLabels: columns.map(\.label), columnTotals: totals, columnCenters: centers,
            bars: bars, series: series, headroom: headroom,
            columnReorged: columns.map(\.reorged), columnBasisChanged: columns.map(\.basisChanged),
            ribbons: ribbons(columns: columns, bars: bars), columnNets: nets, zeroY: zeroY,
            axisMax: normalized ? 1 : maxTotal, axisMin: normalized || maxNegative == 0 ? 0 : -maxNegative, isNormalized: normalized)
    }

    /// 隣り合う列の帯。1 本だけなら棒の高さ全体で結ぶ。同じ棒から出る（入る）帯が複数あれば、相手の棒の値の
    /// 比で端を上下に分ける（相手の位置の順）。分割の枝は、棒の中央どうしを同じ太さで結ぶ。
    private static func ribbons(columns: [BreakdownColumnInput], bars: [[BreakdownBar]]) -> [BreakdownRibbon] {
        var result: [BreakdownRibbon] = []
        for k in 1..<max(columns.count, 1) {
            // 帯は正の棒どうしだけ（マイナスの棒は 0 から下向きで、高さで結べない）。
            let left = Dictionary(bars[k - 1].filter { $0.value > 0 }.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let right = Dictionary(bars[k].filter { $0.value > 0 }.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let flows = columns[k].flows.filter { left[$0.fromKey] != nil && right[$0.toKey] != nil }
            let full = flows.filter { $0.style != .split }
            /// `bar` の端のうち、`other` との帯が使う範囲（上、下）。
            func span(_ bar: BreakdownBar, others: [BreakdownBar], other: BreakdownBar) -> (Double, Double) {
                let ordered = others.sorted { ($0.y, $0.key) < ($1.y, $1.key) }
                let total = ordered.reduce(0) { $0 + $1.value }
                var top = bar.y
                for candidate in ordered {
                    let height = total > 0 ? bar.height * candidate.value / total : 0
                    if candidate.key == other.key { return (top, top + height) }
                    top += height
                }
                return (bar.y, bar.y + bar.height)
            }
            for flow in flows {
                guard let from = left[flow.fromKey], let to = right[flow.toKey] else { continue }
                let start: (Double, Double)
                let end: (Double, Double)
                if flow.style == .split {
                    func middle(_ bar: BreakdownBar) -> (Double, Double) {
                        let center = bar.y + bar.height / 2
                        return (center - splitRibbonHeight / 2, center + splitRibbonHeight / 2)
                    }
                    start = middle(from)
                    end = middle(to)
                } else {
                    start = span(
                        from, others: full.filter { $0.fromKey == flow.fromKey }.compactMap { right[$0.toKey] },
                        other: to)
                    end = span(
                        to, others: full.filter { $0.toKey == flow.toKey }.compactMap { left[$0.fromKey] },
                        other: from)
                }
                result.append(
                    BreakdownRibbon(
                        fromColumn: k - 1, fromKey: flow.fromKey, toKey: flow.toKey, colorIndex: to.colorIndex,
                        style: flow.style, leftX: from.x + from.width, rightX: to.x,
                        leftTop: start.0, leftBottom: start.1, rightTop: end.0, rightBottom: end.1))
            }
        }
        return result
    }

    /// `clusters` の各組を、先頭の行の位置に寄せて連続させる。
    private static func clustered(_ items: [BreakdownItemInput], clusters: [[String]]) -> [BreakdownItemInput] {
        var result = items
        for cluster in clusters {
            let keys = Set(cluster)
            guard let first = result.firstIndex(where: { keys.contains($0.key) }) else { continue }
            let members = result.filter { keys.contains($0.key) }
            guard members.count > 1 else { continue }
            result.removeAll { keys.contains($0.key) }
            result.insert(contentsOf: members, at: min(first, result.count))
        }
        return result
    }
}
