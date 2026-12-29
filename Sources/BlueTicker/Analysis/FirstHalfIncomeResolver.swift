import Foundation

// MARK: - 上期（H1）の売上高・営業利益・純利益

/// 半期報告書(160)・第2四半期報告書(140)の XBRL から、上期（期首から6か月の累計）の
/// 売上高・営業利益・純利益だけを読む。業績カードの通期棒を上期・下期に分けるための値で、
/// 他の項目は読まない。
///
/// 当期の累計コンテキスト（160 は `InterimDuration`、140 は `CurrentYTDDuration`）だけを残すので、
/// 前年同期・第2四半期の3か月（`CurrentQuarterDuration`）・前期通期は拾わない。
/// 売上高・純利益のタグ順は通期の Summary と同じ（`Xbrl.netSalesTags` / `Xbrl.netProfitTags`。
/// 純利益は親会社株主に帰属する額が先。US-GAAP は経営指標等の要約タグ）。
/// 営業利益は通期と同じ `OperatingProfitExtractor`（直接タグ、無ければ売上総利益 − 販管費などの計算）。
/// 経常利益・事業利益・業務純益に落ちる会社は通期と定義がそろわないので読まない（null）。決定論のみ。
enum FirstHalfIncomeResolver {
    /// 抽出結果。金額は円（通貨の基本単位）。
    struct Values: Equatable, Sendable {
        var sales: Double?
        /// 「営業利益」として読めたときだけ（経常利益・事業利益などのフォールバックは入れない）。
        var operatingProfit: Double?
        var netProfit: Double?
        /// 上期累計の金額の通貨（ISO 4217）。通期と違う通貨の値は付けない。読めなければ nil。
        var currency: String? = nil
    }

    /// 書類種別ごとに当期の上期累計として読むコンテキスト（優先順）。
    static func currentContexts(docTypeCode: String) -> [String] {
        docTypeCode == Api.docTypeQuarterlyReport
            ? ["CurrentYTDDuration", "InterimDuration"]
            : ["InterimDuration", "CurrentYTDDuration"]
    }

    static func resolve(xbrlDir: URL, docTypeCode: String) -> Values {
        let facts = XBRLUtils.collectAllNumericFacts(in: xbrlDir, nilAsZero: false)
        var values = resolve(
            tagElements: XBRLUtils.factIndexToNumericElements(facts), docTypeCode: docTypeCode)
        values.currency = currency(facts: facts, docTypeCode: docTypeCode)
        return values
    }

