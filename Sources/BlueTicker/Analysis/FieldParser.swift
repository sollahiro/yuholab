// FieldSet 正規化レイヤー

import Foundation

// MARK: - Types

struct FieldValue {
    var current: Double?
    var prior: Double?
}

typealias FieldSet = [String: FieldValue]

struct ResolvedItem {
    var tag: String?
    var current: Double?
    var prior: Double?
}

// MARK: - Accounting Standard Detection

func detectAccountingStandard(_ tagElements: XbrlTagElements) -> String {
    let hasUSGAAP = tagElements.keys.contains(where: { $0.contains("USGAAP") })
    let hasIFRS = tagElements.keys.contains(where: { $0.contains("IFRS") })
    if hasIFRS { return "IFRS" }
    // `*USGAAPSummaryOfBusinessResults` は会計基準の決定打にならない。J-GAAP 企業でも、
    // 過去の米国基準値や filer 拡張タグを主要な経営指標等に残すことがある。
    // 当期の連結 J-GAAP 本表 fact があればそちらを優先する。
    let jgaapMainStatementTags: Set<String> = [
        "Assets", "Liabilities", "NetAssets",
        "NetSales", "OperatingIncome", "OrdinaryIncome", "ProfitLoss",
        "NetCashProvidedByUsedInOperatingActivities",
    ]
    let hasCurrentConsolidatedJGAAPStatement = jgaapMainStatementTags.contains { tag in
        tagElements[tag]?.keys.contains {
            ContextHelpers.isConsolidatedDuration($0)
                || ContextHelpers.isConsolidatedInstant($0)
        } ?? false
    }
    if hasUSGAAP && !hasCurrentConsolidatedJGAAPStatement { return "US-GAAP" }
    return "J-GAAP"
}

// MARK: - FieldSet Builders

/// XbrlTagElements から Duration（フロー）コンテキストを正規化して FieldSet を返す。
///
/// `fillMissingIfrsPnLFromNonConsolidated` は Summary 組立専用。notes / breakdown は
/// 渡さない。IFRS P&L スロット（売上 / 営業利益 / 純利益）に連結候補が無い期だけ、
/// 純粋な `*_NonConsolidatedMember` を埋める。
func fieldSetFromDuration(
    _ tagElements: XbrlTagElements,
    financialTags: Set<String>? = nil,
    fillMissingIfrsPnLFromNonConsolidated: Bool = false,
    ifrsReferenceFilerFallback: Bool = false
) -> FieldSet {
    var fieldSet = normalizeConsolidatedDuration(tagElements)

    let check = financialTags.map { ft in tagElements.filter { ft.contains($0.key) } } ?? tagElements
    if !ContextHelpers.hasNonConsolidatedContexts(
        check, ifrsReferenceFilerFallback: ifrsReferenceFilerFallback)
    {
        let ncSet = normalizeNonConsolidatedDuration(tagElements)
        for (tag, fv) in ncSet where fieldSet[tag] == nil {
            fieldSet[tag] = fv
        }
    }
    if fillMissingIfrsPnLFromNonConsolidated {
        mergeMissingPnLFromPureNonConsolidatedDuration(into: &fieldSet, from: tagElements)
    }
    // Instant コンテキストのみのタグ（会計基準マーカー等）も存在記録として追加
    for tag in tagElements.keys where fieldSet[tag] == nil {
        fieldSet[tag] = FieldValue(current: nil, prior: nil)
    }
    return fieldSet
}

/// XbrlTagElements から Instant（残高）コンテキストを正規化して FieldSet を返す。
func fieldSetFromInstant(
    _ tagElements: XbrlTagElements,
    financialTags: Set<String>? = nil,
    ifrsReferenceFilerFallback: Bool = false
) -> FieldSet {
    var fieldSet = normalizeConsolidatedInstant(tagElements)

    let check = financialTags.map { ft in tagElements.filter { ft.contains($0.key) } } ?? tagElements
    if !ContextHelpers.hasNonConsolidatedContexts(
        check, ifrsReferenceFilerFallback: ifrsReferenceFilerFallback)
    {
        let ncSet = normalizeNonConsolidatedInstant(tagElements)
        for (tag, fv) in ncSet where fieldSet[tag] == nil {
            fieldSet[tag] = fv
        }
    }
    return fieldSet
}

/// XbrlTagElements から非連結 Instant コンテキストのみを正規化して FieldSet を返す。
/// 連結の当期値が空（xsi:nil）で前期値だけ残る提出者の非連結フォールバック（従業員数）に使用する。
func fieldSetFromNonConsolidatedInstant(_ tagElements: XbrlTagElements) -> FieldSet {
    normalizeNonConsolidatedInstant(tagElements)
}

