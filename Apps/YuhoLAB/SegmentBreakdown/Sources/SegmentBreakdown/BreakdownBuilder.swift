import Foundation

/// 公開 JSON → 積み上げの入力と、最新期の表。
enum BreakdownBuilder {
    /// 長い語から取り除く（「南アフリカ」を「アフリカ」より先に）。
    private static let regionalWords = [
        "アメリカ", "米国", "北米", "中南米", "南米", "米州", "欧米", "欧州", "ヨーロッパ", "東南アジア", "アジア",
        "中国", "日本", "国内", "海外", "オセアニア", "豪州", "オーストラリア", "中東", "アフリカ", "インドネシア",
        "インド", "タイ", "韓国", "台湾", "ベトナム", "マレーシア", "フィリピン", "シンガポール", "ドイツ", "英国",
        "フランス", "カナダ", "ブラジル", "メキシコ", "仏国", "独国", "伊国", "アセアン", "ASEAN", "EMEA", "UAE",
        "中華圏", "大洋州", "北東アジア", "東アジア", "南アジア", "西アジア", "中央アジア", "太平洋", "南アフリカ",
        "アラブ首長国連邦", "サウジアラビア", "イスラエル", "トルコ", "ロシア", "イタリア", "スペイン", "オランダ",
        "スイス", "ベルギー", "スウェーデン", "ポーランド", "チェコ", "ハンガリー", "アイルランド", "香港", "パキスタン",
        "バングラデシュ", "スリランカ", "カンボジア", "ミャンマー", "ニュージーランド", "アルゼンチン", "チリ",
        "コロンビア", "ペルー", "エジプト", "本邦", "外国", "国外", "在外", "その他", "地域", "事業", "セグメント",
        "ミクロネシア", "イーストアジア", "グローバルサウス", "EU", "非継続事業への振替",
        "の", "日", "米", "欧", "中", "韓", "台",
        "・", "･", "、", "，", ",", "/", "／", "＆", "&", "（", "）", "(", ")", " ", "\u{3000}", "他",
    ].sorted { $0.count > $1.count }

    /// 区分名が国・地域・「その他」だけでできている（地域別セグメント）。事業名を含めば false。
    /// 区分の `segment_basis` は辞書に無い国（タイなど）を事業型と判定することがあるので、名前でも見る。
    static func isRegionalLabel(_ label: String) -> Bool {
        var rest = label
        for word in regionalWords { rest = rest.replacingOccurrences(of: word, with: "") }
        return rest.isEmpty
    }

    /// `waterfall/segment` の複数年（新しい年が先頭）を、古い順の列にする。
    /// `columnLabel` は年の見出し（例: FY2026）。
    static func segmentColumns(
        _ response: SegmentWaterfallResponse,
        columnLabel: (SegmentWaterfallResponse.Year) -> String
    ) -> [BreakdownColumnInput] {
        response.years.reversed().enumerated().map { index, year in
            let items = year.segments.compactMap { segment -> BreakdownItemInput? in
                guard let value = segment.value else { return nil }
                let key = segment.segmentKey ?? segment.label
                // 積み上げ棒は `line_cut` に関係なく、prior の判定だけでつなぐ（切るのは折れ線の都合）。
                let link: BreakdownLink = index == 0 ? .none : link(for: segment.prior)
                return BreakdownItemInput(
                    key: key, label: segment.label, value: value, link: link,
                    mergedFrom: index == 0 ? [] : mergedFrom(key: key, link: link, year: year))
            }
            // 報告セグメントが無い年は、連結合計 1 本の「単一セグメント」の棒にする（前年とはつながない）。
            if items.isEmpty, let total = year.consolidated?.value, total > 0 {
                return BreakdownColumnInput(
                    label: columnLabel(year),
                    items: [
                        BreakdownItemInput(
                            key: singleSegmentKey, label: "単一セグメント", value: total, link: .none)
                    ])
            }
            // 前年と結べない行があり、API が線を切る年も「再編」。
            let reorged =
                index > 0
                && (!(year.reorgs ?? []).isEmpty || items.contains { $0.link == .reorg }
                    || (year.lineCut == true && items.contains { $0.link == .none }))
            return BreakdownColumnInput(
                label: columnLabel(year), items: items, groups: index == 0 ? [] : groups(year),
                links: index == 0 ? [] : links(year),
                flows: index == 0 ? [] : flows(year),
                endedKeys: index == 0 ? [] : (year.reorgEnds ?? []).compactMap(\.from),
                splitKeys: index == 0 ? [] : (year.reorgSplits ?? []).compactMap(\.from),
                basisChanged: index > 0 && year.reorgBasisChanged == true, reorged: reorged)
        }
    }