    /// 上期累計コンテキストの金額 fact で最も多い通貨（1株当たり金額は数えない）。
    static func currency(facts: XbrlFactIndex, docTypeCode: String) -> String? {
        let contexts = currentContexts(docTypeCode: docTypeCode)
        let targets = Set(contexts + contexts.map { $0 + "_NonConsolidatedMember" })
        var counts: [String: Int] = [:]
        for ctxMap in facts.values {
            for (ctx, fact) in ctxMap where targets.contains(ctx) {
                guard !AmountUnit.isPerShare(unitRef: fact.unitRef),
                    let currency = AmountUnit.currency(unitRef: fact.unitRef)
                else { continue }
                counts[currency, default: 0] += 1
            }
        }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    static func resolve(tagElements: XbrlTagElements, docTypeCode: String) -> Values {
        guard !tagElements.isEmpty else { return Values() }
        let currentOnly = currentPeriodElements(tagElements, docTypeCode: docTypeCode)
        guard !currentOnly.isEmpty else { return Values() }
        let fieldSet = fieldSetFromDuration(currentOnly, fillMissingIfrsPnLFromNonConsolidated: true)
        let accountingStandard = detectAccountingStandard(tagElements)
        let income = IncomeStatementExtractor.extract(
            fieldSet: fieldSet, accountingStandard: accountingStandard)
        var sales = income.sales
        if sales == nil {
            sales = NetRevenueExtractor.extract(fieldSet: fieldSet).netRevenue
        }
        return Values(
            sales: sales,
            operatingProfit: operatingProfit(fieldSet: fieldSet, accountingStandard: accountingStandard),
            netProfit: income.netProfit)
    }

    /// 上期の営業利益。通期の「営業利益」と同じ求め方のときだけ値を返す。
    /// US-GAAP は通期が HTML の営業利益行を読むが、上期は XBRL の営業利益タグ（要約を含む）を読む。
    static func operatingProfit(fieldSet: FieldSet, accountingStandard: String) -> Double? {
        guard !Xbrl.isInsuranceFiling(fieldSet) else { return nil }
        if accountingStandard == "US-GAAP" {
            return resolveItem(fieldSet, tags: Xbrl.operatingProfitDirectTags).current
        }
        let result = OperatingProfitExtractor.extract(
            fieldSet: fieldSet, accountingStandard: accountingStandard)
        guard result.method != "ordinary_income", result.label == firstHalfOperatingProfitLabel
        else { return nil }
        return result.operatingProfit
    }

    /// 上期累計コンテキストの fact だけを、通期の当期コンテキスト名へ付け替えて返す。
    /// 付け替えにより既存の Summary 正規化（`fieldSetFromDuration`）をそのまま使える。
    /// 連結（メンバー無し）と `_NonConsolidatedMember` だけを残し、他の次元メンバーは落とす。
    static func currentPeriodElements(
        _ tagElements: XbrlTagElements, docTypeCode: String
    ) -> XbrlTagElements {
        let contexts = currentContexts(docTypeCode: docTypeCode)
        let target = "CurrentYearDuration"
        let nonConsolidated = "_NonConsolidatedMember"
        var out: XbrlTagElements = [:]
        for (tag, ctxMap) in tagElements {
            var picked: [String: Double] = [:]
            if let ctx = contexts.first(where: { ctxMap[$0] != nil }) {
                picked[target] = ctxMap[ctx]
            }
            if let ctx = contexts.first(where: { ctxMap[$0 + nonConsolidated] != nil }) {
                picked[target + nonConsolidated] = ctxMap[ctx + nonConsolidated]
            }
            if !picked.isEmpty { out[tag] = picked }
        }
        return out
    }
}

// MARK: - 書類ごとの付与（financials-h1 取り込み）

/// 決算期の期首〜期末が 12 か月（52・53 週決算を含む）か。決算期変更の年は上期を付けない。
func isTwelveMonthFiscalPeriod(start: String?, end: String?) -> Bool {
    guard let start = parseDateString(start), let end = parseDateString(end) else { return false }
    guard let days = utcCalendar.dateComponents([.day], from: start, to: end).day else { return false }
    return (357...372).contains(days)
}

/// 上期の書類の候補（`edinet_documents` の 1 行）。半期報告書(160)と第2四半期報告書(140)。
public struct FirstHalfFiling: Sendable, Equatable {
    public let docID: String
    public let docTypeCode: String
    public let periodStart: String?
    public let periodEnd: String?
    public let submitDateTime: String
    public let docDescription: String?

    public init(
        docID: String, docTypeCode: String, periodStart: String?, periodEnd: String?,
        submitDateTime: String, docDescription: String?
    ) {
        self.docID = docID
        self.docTypeCode = docTypeCode
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.submitDateTime = submitDateTime
        self.docDescription = docDescription
    }
}

/// 格納行のうち、上期の付与に要る部分（年度の fy_end と読んだ上期の書類、封筒の `latest_h1` の書類）。
/// 本番は JSONB から SQL で射影し、行全体（`response`）を毎回は読まない。
public struct StoredFirstHalfState: Sendable, Equatable {
    public struct Year: Sendable, Equatable {
        public let fyEnd: String
        public let h1DocID: String?
        public init(fyEnd: String, h1DocID: String?) {
            self.fyEnd = fyEnd
            self.h1DocID = h1DocID
        }
    }
    public let years: [Year]
    public let latestDocID: String?

