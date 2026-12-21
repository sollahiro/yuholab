// 現金増減のブリッジ（waterfall）の材料と、配当・自己株式取得の行の読み取り。正本は statement の CF 本表行。
//
// cfo + cfi + 財務CF → 換算差額 → その他 → 現金増減。営業・投資・財務の3区分の外にある行は、
// 換算差額を除いて「その他」（`other_cash_change`）にまとめる。
// 配当（`dividend_paid_cf`）と自己株式の取得（`buyback_cf`）は、標準タグで取れないときだけ財務CFの行を
// 標準タグ → ラベルの決まりで読む（会社拡張タグ・US-GAAP の行見出し）。

import Foundation

/// 財務CFの行のうち読み取る区分。
enum CashFlowFinancingRole: Sendable {
    /// 親会社株主への配当金の支払。
    case dividendParent
    /// 自己株式の取得による支出。取得と処分を純額で 1 行にした書類はその行。処分による収入・子会社が持つ
    /// 自己株式の取得は含めない。
    case buyback
}

/// 現金増減の材料（円・CF の符号。収入が正、支出が負）。
struct CashAllocationValues: Equatable, Sendable {
    /// 財務活動によるキャッシュ・フロー（合計行）。
    var cff: Double?
    /// 親会社株主への配当の行の和（支払は負）。行が無ければ nil。
    var dividendsParent: Double?
    /// 自己株式の取得の行の和（支払は負）。行が無ければ nil。
    var buyback: Double?
    /// 換算差額。行が無ければ 0。
    var fxEffect: Double?
    /// 現金の増減（期末残高 − 期首残高）。
    var cashChange: Double?
    /// 現金の増減 −（営業CF＋投資CF＋財務CF＋換算差額）。連結範囲の変更に伴う増減など。
    var otherCashChange: Double?
}