    /// API の `reorg_flows[]`。知らない種類は引かない。
    private static func flows(_ year: SegmentWaterfallResponse.Year) -> [BreakdownFlow] {
        (year.reorgFlows ?? []).compactMap { flow in
            guard let from = flow.from, let to = flow.to else { return nil }
            let style: BreakdownFlow.Style
            switch flow.kind {
            case "continue", "rename", "successor", "group", "absorbed": style = .solid
            case "restated": style = .restated
            case "split": style = .split
            default: return nil
            }
            return BreakdownFlow(fromKey: from, toKey: to, style: style)
        }
    }

    /// API の `reorgs[]`（merge / split / replace / regroup）を、旧区分と新区分のキーの組にする。
    private static func groups(_ year: SegmentWaterfallResponse.Year) -> [BreakdownReorgGroup] {
        (year.reorgs ?? []).compactMap { reorg in
            let from = (reorg.from ?? []).compactMap(\.segmentKey)
            let to = (reorg.to ?? []).compactMap(\.segmentKey)
            guard !from.isEmpty, !to.isEmpty else { return nil }
            return BreakdownReorgGroup(fromKeys: from, toKeys: to, balanced: reorg.balanced == true)
        }
    }

    /// API の `reorg_links[]`（複数対複数の再編で、どの旧区分がどの新区分へ移ったか）。
    private static func links(_ year: SegmentWaterfallResponse.Year) -> [BreakdownReorgLink] {
        let all = year.reorgLinks ?? []
        // 位置と色は主な移り先で決める。名称か同じキーで決まった旧区分は、Jev の組（一部の移動）には寄せない。
        let primary = Set(all.filter { $0.basis != "jev" }.compactMap(\.from))
        return all.compactMap { link in
            guard let from = link.from, let to = link.to, link.basis != "jev" || !primary.contains(from)
            else { return nil }
            return BreakdownReorgLink(fromKey: from, toKey: to)
        }
    }

    /// API が merge（旧 2 以上・新 1）と示した組のうち、この行が新区分側にあるときの旧区分のキー。
    private static func mergedFrom(
        key: String, link: BreakdownLink, year: SegmentWaterfallResponse.Year
    ) -> [String] {
        guard link == .reorg else { return [] }
        for reorg in year.reorgs ?? [] where reorg.kind == "merge" {
            guard reorg.to?.contains(where: { $0.segmentKey == key }) == true else { continue }
            let keys = (reorg.from ?? []).compactMap(\.segmentKey)
            if keys.count >= 2 { return keys }
        }
        return []
    }

    private static func link(for prior: SegmentWaterfallResponse.Prior?) -> BreakdownLink {
        guard let prior else { return .none }
        switch prior.decision {
        case "connect", "rename":
            if let key = prior.segmentKey { return .connect(key) }
            return .none
        case "reorg":
            return .reorg
        default:
            return .none
        }
    }

