import Foundation

// MARK: - 上期（H1）の売上高・純利益

/// 半期報告書(160)・第2四半期報告書(140)の XBRL から、上期（期首から6か月の累計）の
/// 売上高と純利益だけを読む。業績カードの通期棒を上期・下期に分けるための値で、
/// 他の項目は読まない。
///
/// 当期の累計コンテキスト（160 は `InterimDuration`、140 は `CurrentYTDDuration`）だけを残すので、
/// 前年同期・第2四半期の3か月（`CurrentQuarterDuration`）・前期通期は拾わない。
/// 売上高・純利益のタグ順は通期の Summary と同じ（`Xbrl.netSalesTags` / `Xbrl.netProfitTags`。
/// 純利益は親会社株主に帰属する額が先。US-GAAP は経営指標等の要約タグ）。決定論のみ。
enum FirstHalfIncomeResolver {
    /// 抽出結果。金額は円（通貨の基本単位）。
    struct Values: Equatable, Sendable {
        var sales: Double?
        var netProfit: Double?
    }

    /// 書類種別ごとに当期の上期累計として読むコンテキスト（優先順）。
    static func currentContexts(docTypeCode: String) -> [String] {
        docTypeCode == Api.docTypeQuarterlyReport
            ? ["CurrentYTDDuration", "InterimDuration"]
            : ["InterimDuration", "CurrentYTDDuration"]
    }

    static func resolve(xbrlDir: URL, docTypeCode: String) -> Values {
        resolve(
            tagElements: XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false),
            docTypeCode: docTypeCode)
    }

    static func resolve(tagElements: XbrlTagElements, docTypeCode: String) -> Values {
        guard !tagElements.isEmpty else { return Values() }
        let currentOnly = currentPeriodElements(tagElements, docTypeCode: docTypeCode)
        guard !currentOnly.isEmpty else { return Values() }
        let fieldSet = fieldSetFromDuration(currentOnly, fillMissingIfrsPnLFromNonConsolidated: true)
        let income = IncomeStatementExtractor.extract(
            fieldSet: fieldSet, accountingStandard: detectAccountingStandard(tagElements))
        var sales = income.sales
        if sales == nil {
            sales = NetRevenueExtractor.extract(fieldSet: fieldSet).netRevenue
        }
        return Values(sales: sales, netProfit: income.netProfit)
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

// MARK: - 通期行への付与

/// 決算期の期首〜期末が 12 か月（52・53 週決算を含む）か。決算期変更の年は上期を付けない。
func isTwelveMonthFiscalPeriod(start: String?, end: String?) -> Bool {
    guard let start = parseDateString(start), let end = parseDateString(end) else { return false }
    guard let days = utcCalendar.dateComponents([.day], from: start, to: end).day else { return false }
    return (357...372).contains(days)
}

/// 上期の値を通期行へ付け、最新の通期より後の年度の上期（あれば）を返す。
///
/// - 通期行には、同じ `fy_end` の上期を付ける。`fullYearFyEnds`（12 か月の年度）に無い年は付けない。
/// - 売上高は 0 より大きく、通期の売上高以下のときだけ採る（定義の食い違いを表示しない）。
/// - 最新の通期より後の年度の上期は、最も新しいもの 1 件だけを返す（売上高が 0 以下なら売上高は nil）。
func applyFirstHalfIncome(
    _ firstHalves: [FirstHalfIncome],
    to years: inout [YearEntry],
    fullYearFyEnds: Set<String>
) -> FirstHalfIncome? {
    var byFyEnd: [String: FirstHalfIncome] = [:]
    for half in firstHalves where byFyEnd[half.fyEnd] == nil {
        byFyEnd[half.fyEnd] = half
    }
    for index in years.indices {
        guard let fyEnd = years[index].fyEnd, fullYearFyEnds.contains(fyEnd),
            let half = byFyEnd[fyEnd]
        else { continue }
        let fullYearSales = years[index].rawData.sales
        years[index].rawData.h1Sales = firstHalfSales(half.sales, fullYearSales: fullYearSales)
        years[index].rawData.h1NP = half.netProfit
        if years[index].rawData.h1Sales != nil || years[index].rawData.h1NP != nil {
            years[index].rawData.h1DocID = half.docID
        }
    }
    let newestFullYear = years.compactMap(\.fyEnd).max() ?? ""
    guard var latest = byFyEnd.values.filter({ $0.fyEnd > newestFullYear })
        .max(by: { $0.fyEnd < $1.fyEnd })
    else { return nil }
    latest.sales = firstHalfSales(latest.sales, fullYearSales: nil)
    guard latest.sales != nil || latest.netProfit != nil else { return nil }
    return latest
}

private func firstHalfSales(_ sales: Double?, fullYearSales: Double?) -> Double? {
    guard let sales, sales > 0 else { return nil }
    if let fullYearSales, sales > fullYearSales { return nil }
    return sales
}