enum CashAllocationResolver {
    /// CF 本表を読み、現金増減の材料と配当・自己株式取得の行の和を組む。
    static func resolve(cashFlow: [StatementLineItem], cfo: Double?, cfi: Double?) -> CashAllocationValues {
        let ordered = cashFlow.enumerated().map { index, item in (item: item, order: item.order ?? index) }
        let financingAll = ordered.filter { $0.item.section == .financing }
        let totalRow = financingAll.first(where: { financingTotalTags.contains($0.item.tag) })
            ?? financingAll.first(where: { isFinancingTotalLabel($0.item.label) })
        // 合計行より後ろにあるのに財務区分に入っている行（オムロン 6645: 換算差額・期首期末残高）は、
        // 財務CFの内訳ではなく 3区分の外の行として扱う。
        let financing = financingAll.filter { row in
            guard let total = totalRow else { return true }
            return row.order <= total.order
        }
        let trailing = financingAll.filter { row in
            guard let total = totalRow else { return false }
            return row.order > total.order
        }
        let cff = totalRow?.item.value
            ?? ordered.first(where: { financingTotalTags.contains($0.item.tag) })?.item.value
        let rows = financing
            .filter { !$0.item.isTotal && !financingTotalTags.contains($0.item.tag)
                && !isFinancingTotalLabel($0.item.label) }
            .map(\.item)

        let outside = ordered.filter { row in
            guard let section = row.item.section else { return true }
            return section != .operating && section != .investing && section != .financing
        } + trailing
        let fxRows = outside.filter { isFxEffect($0.item) }
        let fx: Double? = fxRows.isEmpty ? 0 : fxRows.reduce(0) { $0 + $1.item.value }
        let beginning = outside.first(where: { isCashBalance($0.item, marker: "期首") })?.item.value
        // 非継続事業の残高の注記行（オムロン）より、本表の期末残高の行を優先する。
        let endings = outside.filter { isCashBalance($0.item, marker: "期末") }
        let ending = (endings.last(where: { !normalize($0.item.label ?? "").contains("継続事業") })
            ?? endings.last)?.item.value
        let cashChange: Double? = {
            guard let beginning, let ending else { return nil }
            return ending - beginning
        }()
        var out = CashAllocationValues(cff: cff, fxEffect: fx, cashChange: cashChange)
        if let cash = cashChange, let cfo, let cfi, let cff, let fx {
            out.otherCashChange = cash - cfo - cfi - cff - fx
        }
        func total(_ role: CashFlowFinancingRole) -> Double? {
            let values = rows.filter { classify($0) == role }.map(\.value)
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        out.dividendsParent = total(.dividendParent)
        out.buyback = total(.buyback)
        return out
    }

    /// 標準タグ → ラベルの決まり。どちらでもなければ nil。
    static func classify(_ item: StatementLineItem) -> CashFlowFinancingRole? {
        if dividendParentTags.contains(item.tag) { return .dividendParent }
        if buybackTags.contains(item.tag) { return .buyback }
        if otherTags.contains(item.tag) { return nil }
        return classify(label: item.label ?? "")
    }

    static func classify(label raw: String) -> CashFlowFinancingRole? {
        let label = normalize(raw)
        if isBuybackLabel(label) { return .buyback }
        // 「利息及び配当金の支払額」は利息との合算なので配当にしない。
        guard label.contains("配当") || label.contains("分配"), !label.contains("利息") else { return nil }
        return dividendToOthersKeywords.contains { label.contains($0) } ? nil : .dividendParent
    }

    /// 自己株式の取得（または取得と処分の純額）の行。処分・売却だけの行と、子会社・非支配持分の自己株式は含めない。
    static func isBuybackLabel(_ label: String) -> Bool {
        guard label.contains("自己株式") || label.contains("自己株") else { return false }
        if ["子会社", "関係会社", "非支配", "少数株主", "預託", "預け"].contains(where: { label.contains($0) }) { return false }
        let acquires = ["取得", "買付", "購入", "買入", "増減", "純額"].contains { label.contains($0) }
        let disposesOnly = ["処分", "売却", "譲渡", "交付", "払出"].contains { label.contains($0) }
            && !["取得", "買付", "購入", "買入", "増減"].contains { label.contains($0) }
        return acquires && !disposesOnly
    }

    // MARK: - 行の判定

    private static func normalize(_ label: String) -> String {
        // 半角の括弧は全角にそろえる（オムロン「その他(純額)」と「その他（純額）」を同じ行として扱う）。
        label.filter { !$0.isWhitespace }
            .replacingOccurrences(of: "(", with: "（")
            .replacingOccurrences(of: ")", with: "）")
    }

    private static func isFinancingTotalLabel(_ label: String?) -> Bool {
        let text = normalize(label ?? "")
        if text.contains("財務活動によるキャッシュ・フロー") || text.contains("財務活動によるキャッシュフロー") {
            return true
        }
        // US-GAAP の合計行（小松「財務活動による現金及び現金同等物の減少（純額）」、
        // オリックス「財務活動から得た(に使用した)現金（純額）」）。
        return text.hasPrefix("財務活動") && text.contains("現金")
    }

    private static func isFxEffect(_ item: StatementLineItem) -> Bool {
        if fxTags.contains(item.tag) { return true }
        let text = normalize(item.label ?? "")
        if text.contains("換算レート変動") { return true }  // オムロン「換算レート変動の影響」
        return text.contains("現金") && (text.contains("換算差額") || text.contains("為替変動")
            || text.contains("為替相場"))
    }

    private static func isCashBalance(_ item: StatementLineItem, marker: String) -> Bool {
        let text = normalize(item.label ?? "")
        return text.contains("現金") && text.contains(marker) && text.contains("残高")
    }

    static let financingTotalTags: Set<String> = [
        "NetCashProvidedByUsedInFinancingActivities",
        "NetCashProvidedByUsedInFinancingActivitiesIFRS",
        "CashFlowsFromUsedInFinancingActivitiesIFRS",
        "CashFlowsUsedInFinancingActivitiesIFRS",
    ]

    static let fxTags: Set<String> = [
        "EffectOfExchangeRateChangeOnCashAndCashEquivalents",
        "EffectOfExchangeRateChangesOnCashAndCashEquivalentsIFRS",
    ]

    /// 親会社株主への配当（`Xbrl.dividendPaidCF*Tags` と同じ）。
    static let dividendParentTags: Set<String> = Set(
        Xbrl.dividendPaidCFJGAAPTags + Xbrl.dividendPaidCFIFRSTags)

    /// 自己株式の取得（親会社）。取得だけの標準タグ（`Xbrl.shareBuybackCF*Tags`）と、取得と処分の純額を 1 行で開示する標準タグ。
    static let buybackTags: Set<String> = Set(
        Xbrl.shareBuybackCFJGAAPTags + Xbrl.shareBuybackCFIFRSTags + [
            "DecreaseIncreaseInTreasuryStockFinCF", "NetDecreaseIncreaseInTreasuryStockFinCF",
            "NetDecreaseIncreaseInTreasurySharesFinCFIFRS", "PurchasesAndSalesOfTreasuryStockNetFinCFIFRS",
        ])

    /// 配当でも自己株式の取得でもない標準タグ（ラベルに当てない）。
    static let otherTags: Set<String> = [
        "ProceedsFromSalesOfTreasuryStockFinCF",
        "ProceedsFromDisposalOfTreasuryStockFinCF",
        "ProceedsFromSaleOfTreasurySharesFinCFIFRS",
        "ProceedsFromDisposalOfTreasurySharesFinCFIFRS",
        "ProceedsFromDispositionOfTreasuryStockFinCFIFRS",
        "PurchaseOfTreasuryStockOfSubsidiariesInConsolidationFinCF",
        "PurchaseOfTreasuryStockOfSubsidiariesInConsolidationFinCFIFRS",
        "DividendsPaidToNonControllingInterestsFinCF", "DividendsPaidToNonControllingInterestsFinCFIFRS",
        "DistributionToOwnersOfOtherEquityInstrumentsFinCFIFRS",
    ]

    /// 配当・分配のうち親会社株主以外への支払。
    static let dividendToOthersKeywords: [String] = [
        "非支配", "少数株主", "外部投資家", "その他の資本性", "子会社",
    ]
}