    /// 再編で複数の旧区分が 1 つの新区分に統合されたとき、過去の年の旧区分を 1 本に合算する。
    /// 統合元は、API が merge と示したときはそのキー。示さないとき（古いサーバー）は
    /// 「その年の組替の行が 1 つ」かつ「前年に、どの行ともつながっていない行が 2 つ以上ある」なら、それらを統合元とみなす。
    /// さらに前の年も、統合元につながる系列が複数あれば同じ要領でまとめる（他の行が使っている系列は触らない）。
    /// 1 つの旧区分が分割された場合は、行き先が分からないので何もしない。
    static func collapsingReorgs(_ columns: [BreakdownColumnInput]) -> [BreakdownColumnInput] {
        var cols = columns
        guard cols.count > 1 else { return cols }
        for k in stride(from: cols.count - 1, through: 1, by: -1) {
            let reorgItems = cols[k].items.filter { $0.link == .reorg }
            let previousKeys = Set(cols[k - 1].items.map(\.key))
            let referenced = Set(cols[k].items.compactMap { connectSource($0.link) })
            let currentKeys = Set(cols[k].items.map(\.key))
            for target in reorgItems {
                var sources = Set(target.mergedFrom).intersection(previousKeys)
                if sources.isEmpty, reorgItems.count == 1 {
                    sources = previousKeys.subtracting(referenced)
                }
                guard sources.count >= 2 else { continue }
                // 旧区分のどれかが同じキーで新しい年にも残る（切り直しで増えた新区分に旧区分の大半が移ったのではなく、
                // その区分がそのまま続いている）ときは、新区分に合算しない。トリプルアイズでは AI ソリューション（旧の 98%）が
                // 続いているのに、新設の GPU サーバーの色・名前にまとめられていた。
                guard sources.isDisjoint(with: currentKeys) else { continue }
                collapse(&cols, sources: sources, into: target, at: k)
                // 1 つに集約した組は、帯の組としては出さない。
                cols[k].groups.removeAll { $0.toKeys == [target.key] }
            }
        }
        return cols
    }

    /// `column - 1` の `sources` を 1 行にし、`target`（`column` の行）からつなぐ。前の年も辿る。
    private static func collapse(
        _ cols: inout [BreakdownColumnInput], sources: Set<String>, into target: BreakdownItemInput, at column: Int
    ) {
        var group = sources
        var level = column - 1
        var label = target.label
        var upperKey = target.key
        var upperLevel = column
        while true {
            let members = cols[level].items.filter { group.contains($0.key) }
            guard !members.isEmpty else { return }
            let mergedKey = "merged|\(level)|\(target.key)"
            var link: BreakdownLink = .none
            var continues = false
            if level > 0 {
                let previousKeys = Set(cols[level - 1].items.map(\.key))
                let predecessors = Set(members.compactMap { connectSource($0.link) }).intersection(previousKeys)
                // 同じ前年の行を、統合元以外が使っていなければまとめて辿れる。
                let usedElsewhere = cols[level].items.contains { item in
                    guard !group.contains(item.key), let from = connectSource(item.link) else { return false }
                    return predecessors.contains(from)
                }
                if predecessors.count > 1, !usedElsewhere {
                    link = .connect("merged|\(level - 1)|\(target.key)")
                    continues = true
                } else if predecessors.count == 1, let only = predecessors.first {
                    link = .connect(only)
                }
                if continues { group = predecessors }
            }
            let merged = BreakdownItemInput(
                key: mergedKey, label: label, value: members.reduce(0) { $0 + $1.value }, link: link)
            let memberKeys = Set(members.map(\.key))
            cols[level].items.removeAll { memberKeys.contains($0.key) }
            cols[level].items.append(merged)
            remapFlows(&cols, at: level, from: memberKeys, to: mergedKey)
            // 1 つ新しい列の行から、できた行へつなぎ直す。
            for index in cols[upperLevel].items.indices where cols[upperLevel].items[index].key == upperKey {
                cols[upperLevel].items[index].link = .connect(mergedKey)
            }
            guard continues else { return }
            label = members.max(by: { $0.value < $1.value })?.label ?? label
            upperKey = mergedKey
            upperLevel = level
            level -= 1
        }
    }

    /// 1 本にまとめた行の帯は、まとめた行のキーに付け替える（同じ組になった帯は 1 本）。
    private static func remapFlows(
        _ cols: inout [BreakdownColumnInput], at level: Int, from keys: Set<String>, to merged: String
    ) {
        func unique(_ flows: [BreakdownFlow]) -> [BreakdownFlow] {
            var seen: Set<String> = []
            return flows.filter { seen.insert($0.fromKey + "\u{1F}" + $0.toKey).inserted }
        }
        cols[level].flows = unique(
            cols[level].flows.map { flow in
                var flow = flow
                if keys.contains(flow.toKey) { flow.toKey = merged }
                return flow
            })
        guard level + 1 < cols.count else { return }
        cols[level + 1].flows = unique(
            cols[level + 1].flows.map { flow in
                var flow = flow
                if keys.contains(flow.fromKey) { flow.fromKey = merged }
                return flow
            })
        // まとめた行に含まれる終了・分割は、まとめた行の印にはしない。
        cols[level + 1].endedKeys.removeAll { keys.contains($0) }
        cols[level + 1].splitKeys.removeAll { keys.contains($0) }
    }