    public init(years: [Year], latestDocID: String?) {
        self.years = years
        self.latestDocID = latestDocID
    }
}

/// 上期の書類 1 件の読み取り結果。金額は円。読めた値が無ければすべて nil（書類は読めた）。
public enum FirstHalfIncomeReadResult: Sendable, Equatable {
    case values(sales: Double?, operatingProfit: Double? = nil, netProfit: Double?, currency: String? = nil)
    /// ダウンロードできなかった（次回また読む）。
    case failed
}

/// 読む上期の書類 1 件と、付ける先（年度の fy_end。`isLatest` は最新の通期より後の年度＝封筒の `latest_h1`）。
public struct FirstHalfTarget: Sendable, Equatable {
    public let fyEnd: String
    public let isLatest: Bool
    public let filing: FirstHalfFiling
}

/// 格納行の年度と書類一覧から、まだ読んでいない上期の書類を年度ごとに選ぶ。
///
/// - 対象は格納済みの新しい `Api.firstHalfFullYears` 年度のうち 12 か月の年度と、最新の通期の翌年度。
///   期首は有報(120)の period_start（`annualPeriodStarts`: fy_end → 期首）から取る。期首が分からない年度は外す。
/// - 半期報告書(160): period_start が期首で、period_end が通期期末か上期末（EDINET の揺れ）。
///   第2四半期報告書(140): period_end が上期末で、概要に「第2四半期」（回次なしの素の「四半期報告書」も可）。訂正・補正は使わない。
///   同じ年度に複数あれば提出の新しいもの。
/// - その書類を既に読んだ年度（`h1_doc_id` / `latest_h1.doc_id` が同じ）は外す。
public func firstHalfTargets(
    stored: StoredFirstHalfState, annualPeriodStarts: [String: String], filings: [FirstHalfFiling]
) -> [FirstHalfTarget] {
    let years = stored.years
        .map { (fyEnd: String($0.fyEnd.prefix(10)), docID: $0.h1DocID) }
        .filter { !$0.fyEnd.isEmpty }
        .sorted { $0.fyEnd > $1.fyEnd }
    guard let newest = years.first else { return [] }

    var periods: [(start: Date, end: Date, isLatest: Bool, applied: String?)] = []
    for year in years.prefix(Api.firstHalfFullYears) {
        guard let startString = annualPeriodStarts[year.fyEnd],
            isTwelveMonthFiscalPeriod(start: startString, end: year.fyEnd),
            let start = parseDateString(startString), let end = parseDateString(year.fyEnd)
        else { continue }
        periods.append((start, end, false, year.docID))
    }
    if let newestEnd = parseDateString(newest.fyEnd),
        let nextStart = utcCalendar.date(byAdding: .day, value: 1, to: newestEnd),
        let nextEnd = utcCalendar.date(byAdding: .year, value: 1, to: newestEnd)
    {
        periods.append((nextStart, nextEnd, true, stored.latestDocID))
    }

    var targets: [FirstHalfTarget] = []
    for period in periods {
        guard let halfEndDate = utcCalendar.date(byAdding: .month, value: 6, to: period.start)
            .flatMap({ utcCalendar.date(byAdding: .day, value: -1, to: $0) })
        else { continue }
        let start = formatDateString(period.start)
        let end = formatDateString(period.end)
        let halfEnd = formatDateString(halfEndDate)
        let matching = filings.filter {
            isFirstHalfFiling($0, fiscalYearStart: start, fiscalYearEnd: end, halfEnd: halfEnd)
        }
        guard let chosen = matching.max(by: { $0.submitDateTime < $1.submitDateTime }),
            chosen.docID != period.applied
        else { continue }
        targets.append(FirstHalfTarget(fyEnd: end, isLatest: period.isLatest, filing: chosen))
    }
    return targets
}

/// 第2四半期報告書(140)の概要か。「第2四半期」を含むもの、または回次を書かない素の「四半期報告書」
/// （三菱商事など一部の会社の EDINET 概要）。素の概要は period_end が上期末であることと合わせて使う。
/// 「第1四半期」「第3四半期」を含むものは除く。
public func isSecondQuarterDescription(_ description: String) -> Bool {
    if description.contains("第2四半期") { return true }
    return !description.contains("第1四半期") && !description.contains("第3四半期")
}

/// その年度の上期の書類か（`EdinetDiscovery.findHalfReportForFy` と同じ判定。提出時期の窓は見ない）。
func isFirstHalfFiling(
    _ filing: FirstHalfFiling, fiscalYearStart: String, fiscalYearEnd: String, halfEnd: String
) -> Bool {
    let description = filing.docDescription ?? ""
    guard !description.contains("訂正"), !description.contains("補正") else { return false }
    let periodStart = String((filing.periodStart ?? "").prefix(10))
    let periodEnd = String((filing.periodEnd ?? "").prefix(10))
    switch filing.docTypeCode {
    case Api.docTypeHalfYearReport:
        guard !periodStart.isEmpty || !periodEnd.isEmpty else { return false }
        if !periodEnd.isEmpty && periodEnd != fiscalYearEnd && periodEnd != halfEnd { return false }
        if !periodStart.isEmpty && periodStart != fiscalYearStart { return false }
        return true
    case Api.docTypeQuarterlyReport:
        return periodEnd == halfEnd && isSecondQuarterDescription(description)
    default:
        return false
    }
}

extension FinancialsResponse {
    /// 上期の書類 1 件の読み取り結果（円）を、年度の `h1_*` か封筒の `latest_h1` へ付ける。
    /// 通期の値・他の年度には触れない。読めた値が無くても `h1_doc_id`（`latest_h1.doc_id`）は
    /// 記録し、同じ書類を次回また読まない。
    ///
    /// - 売上高は 0 より大きく、通期の売上高以下のときだけ採る（定義の食い違いを表示しない）。
    /// - 営業利益は、その年度（`latest_h1` は最新の通期）の営業利益が「営業利益」のときだけ採る
    ///   （銀行の業務純益・経常利益・事業利益の会社は通期と定義がそろわない）。
    /// - `latest_h1` は最新の通期より後の年度のときだけ置く。
    /// - 書類の通貨が通期の年度（`latest_h1` は最新の通期）の通貨と違うときは、金額を付けない
    ///   （6269 の 2021 年第2四半期は円建て、通期はドル建て）。
    public mutating func applyFirstHalf(
        _ target: FirstHalfTarget, sales: Double?, operatingProfit: Double? = nil, netProfit: Double?,
        currency: String? = nil
    ) {
        var sales = sales
        var operatingProfit = operatingProfit
        var netProfit = netProfit
        let fullYear =
            target.isLatest
            ? years.max { ($0.fyEnd ?? "") < ($1.fyEnd ?? "") }
            : years.first { ($0.fyEnd ?? "").hasPrefix(target.fyEnd) }
        if let currency, let fullYear, currency != (fullYear.currency ?? AmountUnit.jpy) {
            (sales, operatingProfit, netProfit) = (nil, nil, nil)
        }
        let salesMillions = sales.map { $0 / Financial.millionYen }
        let operatingProfitMillions = operatingProfit.map { $0 / Financial.millionYen }
        let netProfitMillions = netProfit.map { $0 / Financial.millionYen }
        if target.isLatest {
            guard target.fyEnd > (newestFiscalYearEnd?.fyEnd ?? "") else { return }
            let newestYear = years.max { ($0.fyEnd ?? "") < ($1.fyEnd ?? "") }
            latestFirstHalf = FirstHalfIncome(
                fyEnd: target.fyEnd, docID: target.filing.docID,
                sales: firstHalfSales(salesMillions, fullYearSales: nil),
                operatingProfit: firstHalfOperatingProfit(operatingProfitMillions, fullYear: newestYear),
                netProfit: netProfitMillions)
            return
        }
        guard let index = years.firstIndex(where: { ($0.fyEnd ?? "").hasPrefix(target.fyEnd) }) else {
            return
        }
        years[index].h1Sales = firstHalfSales(salesMillions, fullYearSales: years[index].sales)
        years[index].h1OperatingProfit = firstHalfOperatingProfit(
            operatingProfitMillions, fullYear: years[index])
        years[index].h1NetProfit = netProfitMillions
        years[index].h1DocId = target.filing.docID
    }