/// XbrlTagElements から非連結 Duration コンテキストのみを正規化して FieldSet を返す。
/// 自己株式取得の非連結フォールバック解決に使用する。
func fieldSetFromNonConsolidatedDuration(_ tagElements: XbrlTagElements) -> FieldSet {
    normalizeNonConsolidatedDuration(tagElements)
}

/// IFRS株主資本等変動計算書の親会社帰属持分コンテキストから FieldSet を返す。
/// 配当金・自己株式取得の親会社帰属分（NCI除外）の抽出に使用する。
func fieldSetFromIFRSEquityAttributable(_ tagElements: XbrlTagElements) -> FieldSet {
    let currentCtx = "CurrentYearDuration_EquityAttributableToOwnersOfParentIFRSMember"
    let priorCtx = "Prior1YearDuration_EquityAttributableToOwnersOfParentIFRSMember"
    var fieldSet: FieldSet = [:]
    for (tag, ctxMap) in tagElements {
        let current = ctxMap[currentCtx]
        let prior = ctxMap[priorCtx]
        if current != nil || prior != nil {
            fieldSet[tag] = FieldValue(current: current, prior: prior)
        }
    }
    return fieldSet
}

// MARK: - Normalization (private)

/// パターン優先順（配列順）と辞書順で決定的にコンテキスト値を選ぶ。
private func exactContextValue(in ctxMap: [String: Double], patterns: [String]) -> Double? {
    for pattern in patterns where ctxMap[pattern] != nil {
        return ctxMap[pattern]
    }
    return nil
}

private func firstMatchingContextValue(
    in ctxMap: [String: Double],
    patterns: [String],
    predicate: (String) -> Bool
) -> Double? {
    for pattern in patterns {
        for key in ctxMap.keys.sorted() where key.contains(pattern) && predicate(key) {
            return ctxMap[key]
        }
    }
    return nil
}

private func normalizeConsolidated(
    _ tagElements: XbrlTagElements,
    exactCurrent: [String],
    exactPrior: [String],
    isCurrent: (String) -> Bool,
    isPrior: (String) -> Bool
) -> FieldSet {
    var fieldSet: FieldSet = [:]
    for (tag, ctxMap) in tagElements {
        var current = exactContextValue(in: ctxMap, patterns: exactCurrent)
        var prior = exactContextValue(in: ctxMap, patterns: exactPrior)

        if current == nil {
            current = firstMatchingContextValue(in: ctxMap, patterns: exactCurrent, predicate: isCurrent)
        }
        if prior == nil {
            prior = firstMatchingContextValue(in: ctxMap, patterns: exactPrior, predicate: isPrior)
        }

        if current != nil || prior != nil {
            fieldSet[tag] = FieldValue(current: current, prior: prior)
        }
    }
    return fieldSet
}

private func normalizeNonConsolidated(
    _ tagElements: XbrlTagElements,
    exactCurrent: [String],
    exactPrior: [String],
    isCurrent: (String) -> Bool,
    isPrior: (String) -> Bool
) -> FieldSet {
    var fieldSet: FieldSet = [:]
    for (tag, ctxMap) in tagElements {
        var current: Double?
        var prior: Double?

        for key in ctxMap.keys.sorted() {
            let val = ctxMap[key]!
            if isCurrent(key) {
                if isPureNonConsolidated(key, patterns: exactCurrent) {
                    current = val
                } else if current == nil {
                    current = val
                }
            } else if isPrior(key) {
                if isPureNonConsolidated(key, patterns: exactPrior) {
                    prior = val
                } else if prior == nil {
                    prior = val
                }
            }
        }

        if current != nil || prior != nil {
            fieldSet[tag] = FieldValue(current: current, prior: prior)
        }
    }
    return fieldSet
}

private func isPureNonConsolidated(_ ctx: String, patterns: [String]) -> Bool {
    return patterns.contains(where: {
        ctx == "\($0)_NonConsolidatedMember" || ctx == "\($0)_NonConsolidated"
    })
}

private func exactPureNonConsolidatedValue(
    in ctxMap: [String: Double], patterns: [String]
) -> Double? {
    for pattern in patterns {
        if let value = ctxMap["\(pattern)_NonConsolidatedMember"]
            ?? ctxMap["\(pattern)_NonConsolidated"]
        {
            return value
        }
    }
    return nil
}