    private static func connectSource(_ link: BreakdownLink) -> String? {
        if case .connect(let from) = link { return from }
        return nil
    }

    /// 正規化コード（API の `region`）の表示名。
    private static let regionNames: [String: String] = [
        "japan": "日本", "north_america": "北米", "united_states": "米国", "americas": "米州",
        "latin_america": "中南米", "europe": "欧州", "asia": "アジア", "china": "中国", "oceania": "オセアニア",
        "middle_east": "中東", "africa": "アフリカ", "overseas": "海外", "other": "その他",
    ]

    /// 地域別売上の年次推移（API の `waterfall/geography`、新しい年が先頭）を、古い順の列にする。
    /// 同じ `comparable_group` の年どうしは、塊の共通のキー（`comparable_regions`）でつなぐ。
    /// 塊が変わる年はその年に `reorged` を立てる（年ラベルの下に「再編」）。塊が変わっても、
    /// 同じキーで構成する地域（`members`）まで同じ行は前年とつなぐ（日本などは再編の影響を受けない）。
    static func geographyColumns(
        _ response: GeographyWaterfallResponse,
        columnLabel: (GeographyWaterfallResponse.Year) -> String
    ) -> [BreakdownColumnInput] {
        // 全年が報告セグメントを読み替えた年なら、地理タグのつなぎ（`geo_links`）で組む。
        if !response.years.isEmpty,
            response.years.allSatisfy({ $0.source == "segment" && !($0.segmentRows ?? []).isEmpty })
        {
            return geoLinkColumns(response, columnLabel: columnLabel)
        }
        var columns: [BreakdownColumnInput] = []
        var previousGroup: Int?
        var previousMembers: [String: [String]?] = [:]
        // 地域別が無い年は、連結売上高の 1 本を決算期末の順に挟む（古い順）。
        var missing = (response.missingYears ?? [])
            .compactMap { year -> (fyEnd: String, sales: Double)? in
                guard let fyEnd = year.fyEnd, let sales = year.sales, sales > 0 else { return nil }
                return (fyEnd, sales)
            }
            .sorted { $0.fyEnd < $1.fyEnd }
        func appendMissing(before fyEnd: String?) {
            while let next = missing.first, fyEnd.map({ next.fyEnd < $0 }) ?? true {
                missing.removeFirst()
                let stub = GeographyWaterfallResponse.Year(fyEnd: next.fyEnd)
                columns.append(
                    BreakdownColumnInput(
                        label: columnLabel(stub),
                        items: [
                            BreakdownItemInput(
                                key: missingRegionKey, label: "地域別なし", value: next.sales, link: .none)
                        ]))
            }
        }
        for year in response.years.reversed() {
            appendMissing(before: year.fyEnd)
            let blocks = year.comparableRegions ?? []
            guard !blocks.isEmpty else { continue }
            let group = year.comparableGroup
            let sameGroup = previousGroup != nil && previousGroup == group
            var members: [String: [String]?] = [:]
            let items = blocks.compactMap { block -> BreakdownItemInput? in
                guard let value = block.value else { return nil }
                let blockMembers = block.members?.sorted()
                members[block.region] = blockMembers
                let link: BreakdownLink
                if let before = previousMembers[block.region], sameGroup || (blockMembers != nil && before == blockMembers) {
                    link = .connect(block.region)
                } else {
                    link = .none
                }
                return BreakdownItemInput(
                    key: block.region, label: regionLabel(block, in: year), value: value, link: link)
            }
            guard !items.isEmpty else { continue }
            // 抜けた年をはさむと塊の番号は必ず変わるので、区分が違うときだけ「再編」にする。
            let afterGap = columns.last?.isMissingYear == true
            let reorged =
                previousGroup != nil && !sameGroup
                && !(afterGap && Set(previousMembers.keys) == Set(members.keys))
            columns.append(
                BreakdownColumnInput(
                    label: columnLabel(year), items: items, flows: connectedFlows(items), reorged: reorged))
            previousGroup = group
            previousMembers = members
        }
        appendMissing(before: nil)
        return columns
    }

