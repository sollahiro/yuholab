// 報告セグメントの年次ウォーターフォール。スナップショットは当期だけを持ち、
// ここで複数年の格納行を指標ごとに並べる。つなぎは年次応答に載せる（別ルートにしない）。
// 丸め幅の差額は差額行に出さない。未取り込みの年は作らない。

import Foundation

public enum SegmentWaterfall {
    public static func jsonObject(
        code: String,
        metric: String,
        years: [(fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)],
        transitions: [SegmentTransitionDraft] = [],
        key: String? = nil,
        fiscalYear: String? = nil,
        limit: Int = Api.financialsYearsDefault
    ) -> [String: Any] {
        let newestFirst = years.sorted { $0.fyEnd > $1.fyEnd }
        // 移り先の判定の行は、年のつなぎ（prior / line_cut / 系列）には混ぜない。
        let successors = transitions.filter { segmentTransitionSuccessorDecisions.contains($0.decision) }
        let transitions = transitions.filter { !segmentTransitionSuccessorDecisions.contains($0.decision) }
        let selected = selectYears(
            newestFirst, key: key, fiscalYear: fiscalYear, limit: limit, transitions: transitions)
        let previousByFyEnd = previousYearIndex(newestFirst)
        return [
            "code": code,
            "metric": metric,
            "years": selected.map { year in
                yearObject(
                    fyEnd: year.fyEnd, docID: year.docID, payload: year.payload,
                    metric: metric, key: key,
                    previous: previousByFyEnd[year.fyEnd].flatMap { fy in
                        newestFirst.first { $0.fyEnd == fy }
                    },
                    yearTransitions: transitions.filter { $0.fyEnd == year.fyEnd },
                    allTransitions: transitions,
                    successors: successors.filter { $0.fyEnd == year.fyEnd })
            },
        ]
    }