private func mergeMissingPnLFromPureNonConsolidatedDuration(
    into fieldSet: inout FieldSet,
    from tagElements: XbrlTagElements
) {
    // タグ単位ではなく Extractor スロット単位。連結 `RevenueIFRS` がある期に
    // `NetSalesIFRS` の NC を入れると、候補順で親会社売上が勝つ。
    for slot in Xbrl.summaryIfrsPnLSlots {
        let hasConsolidatedCurrent = slot.contains { tag in fieldSet[tag]?.current != nil }
        let hasConsolidatedPrior = slot.contains { tag in fieldSet[tag]?.prior != nil }
        guard !hasConsolidatedCurrent || !hasConsolidatedPrior else { continue }
        for tag in slot {
            guard let ctxMap = tagElements[tag] else { continue }
            let ncCurrent = exactPureNonConsolidatedValue(
                in: ctxMap, patterns: Xbrl.durationContextPatterns)
            let ncPrior = exactPureNonConsolidatedValue(
                in: ctxMap, patterns: Xbrl.priorDurationContextPatterns)
            guard ncCurrent != nil || ncPrior != nil else { continue }
            var fv = fieldSet[tag] ?? FieldValue(current: nil, prior: nil)
            if !hasConsolidatedCurrent, fv.current == nil { fv.current = ncCurrent }
            if !hasConsolidatedPrior, fv.prior == nil { fv.prior = ncPrior }
            if fv.current != nil || fv.prior != nil {
                fieldSet[tag] = fv
            }
        }
    }
}

private func normalizeConsolidatedDuration(_ tagElements: XbrlTagElements) -> FieldSet {
    normalizeConsolidated(
        tagElements,
        exactCurrent: Xbrl.durationContextPatterns,
        exactPrior: Xbrl.priorDurationContextPatterns,
        isCurrent: ContextHelpers.isConsolidatedDuration,
        isPrior: ContextHelpers.isConsolidatedPriorDuration
    )
}

private func normalizeNonConsolidatedDuration(_ tagElements: XbrlTagElements) -> FieldSet {
    normalizeNonConsolidated(
        tagElements,
        exactCurrent: Xbrl.durationContextPatterns,
        exactPrior: Xbrl.priorDurationContextPatterns,
        isCurrent: ContextHelpers.isNonConsolidatedDuration,
        isPrior: ContextHelpers.isNonConsolidatedPriorDuration
    )
}

private func normalizeConsolidatedInstant(_ tagElements: XbrlTagElements) -> FieldSet {
    normalizeConsolidated(
        tagElements,
        exactCurrent: Xbrl.instantContextPatterns,
        exactPrior: Xbrl.priorInstantContextPatterns,
        isCurrent: ContextHelpers.isConsolidatedInstant,
        isPrior: ContextHelpers.isConsolidatedPriorInstant
    )
}

private func normalizeNonConsolidatedInstant(_ tagElements: XbrlTagElements) -> FieldSet {
    normalizeNonConsolidated(
        tagElements,
        exactCurrent: Xbrl.instantContextPatterns,
        exactPrior: Xbrl.priorInstantContextPatterns,
        isCurrent: ContextHelpers.isNonConsolidatedInstant,
        isPrior: ContextHelpers.isNonConsolidatedPriorInstant
    )
}

// MARK: - Resolution Functions

/// 候補タグを優先順に試し、current/prior いずれかが存在する最初のタグを返す。
func resolveItem(_ fieldSet: FieldSet, tags: [String]) -> ResolvedItem {
    for tag in tags {
        if let fv = fieldSet[tag], fv.current != nil || fv.prior != nil {
            return ResolvedItem(tag: tag, current: fv.current, prior: fv.prior)
        }
    }
    return ResolvedItem(tag: nil, current: nil, prior: nil)
}

/// current 値があるタグを優先。なければ prior のみのタグを返す。
func resolveItemPreferCurrent(_ fieldSet: FieldSet, tags: [String]) -> ResolvedItem {
    var fallback: ResolvedItem? = nil
    for tag in tags {
        if let fv = fieldSet[tag] {
            if fv.current != nil {
                return ResolvedItem(tag: tag, current: fv.current, prior: fv.prior)
            }
            if fallback == nil && fv.prior != nil {
                fallback = ResolvedItem(tag: tag, current: nil, prior: fv.prior)
            }
        }
    }
    return fallback ?? ResolvedItem(tag: nil, current: nil, prior: nil)
}

/// Summary 売上。`netSalesTags` の先勝ち。合計タグがあればそれを使う。
/// 先勝ちが業種別内訳で、同一グループに2つ以上の値があるときだけ合算する。
/// 本表に営業収益合計があり、それが売上高＋営業収入等の内訳の和に一致するときは
/// 合計を使う（`NetSales` が `OperatingRevenue1` より先に並ぶため）。
func resolveNetSales(_ fieldSet: FieldSet) -> ResolvedItem {
    if let total = operatingRevenueTotalIfEqualsComponents(fieldSet) {
        return total
    }
    let current = resolveItemPreferCurrent(fieldSet, tags: Xbrl.netSalesTags)
    guard let tag = current.tag,
        let group = Xbrl.operatingRevenueSplitGroups.first(where: { $0.contains(tag) })
    else {
        return current
    }
    let currentCount = group.filter { fieldSet[$0]?.current != nil }.count
    let priorCount = group.filter { fieldSet[$0]?.prior != nil }.count
    guard currentCount >= 2 || priorCount >= 2 else {
        return current
    }
    return resolveAggregate(fieldSet, componentTagLists: group.map { [$0] })
}