    /// 報告セグメントが地域別の会社。各年の元の行を積み、帯は地理タグのつなぎ（`geo_links`）で引く。
    /// 1 対 1 の組は実線、枝分かれ・まとまり（1 対 n・n 対 1）は枝の帯（太さは金額を表さない）にする。
    /// 前の年とつなぐ組が無い年は、つなぎなし（帯なし）。名前の一致では結ばない。
    static func geoLinkColumns(
        _ response: GeographyWaterfallResponse,
        columnLabel: (GeographyWaterfallResponse.Year) -> String
    ) -> [BreakdownColumnInput] {
        var columns: [BreakdownColumnInput] = []
        var previousYear: GeographyWaterfallResponse.Year?
        for year in response.years.reversed() {
            defer { previousYear = year }
            let rows = (year.segmentRows ?? []).filter { ($0.value ?? 0) > 0 }
            guard !rows.isEmpty else { continue }
            let hasPrevious = !columns.isEmpty
            var links = hasPrevious ? (year.geoLinks ?? []) : []
            // 既存の帯データ（地域コードで正規化した `regions` と、同じ塊 `comparable_group`）も使う。
            // 地理タグでつながらなかった組のうち、同じ塊で同じ地域コードの行どうしを足す。
            if hasPrevious, let previousYear, year.comparableGroup != nil,
                year.comparableGroup == previousYear.comparableGroup
            {
                let newCodes = Dictionary(
                    (year.regions ?? []).compactMap { r in r.region.map { (r.label, $0) } },
                    uniquingKeysWith: { first, _ in first })
                let oldCodes = Dictionary(
                    (previousYear.regions ?? []).compactMap { r in r.region.map { (r.label, $0) } },
                    uniquingKeysWith: { first, _ in first })
                let linkedNew = Set(links.map(\.to))
                for (newLabel, code) in newCodes where !linkedNew.contains(newLabel) {
                    for (oldLabel, oldCode) in oldCodes where oldCode == code {
                        links.append(.init(from: oldLabel, to: newLabel, kind: "same"))
                    }
                }
            }
            let previousLabels = Set(columns.last?.items.map(\.key) ?? [])
            let currentLabels = Set(rows.map(\.label))
            let valid = links.filter { previousLabels.contains($0.from) && currentLabels.contains($0.to) }
            func outgoing(_ from: String) -> Int { valid.filter { $0.from == from }.count }
            func incoming(_ to: String) -> Int { valid.filter { $0.to == to }.count }
            let items = rows.map { row -> BreakdownItemInput in
                // 実線でつなぐのは 1 対 1 の組。最も近い（同じ集合を優先）元の行を 1 つ選ぶ。
                let sources = valid.filter { $0.to == row.label }
                let main = sources.first { $0.kind == "same" } ?? sources.first
                let link: BreakdownLink = main.map { .connect($0.from) } ?? .none
                return BreakdownItemInput(key: row.label, label: row.label, value: row.value ?? 0, link: link)
            }
            let flows = valid.map { link in
                BreakdownFlow(
                    fromKey: link.from, toKey: link.to,
                    style: outgoing(link.from) == 1 && incoming(link.to) == 1 ? .solid : .split)
            }
            columns.append(BreakdownColumnInput(label: columnLabel(year), items: items, flows: flows))
        }
        return columns
    }

    /// 開示のままの名前（その年に同じコードの行があるとき）、無ければコードの表示名。
    private static func regionLabel(
        _ block: GeographyWaterfallResponse.Block, in year: GeographyWaterfallResponse.Year
    ) -> String {
        if let disclosed = year.regions?.first(where: { $0.region == block.region }) { return disclosed.label }
        let names = block.region.split(separator: "+").map { regionNames[String($0)] ?? String($0) }
        return names.joined(separator: "・").replacingOccurrences(of: "raw:", with: "")
    }