    /// 通期を組み立てた行（全組立・新しい有報の年度だけを足す差分とも）へ、格納行の上期を引き継ぐ
    /// （通期の組み立てでは上期の書類を読まない）。同じ fy_end の年度の `h1_*` を残し、`latest_h1` は
    /// なお最新の通期より後なら残す。`latest_h1` の年度が通期になったら、その年度の上期へ移す。
    public mutating func carryOverFirstHalf(from stored: FinancialsResponse?) {
        let newest = newestFiscalYearEnd?.fyEnd ?? ""
        // 差分組立は格納行を土台にするので、通期になった年度の latest_h1 が残っていれば外す。
        if let own = latestFirstHalf, own.fyEnd <= newest { latestFirstHalf = nil }
        guard let stored else { return }
        var storedByFyEnd: [String: FinancialsYear] = [:]
        for year in stored.years {
            guard let fyEnd = year.fyEnd, year.h1DocId != nil else { continue }
            storedByFyEnd[String(fyEnd.prefix(10))] = year
        }
        for index in years.indices {
            guard let fyEnd = years[index].fyEnd, let old = storedByFyEnd[String(fyEnd.prefix(10))]
            else { continue }
            years[index].h1Sales = firstHalfSales(old.h1Sales, fullYearSales: years[index].sales)
            years[index].h1OperatingProfit = firstHalfOperatingProfit(
                old.h1OperatingProfit, fullYear: years[index])
            years[index].h1NetProfit = old.h1NetProfit
            years[index].h1DocId = old.h1DocId
        }
        guard let latest = stored.latestFirstHalf else { return }
        if latest.fyEnd > newest {
            latestFirstHalf = latest
        } else if let index = years.firstIndex(where: { ($0.fyEnd ?? "").hasPrefix(latest.fyEnd) }),
            years[index].h1DocId == nil
        {
            years[index].h1Sales = firstHalfSales(latest.sales, fullYearSales: years[index].sales)
            years[index].h1OperatingProfit = firstHalfOperatingProfit(
                latest.operatingProfit, fullYear: years[index])
            years[index].h1NetProfit = latest.netProfit
            years[index].h1DocId = latest.docID
        }
    }