    public static func yearObject(
        fyEnd: String, docID: String, payload: BreakdownSnapshotPayload,
        metric: String, key: String?,
        previous: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)? = nil,
        yearTransitions: [SegmentTransitionDraft] = [],
        allTransitions: [SegmentTransitionDraft] = [],
        successors: [SegmentTransitionDraft] = []
    ) -> [String: Any] {
        let seriesKeys = key.map {
            series(seed: $0, transitions: allTransitions.isEmpty ? yearTransitions : allTransitions)
        }
        let items = payload.rows.compactMap { row -> (row: BreakdownRowPayload, item: [String: Any])? in
            if let seriesKeys, let rowKey = row.segmentKey, !seriesKeys.contains(rowKey) {
                return nil
            }
            if seriesKeys != nil, row.rowKind != "segment" { return nil }
            guard var item = metricItem(row, metric: metric) else { return nil }
            if row.rowKind == "segment",
                let prior = priorLink(row: row, previous: previous, transitions: yearTransitions)
            {
                item[segmentWaterfallPriorKey] = prior
            }
            return (row, item)
        }

        var object: [String: Any] = [
            "fy_end": fyEnd,
            "doc_id": docID,
            segmentWaterfallLineCutKey: lineCut(
                fyEnd: fyEnd, previous: previous, payload: payload, transitions: yearTransitions,
                seriesKeys: seriesKeys),
        ]
        if let fiscalYear = fiscalYear(fyEnd: fyEnd) { object["fiscal_year"] = fiscalYear }
        if let salesBasis = payload.salesBasis { object[segmentSalesBasisKey] = salesBasis }
        let reorgGroups =
            seriesKeys == nil
            ? reorgGroups(
                fyEnd: fyEnd, previous: previous, payload: payload, metric: metric,
                transitions: yearTransitions, verdicts: successors)
            : []
        let goneOnly =
            seriesKeys == nil && reorgGroups.isEmpty
            ? goneOnlyYear(
                fyEnd: fyEnd, previous: previous, payload: payload, transitions: yearTransitions)
            : nil
        let ended = deterministicEnds(goneOnly)
        if !ended.isEmpty {
            object[segmentWaterfallReorgEndsKey] = ended.map {
                ["from": $0, "basis": segmentTransitionBasisDeterministic]
            }
        }
        let flows =
            seriesKeys == nil
            ? reorgFlows(
                fyEnd: fyEnd, previous: previous, payload: payload, transitions: yearTransitions,
                groups: reorgGroups, successors: successors,
                absorption: deterministicAbsorption(goneOnly))
            : []
        if !flows.isEmpty {
            object[segmentWaterfallReorgFlowsKey] = flows.map {
                ["from": $0.fromKey, "to": $0.toKey, "kind": $0.basis]
            }
        }
        object[segmentWaterfallSegmentsKey] = items.filter { $0.row.rowKind == "segment" }.map {
            entry -> [String: Any] in
            var item = entry.item
            if let key = entry.row.segmentKey,
                let group = reorgGroups.first(where: { $0.toKeys.contains(key) })
            {
                var prior =
                    item[segmentWaterfallPriorKey] as? [String: Any] ?? [
                        "decision": segmentWaterfallDecisionReorg,
                        "basis": segmentTransitionBasisDeterministic,
                    ]
                prior[segmentWaterfallPriorFromKey] = group.fromKeys
                item[segmentWaterfallPriorKey] = prior
            }
            return item
        }
        if !reorgGroups.isEmpty {
            object[segmentWaterfallReorgsKey] = reorgGroups.map(\.json)
        }
        let links = reorgLinks(
            groups: reorgGroups, previous: previous?.payload, payload: payload, successors: successors)
        if !links.isEmpty {
            object[segmentWaterfallReorgLinksKey] = links.map {
                ["from": $0.fromKey, "to": $0.toKey, "basis": $0.basis]
            }
        }
        object.merge(
            reorgClassifications(groups: reorgGroups, payload: payload, successors: successors)
        ) { _, new in new }

        if seriesKeys == nil {
            let adjustments = items.filter { $0.row.rowKind == "reconciling" }.map(\.item)
            if adjustments.count == 1 {
                object[segmentWaterfallAdjustmentKey] = adjustments[0]
            } else if adjustments.count > 1 {
                object[segmentWaterfallAdjustmentsKey] = adjustments
            }
            if let consolidated = items.first(where: {
                $0.row.rowKind == breakdownRowKindEntityTotal
            })?.item {
                object[segmentWaterfallConsolidatedKey] = consolidated
            }
            if let difference = items.first(where: {
                $0.row.rowKind == breakdownRowKindDifference
            })?.item {
                object[breakdownRowKindDifference] = difference
            }
            if let gap = payload.roundingGaps?[metric] {
                object[segmentRoundingGapsKey] = [metric: breakdownJSONAmount(gap)]
            }
        }
        return object
    }

    public static func publicDecision(
        stored: String, oldKey: String?, newKey: String?
    ) -> String {
        switch stored {
        case segmentTransitionDecisionConnect:
            if let oldKey, let newKey, oldKey != newKey { return segmentWaterfallDecisionRename }
            return segmentTransitionDecisionConnect
        case segmentTransitionDecisionNeedsReview:
            return segmentWaterfallDecisionReorg
        case segmentTransitionDecisionBreak:
            if oldKey != nil, newKey != nil { return segmentWaterfallDecisionReorg }
            return segmentTransitionDecisionBreak
        default:
            return stored
        }
    }

    public static func matchesFiscalYear(_ fyEnd: String, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 10 { return fyEnd.hasPrefix(String(trimmed.prefix(10))) }
        if let year = Int(trimmed) { return fiscalYear(fyEnd: fyEnd) == year }
        return fyEnd == trimmed
    }

    public static func fiscalYear(fyEnd: String) -> Int? {
        Int(fyEnd.prefix(4))
    }

    public static func isAdjacentYear(newer: String, older: String) -> Bool {
        guard let n = fiscalYear(fyEnd: newer), let o = fiscalYear(fyEnd: older) else {
            return false
        }
        return n - o == 1
    }

    static func cutsLine(_ decision: String) -> Bool {
        decision == segmentWaterfallDecisionReorg || decision == segmentTransitionDecisionBreak
    }

    private static func selectYears(
        _ newestFirst: [(fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)],
        key: String?, fiscalYear: String?, limit: Int, transitions: [SegmentTransitionDraft]
    ) -> [(fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)] {
        var selected = newestFirst
        if let fiscalYear {
            selected = selected.filter { matchesFiscalYear($0.fyEnd, query: fiscalYear) }
        } else {
            selected = Array(selected.prefix(max(1, limit)))
        }
        guard let key else { return selected }
        let chain = series(seed: key, transitions: transitions)
        return selected.filter { year in
            year.payload.rows.contains { row in
                guard let rowKey = row.segmentKey else { return false }
                return chain.contains(rowKey)
            }
        }
    }

    private static func previousYearIndex(
        _ newestFirst: [(fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)]
    ) -> [String: String] {
        let oldestFirst = newestFirst.sorted { $0.fyEnd < $1.fyEnd }
        var map: [String: String] = [:]
        for index in oldestFirst.indices where index > 0 {
            map[oldestFirst[index].fyEnd] = oldestFirst[index - 1].fyEnd
        }
        return map
    }

    static func series(seed: String, transitions: [SegmentTransitionDraft]) -> Set<String> {
        var keys: Set<String> = [seed]
        var changed = true
        while changed {
            changed = false
            for draft in transitions {
                let decision = publicDecision(
                    stored: draft.decision, oldKey: draft.oldKey, newKey: draft.newKey)
                guard decision == segmentTransitionDecisionConnect
                    || decision == segmentWaterfallDecisionRename
                else { continue }
                if let oldKey = draft.oldKey, let newKey = draft.newKey {
                    if keys.contains(oldKey), keys.insert(newKey).inserted { changed = true }
                    if keys.contains(newKey), keys.insert(oldKey).inserted { changed = true }
                }
            }
        }
        return keys
    }

    /// 年をまたいで消えた旧区分と現れた新区分を、つながなかった分だけ 1 組にまとめる。
    /// 旧区分の値は前年に開示された値、新区分の値は当年の値（遡及後の前年値は格納しない）。
    /// 旧 1・新 1 は replace（値も名前も合わず、つなげなかった入れ替え）、旧 k・新 1 は merge、旧 1・新 n は split、それ以外は regroup。
    /// 旧区分だけ・新区分だけ（終了・新規）は組にしない。regroup は対応を決めず、
    /// 旧と新の全行を並べる。値の合計は同じ指標の行どうしだけ足す。
    struct ReorgGroup {
        var kind: String
        var fromKeys: [String]
        var toKeys: [String]
        var json: [String: Any]
    }

    static func reorgGroups(
        fyEnd: String,
        previous: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)?,
        payload: BreakdownSnapshotPayload, metric: String,
        transitions: [SegmentTransitionDraft],
        verdicts: [SegmentTransitionDraft] = []
    ) -> [ReorgGroup] {
        guard let previous, isAdjacentYear(newer: fyEnd, older: previous.fyEnd) else { return [] }
        var connectedOld: Set<String> = []
        var connectedNew: Set<String> = []
        for draft in transitions {
            let decision = publicDecision(
                stored: draft.decision, oldKey: draft.oldKey, newKey: draft.newKey)
            guard decision == segmentTransitionDecisionConnect
                || decision == segmentWaterfallDecisionRename
            else { continue }
            if let oldKey = draft.oldKey { connectedOld.insert(oldKey) }
            if let newKey = draft.newKey { connectedNew.insert(newKey) }
        }
        func rows(_ payload: BreakdownSnapshotPayload) -> [(key: String, row: BreakdownRowPayload)] {
            var seen: Set<String> = []
            return payload.rows.compactMap { row in
                guard row.rowKind == "segment", let key = row.segmentKey,
                    cell(row, metric: metric) != nil, seen.insert(key).inserted
                else { return nil }
                return (key, row)
            }
        }
        let oldRows = rows(previous.payload)
        let newRows = rows(payload)
        let oldKeys = Set(oldRows.map(\.key))
        let newKeys = Set(newRows.map(\.key))
        var gone = oldRows.filter { !newKeys.contains($0.key) && !connectedOld.contains($0.key) }
        var added = newRows.filter { !oldKeys.contains($0.key) && !connectedNew.contains($0.key) }
        guard !gone.isEmpty, !added.isEmpty else { return [] }
        // 同じキーのまま値だけ組み替えられた区分（前期列が前期の開示と合わない）は、再編の一部でもある。
        // 旧区分の一部が同じ名前の区分へ移ると、消えた旧区分と現れた新区分だけでは前期の合計が合わない。
        // 組み替えられた同キーの区分を足すと合計が合うときだけ、その区分を旧・新の両側に入れる。
        let restatedShared = newRows.filter { entry in
            guard oldKeys.contains(entry.key), !connectedNew.contains(entry.key) else { return false }
            return isRestated(row: entry.row, previous: previous.payload)
        }
        if !restatedShared.isEmpty {
            func filedTotal(_ rows: [(key: String, row: BreakdownRowPayload)]) -> Double? {
                let values = rows.compactMap { $0.row.externalSales?.value }
                return values.count == rows.count ? values.reduce(0, +) : nil
            }
            func restatedTotal(_ rows: [(key: String, row: BreakdownRowPayload)]) -> Double? {
                let values = rows.compactMap { $0.row.priorYearExternalSales?.value }
                return values.count == rows.count ? values.reduce(0, +) : nil
            }
            func balances(
                _ from: [(key: String, row: BreakdownRowPayload)],
                _ to: [(key: String, row: BreakdownRowPayload)]
            ) -> Bool {
                guard let filed = filedTotal(from), let restated = restatedTotal(to) else { return false }
                return abs(filed - restated) <= max(1.0, abs(filed) * regroupExactTolerance)
            }
            let sharedOld = oldRows.filter { old in restatedShared.contains { $0.key == old.key } }
            if !balances(gone, added), balances(gone + sharedOld, added + restatedShared) {
                gone += sharedOld
                added += restatedShared
            }
        }
        func side(_ rows: [(key: String, row: BreakdownRowPayload)]) -> [[String: Any]] {
            rows.compactMap { entry in
                guard var item = metricItem(entry.row, metric: metric) else { return nil }
                item.removeValue(forKey: "decimals")
                return item
            }
        }
        func total(_ rows: [(key: String, row: BreakdownRowPayload)]) -> Double {
            rows.reduce(0.0) { $0 + (cell($1.row, metric: metric)?.value ?? 0) }
        }
        func group(
            from: [(key: String, row: BreakdownRowPayload)],
            to: [(key: String, row: BreakdownRowPayload)], balanced: Bool = false
        ) -> ReorgGroup {
            let kind: String
            switch (from.count, to.count) {
            case (1, 1): kind = segmentWaterfallReorgKindReplace
            case (_, 1): kind = segmentWaterfallReorgKindMerge
            case (1, _): kind = segmentWaterfallReorgKindSplit
            default: kind = segmentWaterfallReorgKindRegroup
            }
            var json: [String: Any] = [
                "kind": kind,
                "from": side(from),
                "to": side(to),
                "from_total": breakdownJSONAmount(total(from)),
                "to_total": breakdownJSONAmount(total(to)),
            ]
            // 旧と新の合計が近い部分集合に分けた組（regroup を分けた残り）。旧の一部が別の組へ移る分は含まない。
            if balanced { json["balanced"] = true }
            return ReorgGroup(
                kind: kind, fromKeys: from.map(\.key), toKeys: to.map(\.key), json: json)
        }
        let whole = group(from: gone, to: added)
        guard whole.kind == segmentWaterfallReorgKindRegroup else { return [whole] }
        // 今期の書類の前期列（今期の区分での前期値）が全部の新区分にあり、旧区分の外部売上もあるときは、
        // 旧の値と新の前期値が丸め幅で合うかで分ける（同じ年の値どうしなので近さではなく一致）。
        // 無いときは、旧の値と今期の値の近さで分ける。
        let restatedNew = added.compactMap { $0.row.priorYearExternalSales?.value }
        let filedOld = gone.compactMap { $0.row.externalSales?.value }
        let exact = restatedNew.count == added.count && filedOld.count == gone.count
        // 前期列が付いていても、旧の値と丸め幅で合うとは限らない（旧区分から一部が別の新区分へ移る再編）。
        // 合わなければ、同じ年の値どうし（旧の値と新の前期値）の近さで分ける（今期の値より近い）。
        let parts =
            exact
            ? (splitRegroup(
                gone: zip(gone, filedOld).map { ($0.0.key, $0.1) },
                added: zip(added, restatedNew).map { ($0.0.key, $0.1) },
                tolerance: regroupExactTolerance)
                ?? splitRegroup(
                    gone: zip(gone, filedOld).map { ($0.0.key, $0.1) },
                    added: zip(added, restatedNew).map { ($0.0.key, $0.1) },
                    tolerance: regroupRestatedTolerance, preferFiner: true))
            : splitRegroup(
                gone: gone.map { ($0.key, total([$0])) },
                added: added.map { ($0.key, total([$0])) },
                tolerance: regroupSplitTolerance)
        guard let parts else { return [whole] }
        // モデルが選んだ移り先（旧 → 新）や分かれた行き先が、値で分けた組をまたぐときは、値の一致は偶然とみなして
        // 分けない。終了と判定した旧区分が組に入っているときも同じ。値で分ける組は補助で、モデルの判定を優先する。
        for verdict in verdicts {
            guard let from = verdict.oldKey,
                let part = parts.first(where: { $0.from.contains(from) })
            else { continue }
            switch verdict.decision {
            case segmentTransitionDecisionSuccessorSplit where verdict.newKey == nil:
                return [whole]
            case segmentTransitionDecisionSuccessor, segmentTransitionDecisionSuccessorSplit:
                guard let to = verdict.newKey, parts.contains(where: { $0.to.contains(to) })
                else { continue }
                if !part.to.contains(to) { return [whole] }
            case segmentTransitionDecisionSuccessorNone:
                return [whole]
            default:
                continue
            }
        }
        return parts.map { part in
            group(
                from: gone.filter { part.from.contains($0.key) },
                to: added.filter { part.to.contains($0.key) }, balanced: true)
        }
    }

    /// 旧も新も複数の再編があった年の、旧区分 → 新区分の組。金額で分けた組をまたいで結ぶため、
    /// その年の全部の組の旧区分と新区分から決める。split / merge / replace だけの年は組で対応が分かるので返さない。
    static func reorgLinks(
        groups: [ReorgGroup], previous: BreakdownSnapshotPayload?, payload: BreakdownSnapshotPayload,
        successors: [SegmentTransitionDraft] = []
    ) -> [SegmentReorgLink] {
        guard let previous else { return [] }
        let fromKeys = groups.flatMap(\.fromKeys)
        let toKeys = groups.flatMap(\.toKeys)
        // 年全体で旧か新が 1 区分なら、対応はもう決まっている。
        guard Set(fromKeys).count > 1, Set(toKeys).count > 1 else { return [] }
        func labeled(_ keys: [String], _ rows: [BreakdownRowPayload]) -> [(key: String, label: String)] {
            keys.compactMap { key in
                rows.first { $0.rowKind == "segment" && $0.segmentKey == key }.map { (key, $0.label) }
            }
        }
        let named = SegmentReorgLinks.deterministic(
            from: labeled(fromKeys, previous.rows), to: labeled(toKeys, payload.rows))
        // 区分の切り方を変えた年は、モデルの判定を線にしない（切り口が違い、主な移り先は半分未満のことがある）。
        let successors =
            successors.contains { $0.decision == segmentTransitionDecisionBasisChanged }
            ? [] : successors
        // モデルが主な移り先を選んだ（または終了・分割と判定した）旧区分は、名称で決まった対応より優先する
        // （名称は似ているだけのことがある）。分割の行き先は reorg_splits に載せ、ここには入れない。
        let verdicts = successors.filter { $0.decision == segmentTransitionDecisionSuccessor }
        let decided = Set(
            successors.filter {
                $0.decision == segmentTransitionDecisionSuccessor
                    || $0.decision == segmentTransitionDecisionSuccessorNone
                    || $0.decision == segmentTransitionDecisionSuccessorSplit
            }.compactMap(\.oldKey))
        let judged = verdicts.compactMap { draft -> SegmentReorgLink? in
            guard let from = draft.oldKey, let to = draft.newKey,
                fromKeys.contains(from),
                payload.rows.contains(where: { $0.rowKind == "segment" && $0.segmentKey == to })
            else { return nil }
            return SegmentReorgLink(fromKey: from, toKey: to, basis: segmentTransitionBasisJev)
        }
        let kept = named.filter { !decided.contains($0.fromKey) }
        return kept + judged.sorted { ($0.fromKey, $0.toKey) < ($1.fromKey, $1.toKey) }
    }

    /// 年の終了・分割・切り方の変更。再編の組がある年だけ、組に入る旧区分について返す。
    static func reorgClassifications(
        groups: [ReorgGroup], payload: BreakdownSnapshotPayload, successors: [SegmentTransitionDraft]
    ) -> [String: Any] {
        guard !groups.isEmpty else { return [:] }
        let fromKeys = Set(groups.flatMap(\.fromKeys))
        let current = Set(payload.rows.filter { $0.rowKind == "segment" }.compactMap(\.segmentKey))
        func drafts(_ decision: String) -> [String: [SegmentTransitionDraft]] {
            Dictionary(
                grouping: successors.filter {
                    $0.decision == decision && $0.oldKey.map(fromKeys.contains) == true
                }
            ) { $0.oldKey ?? "" }
        }
        var object: [String: Any] = [:]
        let ends = drafts(segmentTransitionDecisionSuccessorNone).keys.sorted()
        if !ends.isEmpty {
            object[segmentWaterfallReorgEndsKey] = ends.map {
                ["from": $0, "basis": segmentTransitionBasisJev]
            }
        }
        let splits = drafts(segmentTransitionDecisionSuccessorSplit)
        if !splits.isEmpty {
            object[segmentWaterfallReorgSplitsKey] = splits.keys.sorted().map { from -> [String: Any] in
                let to = (splits[from] ?? []).compactMap(\.newKey).filter(current.contains).sorted()
                return ["from": from, "to": to, "basis": segmentTransitionBasisJev]
            }
        }
        if successors.contains(where: { $0.decision == segmentTransitionDecisionBasisChanged }) {
            object[segmentWaterfallReorgBasisChangedKey] = true
        }
        return object
    }

    /// 新しい区分が無く、旧区分だけが消えた年。残る区分はすべて同じキー。
    struct GoneOnlyYear {
        /// 消えた旧区分（前年の売上のあるもの）と、その売上の合計。
        var gone: [String]
        var goneSales: Double
        /// 残る区分のうち、当年の有報の前年の値が前年の開示と違うもの（キーと、増えた額）。
        var restated: [(key: String, increase: Double)]
    }

    /// 当年の有報に連結計があれば、当年の区分と調整の合計がそれと合うことも求める（当年の行の取りこぼしを
    /// 終了や吸収としない。前年の連結計は消えた区分を含むことがあるので使わない）。残る区分の前年の値が
    /// 1 つでも無ければ nil。モデルは使わない。
    static func goneOnlyYear(
        fyEnd: String,
        previous: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)?,
        payload: BreakdownSnapshotPayload, transitions: [SegmentTransitionDraft]
    ) -> GoneOnlyYear? {
        guard let previous, isAdjacentYear(newer: fyEnd, older: previous.fyEnd) else { return nil }
        let current = payload.rows.filter { $0.rowKind == "segment" && $0.externalSales != nil }
        var oldSales: [String: Double] = [:]
        for row in previous.payload.rows where row.rowKind == "segment" {
            if let key = row.segmentKey, let value = row.externalSales?.value, oldSales[key] == nil {
                oldSales[key] = value
            }
        }
        let oldKeys = Set(oldSales.filter { $0.value > 0 }.keys)
        let newKeys = Set(current.compactMap(\.segmentKey))
        let connected = Set(
            transitions.filter {
                let decision = publicDecision(
                    stored: $0.decision, oldKey: $0.oldKey, newKey: $0.newKey)
                return decision == segmentTransitionDecisionConnect
                    || decision == segmentWaterfallDecisionRename
            }.compactMap(\.oldKey))
        let gone = oldKeys.subtracting(newKeys).subtracting(connected)
        guard !gone.isEmpty, !current.isEmpty, newKeys.isSubset(of: Set(oldSales.keys)),
            current.allSatisfy({ $0.priorYearExternalSales != nil })
        else { return nil }
        if let total = payload.rows.first(where: { $0.rowKind == breakdownRowKindEntityTotal })?
            .externalSales
        {
            let parts = payload.rows.filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
                .compactMap(\.externalSales)
            let tolerance = max(1.0, abs(total.value) * regroupExactTolerance)
            guard abs(parts.reduce(0) { $0 + $1.value } - total.value) <= tolerance else { return nil }
        }
        let restated = current.compactMap { row -> (key: String, increase: Double)? in
            guard isRestated(row: row, previous: previous.payload), let key = row.segmentKey,
                let prior = row.priorYearExternalSales?.value, let filed = oldSales[key]
            else { return nil }
            return (key, prior - filed)
        }
        return GoneOnlyYear(
            gone: gone.sorted(), goneSales: gone.reduce(0) { $0 + (oldSales[$1] ?? 0) },
            restated: restated)
    }

    /// 終了: 残る区分の前年の値がどれも変わらない（消えた区分の事業が他の区分に移っていない）。
    static func deterministicEnds(_ year: GoneOnlyYear?) -> [String] {
        guard let year, year.restated.isEmpty else { return [] }
        return year.gone
    }

    /// 吸収: 前年の値が変わった区分が 1 つだけで、増えた額が消えた旧区分の売上の合計と丸めの幅で合う。
    /// 偶然の一致を避けるため、他の区分が 1 つでも変わる年は判定しない。
    static func deterministicAbsorption(_ year: GoneOnlyYear?) -> (from: [String], to: String)? {
        guard let year, year.restated.count == 1, let only = year.restated.first, year.goneSales > 0,
            abs(only.increase - year.goneSales)
                <= max(1_000_000, year.goneSales * regroupExactTolerance)
        else { return nil }
        return (year.gone, only.key)
    }

    /// キーが変わっても区分名が同じ旧 → 新の組。名前は記号と全角半角の違いを無視して比べ、消えた旧区分と
    /// 現れた新区分で 1 対 1 のときだけ。当年の有報に前年の値がある区分に限る（中身を確かめられる）。
    private static func sameNamePairs(
        old: [String: BreakdownRowPayload], new: [String: BreakdownRowPayload]
    ) -> [(from: String, to: String)] {
        func named(_ rows: [String: BreakdownRowPayload], excluding other: [String: BreakdownRowPayload])
            -> [String: [String]]
        {
            Dictionary(grouping: rows.keys.filter { other[$0] == nil }.sorted()) {
                normalizedSegmentLabel(rows[$0]?.label ?? "")
            }
        }
        let gone = named(old, excluding: new)
        let added = named(new, excluding: old)
        return gone.keys.sorted().compactMap { name in
            guard !name.isEmpty, let from = gone[name], let to = added[name], from.count == 1,
                to.count == 1, new[to[0]]?.priorYearExternalSales != nil
            else { return nil }
            return (from[0], to[0])
        }
    }

    /// 年と年の間に帯を引いてよい組（`basis` に帯の種類を入れる）。旧→新の同じ組は 1 つ。
    /// - 同じ区分の続き（同じキー・改称）を入れる。前年の値が組み替えられた区分は restated。ただし再編の組がある年は、
    ///   当年の有報の前年の値が無い区分の続きは入れない（中身が同じか確かめられない）。
    /// - 区分の切り方を変えた年は、続き以外を入れない。
    /// - モデルの判定がある旧区分は、その判定だけに従う（移り先は 1 本、分割は確かめた行き先、終了・決められないは無し）。
    /// - 判定の無い merge / split / replace の組は、旧の合計と当年の有報の前年の合計が合うときだけ入れる。
    ///   組の旧区分に、組の外へ移る判定・終了・決められないがあれば、その組は入れない。
    /// - 消えた旧区分を残る 1 区分が受け入れた年（`deterministicAbsorption`）は absorbed。
    /// - 消えた旧区分と現れた新区分の名前が 1 対 1 で同じで、当年の有報に前年の値があれば、改称か組み替えの帯。
    /// - 名称の一部の一致だけの対応（`reorg_links` の name）と regroup の組は入れない。
    /// - 両端のどちらかの外部売上が無い・0 の組は入れない（棒が無い区分に帯は引けない）。
    static func reorgFlows(
        fyEnd: String,
        previous: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)?,
        payload: BreakdownSnapshotPayload, transitions: [SegmentTransitionDraft],
        groups: [ReorgGroup], successors: [SegmentTransitionDraft],
        absorption: (from: [String], to: String)? = nil
    ) -> [SegmentReorgLink] {
        guard let previous, isAdjacentYear(newer: fyEnd, older: previous.fyEnd) else { return [] }
        func byKey(_ rows: [BreakdownRowPayload]) -> [String: BreakdownRowPayload] {
            Dictionary(
                rows.compactMap { row -> (String, BreakdownRowPayload)? in
                    guard row.rowKind == "segment", let key = row.segmentKey, row.externalSales != nil
                    else { return nil }
                    return (key, row)
                }, uniquingKeysWith: { first, _ in first })
        }
        let old = byKey(previous.payload.rows)
        let new = byKey(payload.rows)
        var flows: [SegmentReorgLink] = []
        var seen: Set<String> = []
        func add(_ from: String, _ to: String, _ kind: String) {
            guard (old[from]?.externalSales?.value ?? 0) > 0, (new[to]?.externalSales?.value ?? 0) > 0,
                seen.insert(from + "\u{1F}" + to).inserted
            else { return }
            flows.append(SegmentReorgLink(fromKey: from, toKey: to, basis: kind))
        }
        // 再編の組がある年は、当年の有報の前年の値が無い区分は中身が同じか確かめられないので、続きの帯も引かない。
        func unverified(_ to: String) -> Bool {
            !groups.isEmpty && new[to]?.priorYearExternalSales == nil
        }
        // 同じキーでも、当年の有報の前年の値が前年の開示と違う区分は、中身が入れ替わっているので種類を分ける。
        for key in new.keys.sorted() where old[key] != nil && !unverified(key) {
            let restated = new[key].map { isRestated(row: $0, previous: previous.payload) } ?? false
            add(key, key, restated ? segmentWaterfallFlowKindRestated : segmentWaterfallFlowKindContinue)
        }
        // 改称でも、当年の有報の前年の値が前年の開示と違えば、範囲が変わっている。
        func renamed(_ from: String, _ to: String) -> String {
            guard let prior = new[to]?.priorYearExternalSales, let filed = old[from]?.externalSales
            else { return segmentWaterfallFlowKindRename }
            let decimals = [prior.decimals, filed.decimals].compactMap { $0 }.min()
            let tolerance = decimals.map { $0 < 0 ? pow(10.0, Double(-$0)) : 1.0 } ?? 1.0
            return abs(prior.value - filed.value) > tolerance
                ? segmentWaterfallFlowKindRestated : segmentWaterfallFlowKindRename
        }
        var connectedOld: Set<String> = []
        var connectedNew: Set<String> = []
        for draft in transitions {
            let decision = publicDecision(
                stored: draft.decision, oldKey: draft.oldKey, newKey: draft.newKey)
            guard decision == segmentTransitionDecisionConnect
                || decision == segmentWaterfallDecisionRename,
                let from = draft.oldKey, let to = draft.newKey, from != to
            else { continue }
            connectedOld.insert(from)
            connectedNew.insert(to)
            guard !unverified(to) else { continue }
            add(from, to, renamed(from, to))
        }
        for pair in sameNamePairs(old: old, new: new)
        where !connectedOld.contains(pair.from) && !connectedNew.contains(pair.to) {
            add(pair.from, pair.to, renamed(pair.from, pair.to))
        }
        // 受け入れた区分は同じキーの帯（restated）も持つ。消えた旧区分からの帯を足す。
        if let absorption {
            for from in absorption.from { add(from, absorption.to, segmentWaterfallFlowKindAbsorbed) }
        }
        guard !successors.contains(where: { $0.decision == segmentTransitionDecisionBasisChanged })
        else { return flows }
        let verdicts = Dictionary(
            grouping: successors.filter { !segmentTransitionBasisDecisions.contains($0.decision) }
        ) { $0.oldKey ?? "" }
        let reorgOld = Set(groups.flatMap(\.fromKeys))
        for from in reorgOld.sorted() {
            for draft in (verdicts[from] ?? []).sorted(by: { ($0.newKey ?? "") < ($1.newKey ?? "") }) {
                guard let to = draft.newKey else { continue }
                if draft.decision == segmentTransitionDecisionSuccessor {
                    add(from, to, segmentWaterfallFlowKindSuccessor)
                } else if draft.decision == segmentTransitionDecisionSuccessorSplit {
                    add(from, to, segmentWaterfallFlowKindSplit)
                }
            }
        }
        for group in groups where group.kind != segmentWaterfallReorgKindRegroup {
            let contradicted = group.fromKeys.contains { from in
                (verdicts[from] ?? []).contains { draft in
                    draft.decision != segmentTransitionDecisionSuccessor
                        || draft.newKey.map(group.toKeys.contains) != true
                }
            }
            let filed = group.fromKeys.compactMap { old[$0]?.externalSales?.value }
            let restated = group.toKeys.compactMap { new[$0]?.priorYearExternalSales?.value }
            guard !contradicted, filed.count == group.fromKeys.count,
                restated.count == group.toKeys.count
            else { continue }
            let total = filed.reduce(0, +)
            guard abs(total - restated.reduce(0, +)) <= max(1.0, abs(total) * regroupExactTolerance)
            else { continue }
            for from in group.fromKeys where verdicts[from] == nil {
                for to in group.toKeys { add(from, to, segmentWaterfallFlowKindGroup) }
            }
        }
        return flows
    }

    /// Jev に聞く再編年の問い。旧区分 1 つにつき「主な移り先」を聞く。
    /// 聞くのは、regroup を含む年で、regroup と金額で分けた組の旧区分のうち、新しい年に同じキーの区分がないもの。
    /// regroup の無い年（旧 1・新 1 など）は聞かない。
    public static func reorgQuestion(
        fyEnd: String,
        previous: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload),
        payload: BreakdownSnapshotPayload, transitions: [SegmentTransitionDraft]
    ) -> SegmentReorgQuestion? {
        let groups = reorgGroups(
            fyEnd: fyEnd, previous: previous, payload: payload,
            metric: segmentWaterfallMetricExternalSales, transitions: transitions)
        // 聞くのは regroup の組と、regroup を金額で分けた組（replace / merge / split でも金額の近さで決めただけで、
        // 金額が偶然近いと誤った対応になりうる）。
        let regroups = groups.filter {
            $0.kind == segmentWaterfallReorgKindRegroup || ($0.json["balanced"] as? Bool) == true
        }
        guard groups.contains(where: { $0.kind == segmentWaterfallReorgKindRegroup }) else { return nil }
        func segment(_ key: String, _ rows: [BreakdownRowPayload]) -> SegmentReorgQuestion.Segment? {
            rows.first { $0.rowKind == "segment" && $0.segmentKey == key }.map {
                SegmentReorgQuestion.Segment(
                    key: key, label: $0.label, sales: $0.externalSales?.value,
                    priorSales: $0.priorYearExternalSales?.value)
            }
        }
        let newRows = payload.rows.filter { $0.rowKind == "segment" && $0.segmentKey != nil }
        let newKeys = Set(newRows.compactMap(\.segmentKey))
        // 当年に同じ名前の区分がある旧区分は、名称の対応（reorg_links）で決まるので聞かない。
        let newLabels = Set(newRows.map { normalizedSegmentLabel($0.label) })
        let askedKeys = regroups.flatMap(\.fromKeys).filter { !newKeys.contains($0) }
        // 売上が無い・0 の旧区分と、前年の売上の 0.5% に満たない小さな旧区分（残りを集めた区分など）は、
        // 移り先を聞いても意味がない。語の一覧は持たず、売上の大きさだけで決める。
        let oldTotal = previous.payload.rows
            .filter { $0.rowKind == "segment" }.compactMap { $0.externalSales?.value }.reduce(0, +)
        let old = askedKeys.compactMap { segment($0, previous.payload.rows) }
            .filter {
                ($0.sales ?? 0) >= oldTotal * regroupQuestionMinShare
                    && ($0.sales ?? 0) > 0
                    && !newLabels.contains(normalizedSegmentLabel($0.label))
            }
        // 移り先の候補は、当年の売上のある区分すべて（再編の組に入っていない区分も含む）。同じ名前は 1 つにする。
        var seenLabels: Set<String> = []
        let new = newRows.compactMap { $0.segmentKey.flatMap { segment($0, payload.rows) } }
            .filter { ($0.sales ?? 0) > 0 && seenLabels.insert($0.label).inserted }
        guard !old.isEmpty, new.count >= 2 else { return nil }
        let allOld = groups.flatMap(\.fromKeys).compactMap { segment($0, previous.payload.rows) }
        // 終了の判定の裏付けに使う、報告セグメント全体の合計（前年の開示と、当年の有報での前年の値）。
        // 1 区分でも値が無ければ合計は出さない。
        func total(_ rows: [BreakdownRowPayload], _ value: (BreakdownRowPayload) -> Double?) -> Double? {
            let segments = rows.filter { $0.rowKind == "segment" }
            let values = segments.compactMap(value)
            return values.count == segments.count && !values.isEmpty ? values.reduce(0, +) : nil
        }
        return SegmentReorgQuestion(fyEnd: fyEnd, old: old, new: new, allOld: allOld,
            filedTotal: total(previous.payload.rows) { $0.externalSales?.value },
            restatedTotal: total(payload.rows) { $0.priorYearExternalSales?.value })
    }

    /// 区分名の同一判定用。全角半角・空白・記号（＆・括弧など）の違いだけをならす。
    static func normalizedSegmentLabel(_ label: String) -> String {
        String(
            label.precomposedStringWithCompatibilityMapping
                .filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol })
    }

    /// regroup を、旧の合計と新の合計が近い部分集合の組に分ける。
    /// 旧の分け方すべてと、新の各区分をどの旧の組に付けるかを調べ、2 組以上に分かれて
    /// 全部の組で合計の差が 10% 以内のうち、最も差の小さい分け方を採る。分け切れなければ nil（regroup のまま）。
    /// 旧・新とも 6 区分までを調べる。
    static let regroupSplitTolerance = 0.10
    /// 前期列の値で分けるときの許容（丸め幅の累積に収まる 0.1%）。
    /// 移り先を聞く旧区分の最小の売上の割合（前年の区分の売上の合計に対して）。
    static let regroupQuestionMinShare = 0.005
    static let regroupExactTolerance = 0.001
    /// 前期列の値と旧の値が丸め幅では合わないとき（旧区分の一部が別の新区分へ移る再編）の許容。
    /// 同じ年の値どうしなので、今期の値で分ける 10% より厳しくする。
    static let regroupRestatedTolerance = 0.05

    static func splitRegroup(
        gone: [(key: String, value: Double)], added: [(key: String, value: Double)],
        tolerance: Double, preferFiner: Bool = false
    ) -> [(from: Set<String>, to: Set<String>)]? {
        guard gone.count >= 2, gone.count <= 6, added.count >= 2, added.count <= 6 else {
            return nil
        }
        var best: (score: Double, blocks: Int, parts: [(from: Set<String>, to: Set<String>)])?
        // 旧の分け方（制限付き成長列）
        func partitions(_ n: Int) -> [[Int]] {
            var out: [[Int]] = []
            func go(_ i: Int, _ cur: [Int], _ maxUsed: Int) {
                if i == n { out.append(cur); return }
                for g in 0...(maxUsed + 1) { go(i + 1, cur + [g], max(maxUsed, g)) }
            }
            go(0, [], -1)
            return out
        }
        for assignment in partitions(gone.count) {
            let blockCount = (assignment.max() ?? 0) + 1
            guard blockCount >= 2, blockCount <= added.count else { continue }
            var fromTotals = [Double](repeating: 0, count: blockCount)
            for (index, block) in assignment.enumerated() { fromTotals[block] += gone[index].value }
            // 新の各区分を旧の組に付ける（blockCount ^ added.count 通り）
            var toAssign = [Int](repeating: 0, count: added.count)
            func tryAssign(_ i: Int) {
                if i == added.count {
                    var toTotals = [Double](repeating: 0, count: blockCount)
                    var used = Set<Int>()
                    for (index, block) in toAssign.enumerated() {
                        toTotals[block] += added[index].value
                        used.insert(block)
                    }
                    guard used.count == blockCount else { return }
                    var worst = 0.0
                    for block in 0..<blockCount {
                        let base = max(abs(fromTotals[block]), abs(toTotals[block]))
                        guard base > 0 else { return }
                        worst = max(worst, abs(fromTotals[block] - toTotals[block]) / base)
                    }
                    guard worst <= tolerance else { return }
                    if let current = best {
                        // 通常は差が最小の分け方。`preferFiner` は、許容に収まる中で最も細かく分ける
                        // （旧区分ごとの行き先を、できるだけ細かく決める）。
                        if preferFiner {
                            if current.blocks > blockCount
                                || (current.blocks == blockCount && current.score <= worst)
                            { return }
                        } else if current.score < worst
                            || (current.score == worst && current.blocks >= blockCount)
                        { return }
                    }
                    var parts: [(from: Set<String>, to: Set<String>)] = Array(
                        repeating: ([], []), count: blockCount)
                    for (index, block) in assignment.enumerated() {
                        parts[block].from.insert(gone[index].key)
                    }
                    for (index, block) in toAssign.enumerated() {
                        parts[block].to.insert(added[index].key)
                    }
                    best = (worst, blockCount, parts)
                    return
                }
                for block in 0..<blockCount {
                    toAssign[i] = block
                    tryAssign(i + 1)
                }
            }
            tryAssign(0)
        }
        return best?.parts
    }

    private static func priorLink(
        row: BreakdownRowPayload,
        previous: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)?,
        transitions: [SegmentTransitionDraft]
    ) -> [String: Any]? {
        guard let currentKey = row.segmentKey else { return nil }
        if let draft = transitions.first(where: { $0.newKey == currentKey }) {
            var object: [String: Any] = [
                "decision": publicDecision(
                    stored: draft.decision, oldKey: draft.oldKey, newKey: draft.newKey),
                "basis": draft.basis,
            ]
            if let oldKey = draft.oldKey { object[breakdownRowSegmentKeyKey] = oldKey }
            return object
        }
        guard let previous,
            previous.payload.rows.contains(where: { $0.segmentKey == currentKey })
        else { return nil }
        if isRestated(row: row, previous: previous.payload) {
            return [
                breakdownRowSegmentKeyKey: currentKey,
                "decision": segmentTransitionDecisionBreak,
                "basis": segmentTransitionMatchedRestated,
            ]
        }
        return [
            breakdownRowSegmentKeyKey: currentKey,
            "decision": segmentTransitionDecisionConnect,
            "basis": segmentTransitionMatchedSameKey,
        ]
    }

    /// 同じキーの区分で、前期の書類が出した外部売上と、今期の書類の前期列（今期の区分での前期値）が合わない。
    /// 開示精度の丸め（decimals）を超えて違うときだけ。どちらかの値が無ければ判定しない。
    static func isRestated(row: BreakdownRowPayload, previous: BreakdownSnapshotPayload) -> Bool {
        guard row.rowKind == "segment", let key = row.segmentKey,
            let restated = row.priorYearExternalSales,
            let filed = previous.rows.first(where: { $0.segmentKey == key })?.externalSales
        else { return false }
        let decimals = [restated.decimals, filed.decimals].compactMap { $0 }.min()
        let tolerance = decimals.map { $0 < 0 ? pow(10.0, Double(-$0)) : 1.0 } ?? 1.0
        return abs(restated.value - filed.value) > tolerance
    }

    private static func lineCut(
        fyEnd: String,
        previous: (fyEnd: String, docID: String, payload: BreakdownSnapshotPayload)?,
        payload: BreakdownSnapshotPayload,
        transitions: [SegmentTransitionDraft],
        seriesKeys: Set<String>?
    ) -> Bool {
        guard let previous else { return false }
        if !isAdjacentYear(newer: fyEnd, older: previous.fyEnd) { return true }
        let relevant = transitions.filter { draft in
            guard let seriesKeys else { return true }
            return [draft.oldKey, draft.newKey].compactMap { $0 }.contains {
                seriesKeys.contains($0)
            }
        }
        if relevant.contains(where: {
            cutsLine(publicDecision(stored: $0.decision, oldKey: $0.oldKey, newKey: $0.newKey))
        }) {
            return true
        }
        let restated = payload.rows.contains { row in
            guard let key = row.segmentKey else { return false }
            if let seriesKeys, !seriesKeys.contains(key) { return false }
            return isRestated(row: row, previous: previous.payload)
        }
        if restated { return true }
        let renamedFrom = Set(
            relevant.compactMap { draft -> String? in
                let decision = publicDecision(
                    stored: draft.decision, oldKey: draft.oldKey, newKey: draft.newKey)
                guard decision == segmentTransitionDecisionConnect
                    || decision == segmentWaterfallDecisionRename
                else { return nil }
                return draft.oldKey
            })
        let previousKeys = segmentKeys(previous.payload, seriesKeys: seriesKeys)
        let currentKeys = segmentKeys(payload, seriesKeys: seriesKeys)
        return !previousKeys.subtracting(currentKeys).subtracting(renamedFrom).isEmpty
    }

    private static func segmentKeys(
        _ payload: BreakdownSnapshotPayload, seriesKeys: Set<String>?
    ) -> Set<String> {
        Set(
            payload.rows.compactMap { row -> String? in
                guard row.rowKind == "segment", let key = row.segmentKey else { return nil }
                if let seriesKeys { return seriesKeys.contains(key) ? key : nil }
                return key
            })
    }

    private static func metricItem(_ row: BreakdownRowPayload, metric: String) -> [String: Any]? {
        guard let cell = cell(row, metric: metric) else { return nil }
        var item: [String: Any] = [
            "label": row.label,
            "value": breakdownJSONAmount(cell.value),
        ]
        if let segmentKey = row.segmentKey { item[breakdownRowSegmentKeyKey] = segmentKey }
        if let decimals = cell.decimals { item["decimals"] = decimals }
        if let source = optionalSource(cell) { item["source"] = source }
        if let basis = optionalBasis(cell) { item["basis"] = basis }
        return item
    }

    private static func cell(_ row: BreakdownRowPayload, metric: String) -> BreakdownMetricCellPayload?
    {
        switch metric {
        case segmentWaterfallMetricExternalSales: return row.externalSales
        case segmentWaterfallMetricProfit: return row.profitCell
        case segmentWaterfallMetricSegmentAssets: return row.segmentAssetsCell
        case segmentWaterfallMetricCapitalExpenditures: return row.capitalExpenditures
        case segmentWaterfallMetricNoncurrentAssetAdditions: return row.noncurrentAssetAdditions
        default: return nil
        }
    }

    private static func optionalSource(_ cell: BreakdownMetricCellPayload) -> String? {
        cell.source.isEmpty ? nil : cell.source
    }

    private static func optionalBasis(_ cell: BreakdownMetricCellPayload) -> String? {
        cell.basis.isEmpty ? nil : cell.basis
    }
}