    /// 開示ごとに表記が揺れる地域名（例: 三井住友トラスト 25/03 は「米国」、前後の年は「米州」）。
    private static let regionAliasGroups: [Set<String>] = [["米州", "米国", "アメリカ", "米大陸", "南北アメリカ"]]

    /// 前年に同じ名前が無いとき、同じ表記ゆれの組の名前がちょうど 1 つ前年にあり、今年の他の行にその組の名前が無ければ、その名前を返す。
    private static func regionAlias(of label: String, previous: Set<String>, current: Set<String>) -> String? {
        guard let group = regionAliasGroups.first(where: { $0.contains(label) }) else { return nil }
        guard current.intersection(group).count == 1 else { return nil }
        let candidates = previous.intersection(group)
        return candidates.count == 1 ? candidates.first : nil
    }

    /// 地域別売上。行ラベルが前年と同じときだけつなぐ（API に地域のつなぎ判定は無い）。
    static func geographyColumn(
        label: String, previousLabels: Set<String>?, response: BreakdownResponse
    ) -> BreakdownColumnInput {
        let rows = (response.breakdown?.rows ?? []).filter { ($0.rowKind ?? "segment") == "segment" }
        let currentLabels = Set(rows.map(\.label))
        let items = rows.compactMap { row -> BreakdownItemInput? in
            guard let amount = row.amount else { return nil }
            let link: BreakdownLink
            if let previousLabels {
                if previousLabels.contains(row.label) {
                    link = .connect(row.label)
                } else if let alias = regionAlias(of: row.label, previous: previousLabels, current: currentLabels) {
                    link = .connect(alias)
                } else {
                    link = .none
                }
            } else {
                link = .none
            }
            return BreakdownItemInput(key: row.label, label: row.label, value: amount, link: link)
        }
        return BreakdownColumnInput(label: label, items: items, flows: connectedFlows(items))
    }

    /// 報告セグメントが地域の会社の、最新年度 1 列。行の外部売上を地域別売上として積む。
    static func segmentRowsColumn(label: String, rows: [BreakdownResponse.Row]) -> BreakdownColumnInput {
        let items = rows.compactMap { row -> BreakdownItemInput? in
            guard let value = row.externalSales?.value else { return nil }
            return BreakdownItemInput(key: row.segmentKey ?? row.label, label: row.label, value: value, link: .none)
        }
        return BreakdownColumnInput(label: label, items: items)
    }

    /// 前年とつないだ地域（同じ塊キー・同じ名前）に帯を引く。地域のつなぎは `link` が決めている。
    /// 前の列に相手の棒が無ければ、描画側が引かない。
    private static func connectedFlows(_ items: [BreakdownItemInput]) -> [BreakdownFlow] {
        items.compactMap { item in
            guard let from = connectSource(item.link) else { return nil }
            return BreakdownFlow(fromKey: from, toKey: item.key, style: .solid)
        }
    }
}

/// セグメントの表の 1 行（最新期）。
struct SegmentSummaryRow: Equatable, Identifiable {
    var key: String
    var label: String
    var colorIndex: Int
    var value: Double
    /// 前年比（倍率 - 1）。前年と結べない行は nil。
    var yoy: Double?
    var profit: Double?
    /// 利益 ÷ 外部売上。
    var margin: Double?
    /// 組替などで前年と比べられない。
    var mark: BreakdownMark

    var id: String { key }
}

/// 1 年分の内訳の表の 1 行（棒をタップして選んだ年）。
struct BreakdownColumnRow: Equatable, Identifiable {
    var key: String
    var label: String
    var colorIndex: Int
    var value: Double
    /// その年の正の区分の合計に対する構成比（0...1）。マイナスの区分と、合計が 0 以下の年は nil。
    var share: Double?
    var mark: BreakdownMark

    var id: String { key }
}

struct ShareSummaryRow: Equatable, Identifiable {
    var key: String
    var label: String
    var colorIndex: Int
    /// 構成比（0...1）。
    var share: Double
    /// 前年との構成比の差（ポイント）。前年に同じ区分が無いときは nil。
    var deltaPoints: Double?