    /// 上期の付与に要る部分の射影（SQL 射影の無い DB 用と、テストのオラクル）。
    public var firstHalfState: StoredFirstHalfState {
        StoredFirstHalfState(
            years: years.compactMap { year in
                year.fyEnd.map { StoredFirstHalfState.Year(fyEnd: $0, h1DocID: year.h1DocId) }
            },
            latestDocID: latestFirstHalf?.docID)
    }
}

private func firstHalfSales(_ sales: Double?, fullYearSales: Double?) -> Double? {
    guard let sales, sales > 0 else { return nil }
    if let fullYearSales, sales > fullYearSales { return nil }
    return sales
}

/// 上期の営業利益として採るラベル（通期の `op_label`。旧格納行の nil も営業利益として扱う）。
let firstHalfOperatingProfitLabel = "営業利益"

/// 通期の営業利益が「営業利益」の年度（値があり、ラベルが営業利益か未記録）のときだけ上期の営業利益を残す。
private func firstHalfOperatingProfit(_ value: Double?, fullYear: FinancialsYear?) -> Double? {
    guard let value, let fullYear, fullYear.operatingProfit != nil,
        (fullYear.opLabel ?? firstHalfOperatingProfitLabel) == firstHalfOperatingProfitLabel
    else { return nil }
    return value
}