/// 営業収益合計が、FieldSet 上の内訳のうち 2 つ以上の和に百万円丸めで一致するとき合計を返す。
/// 入れ子（営業収入合計とその子）は全タグ加算だと二重計上になるので、一致する部分集合を探す。
/// 一致しない・内訳が1つ以下のときは nil（先勝ちの `NetSales` 等を残す）。
func operatingRevenueTotalIfEqualsComponents(_ fieldSet: FieldSet) -> ResolvedItem? {
    guard let totalFV = fieldSet[Xbrl.operatingRevenueTotalTag],
        totalFV.current != nil || totalFV.prior != nil
    else { return nil }

    let present = Array(Xbrl.operatingRevenueTotalComponentTags.filter { tag in
        guard let fv = fieldSet[tag] else { return false }
        return fv.current != nil || fv.prior != nil
    }).sorted()
    guard present.count >= 2 else { return nil }

    func pickCurrent(_ fv: FieldValue) -> Double? { fv.current }
    func pickPrior(_ fv: FieldValue) -> Double? { fv.prior }

    if let current = totalFV.current {
        guard componentSubsetSums(to: current, tags: present, fieldSet: fieldSet, pick: pickCurrent)
        else { return nil }
    } else if let prior = totalFV.prior {
        guard componentSubsetSums(to: prior, tags: present, fieldSet: fieldSet, pick: pickPrior)
        else { return nil }
    } else {
        return nil
    }

    return ResolvedItem(
        tag: Xbrl.operatingRevenueTotalTag,
        current: totalFV.current,
        prior: totalFV.prior
    )
}

/// `tags` のうち 2 つ以上の部分集合が `total` に一致するか。
/// 各開示値は百万円丸めなので、許容は `1百万円 × 選んだ内訳数`。
func componentSubsetSums(
    to total: Double, tags: [String], fieldSet: FieldSet, pick: (FieldValue) -> Double?
) -> Bool {
    let values = tags.compactMap { tag -> Double? in
        fieldSet[tag].flatMap(pick)
    }
    guard values.count >= 2 else { return false }
    let n = values.count
    for mask in 1..<(1 << n) {
        var count = 0
        var sum = 0.0
        for i in 0..<n where (mask & (1 << i)) != 0 {
            count += 1
            sum += values[i]
        }
        guard count >= 2 else { continue }
        let tolerance = Financial.millionYen * Double(count)
        if abs(sum - total) <= tolerance { return true }
    }
    return false
}

/// 複数コンポーネントを積み上げ合算する。
/// componentTagLists: [[候補タグ]] - 各要素が1コンポーネント
func resolveAggregate(_ fieldSet: FieldSet, componentTagLists: [[String]]) -> ResolvedItem {
    var currentTotal = 0.0
    var priorTotal = 0.0
    var currentFound = false
    var priorFound = false
    var tagsUsed: [String] = []

    for candidateTags in componentTagLists {
        let item = resolveItem(fieldSet, tags: candidateTags)
        if let t = item.tag { tagsUsed.append(t) }
        if let c = item.current { currentTotal += c; currentFound = true }
        if let p = item.prior { priorTotal += p; priorFound = true }
    }

    return ResolvedItem(
        tag: tagsUsed.isEmpty ? nil : tagsUsed.joined(separator: "+"),
        current: currentFound ? currentTotal : nil,
        prior: priorFound ? priorTotal : nil
    )
}

/// minuend − subtrahend で値を導出する。
func deriveSubtraction(_ fieldSet: FieldSet, minuendTags: [String], subtrahendTags: [String]) -> ResolvedItem {
    let m = resolveItem(fieldSet, tags: minuendTags)
    let s = resolveItem(fieldSet, tags: subtrahendTags)
    let current: Double? = m.current != nil && s.current != nil ? m.current! - s.current! : nil
    let prior: Double? = m.prior != nil && s.prior != nil ? m.prior! - s.prior! : nil
    let tag: String? = (m.tag != nil && s.tag != nil) ? "\(m.tag!)-\(s.tag!)" : nil
    return ResolvedItem(tag: tag, current: current, prior: prior)
}