    var id: String { key }
}

enum BreakdownSummary {
    /// 最新期の行。大きい順。`profitByKey` は最新期のセグメント利益（`breakdown?axis=segment`）。
    static func segmentRows(
        columns: [BreakdownColumnInput], layout: BreakdownLayout, profitByKey: [String: Double]
    ) -> [SegmentSummaryRow] {
        guard let last = columns.last, let bars = layout.bars.last else { return [] }
        let previous = columns.count > 1 ? columns[columns.count - 2] : nil
        let items = Dictionary(last.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let rows: [SegmentSummaryRow] = bars.compactMap { bar in
            guard let item = items[bar.key] else { return nil }
            var yoy: Double?
            if case .connect(let from) = item.link,
                let source = previous?.items.first(where: { $0.key == from }), source.value > 0
            {
                yoy = item.value / source.value - 1
            }
            let profit = profitByKey[bar.key]
            return SegmentSummaryRow(
                key: bar.key, label: bar.label, colorIndex: bar.colorIndex, value: item.value, yoy: yoy,
                profit: profit, margin: item.value > 0 ? profit.map { $0 / item.value } : nil, mark: bar.mark)
        }
        // 売上が 0 の区分（ソフトバンクグループの持株会社投資事業など）は棒が無くても表に残す（利益は出る）。
        let shown = Set(rows.map(\.key))
        let empty = last.items.filter { $0.value == 0 && !shown.contains($0.key) }.map { item in
            SegmentSummaryRow(
                key: item.key, label: item.label, colorIndex: -1, value: 0, yoy: nil,
                profit: profitByKey[item.key], margin: nil, mark: .noSales)
        }
        return rows + empty
    }

    /// `index` の年の行。並びは最新期の表（`segmentRows`）と同じく棒の順。
    /// 売上が 0 の区分は棒が無くても末尾に残す（利益は出るため）。範囲外の年は空。
    static func columnRows(
        columns: [BreakdownColumnInput], layout: BreakdownLayout, index: Int
    ) -> [BreakdownColumnRow] {
        guard columns.indices.contains(index), layout.bars.indices.contains(index) else { return [] }
        let column = columns[index]
        let total = column.items.filter { $0.value > 0 }.reduce(0) { $0 + $1.value }
        let items = Dictionary(column.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let rows: [BreakdownColumnRow] = layout.bars[index].compactMap { bar in
            guard let item = items[bar.key] else { return nil }
            return BreakdownColumnRow(
                key: bar.key, label: bar.label, colorIndex: bar.colorIndex, value: item.value,
                share: total > 0 && item.value >= 0 ? item.value / total : nil, mark: bar.mark)
        }
        let shown = Set(rows.map(\.key))
        let empty = column.items.filter { $0.value == 0 && !shown.contains($0.key) }.map { item in
            BreakdownColumnRow(
                key: item.key, label: item.label, colorIndex: -1, value: 0, share: total > 0 ? 0 : nil,
                mark: .noSales)
        }
        return rows + empty
    }

    static func shareRows(columns: [BreakdownColumnInput], layout: BreakdownLayout) -> [ShareSummaryRow] {
        guard let last = columns.last, let bars = layout.bars.last else { return [] }
        let total = last.items.filter { $0.value > 0 }.reduce(0) { $0 + $1.value }
        guard total > 0 else { return [] }
        let previous = columns.count > 1 ? columns[columns.count - 2] : nil
        let previousTotal = previous?.items.filter { $0.value > 0 }.reduce(0) { $0 + $1.value } ?? 0
        let items = Dictionary(last.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return bars.compactMap { bar in
            guard let item = items[bar.key] else { return nil }
            var delta: Double?
            if case .connect(let from) = item.link,
                let source = previous?.items.first(where: { $0.key == from }), previousTotal > 0
            {
                delta = (item.value / total - source.value / previousTotal) * 100
            }
            return ShareSummaryRow(
                key: bar.key, label: bar.label, colorIndex: bar.colorIndex, share: item.value / total,
                deltaPoints: delta)
        }
    }
}
