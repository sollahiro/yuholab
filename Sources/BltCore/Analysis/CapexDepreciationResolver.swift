// financials の `capex`（設備投資）と `depreciation`（減価償却費）。正本は statement の CF 本表行。
//
// 設備投資 = 投資CFの固定資産の取得による支出（有形固定資産・無形固定資産・両者の合算行・投資不動産・
// 石油ガスの探鉱・評価資産と開発・生産資産）＋ 賃貸・レンタル・リース用資産の取得（投資CF・営業CFのどちらに
// 載っていても足す。貸すために買って自社の固定資産として持つものは設備投資）。
// 長期前払費用・使用権資産・会員権・除却による支出・リース債権／リース投資資産（ファイナンス・リース）は含めない。
// 減価償却費 = 営業CFの減価償却費行（標準タグ、無ければ「減価償却」か「有形固定資産…減価償却費」で始まる行）に、
// 無形固定資産・ソフトウェア・賃貸資産・リース車両などの償却を別行で開示する会社はその行を足す。のれん・長期前払費用・
// 顧客関連資産・使用権資産だけの行・コンテンツ等の償却は足さない。
// 値は円。設備投資は支出を正にする（CF の符号を反転）。行が無ければ nil（0 で埋めない）。

import Foundation

enum CapexDepreciationResolver {

    // MARK: - 設備投資

    /// 投資CFの固定資産取得の標準タグ（日本基準・IFRS）。ラベルによらず含める。
    static let investingCapexTags: Set<String> = [
        "PurchaseOfPropertyPlantAndEquipmentInvCF",
        "PurchaseOfIntangibleAssetsInvCF",
        "PurchaseOfPropertyPlantAndEquipmentAndIntangibleAssetsInvCF",
        "PurchaseOfNoncurrentAssetsInvCF",
        "PurchaseOfSoftwareInvCF",
        "PaymentsForInvestmentsInRealEstatesInvCF",
        "PurchaseOfPropertyPlantAndEquipmentInvCFIFRS",
        "PurchaseOfIntangibleAssetsInvCFIFRS",
        "PurchaseOfPropertyPlantAndEquipmentAndIntangibleAssetsInvCFIFRS",
        "PurchaseOfNonCurrentAssetsInvCFIFRS",
        "PurchaseOfInvestmentPropertyInvCFIFRS",
    ]

    /// 営業CFの賃貸・レンタル資産の取得の標準タグ。
    static let operatingRentalAssetTags: Set<String> = [
        "PurchaseOfLeasedAssetsOpeCFLEA",
        "PurchaseOfAssetsForRentOpeCF",
        "PurchaseOfRentalAssetsOpeCF",
    ]

    private static let capexAssetWords = [
        "有形固定資産", "無形固定資産", "無形資産", "固定資産", "ソフトウェア", "ソフトウエア",
        "投資不動産", "探鉱・評価資産", "開発・生産資産",
    ]
    private static let acquisitionWords = ["取得", "購入"]
    private static let capexExcludedWords = [
        "売却", "除却", "除去", "処分", "解体", "撤去", "廃却", "手付", "補助金", "収入",
        "長期前払", "繰延", "会員権", "暗号", "使用権", "その他の固定資産", "投資その他", "投資等",
        "有価証券", "金融", "子会社", "関係会社", "持分", "賃貸", "リース", "レンタル", "貸与",
    ]
    private static let rentalWords = ["賃貸", "レンタル", "貸与", "リース"]
    private static let rentalAssetWords = ["資産", "機器", "端末", "車両", "機械", "不動産", "設備"]
    private static let rentalExcludedWords = ["割賦", "利息", "解約", "売却", "除却", "原価"]
    /// 投資CFの賃貸・リース資産の取得から外す語。リース債権・リース投資資産はファイナンス・リースの貸付で、
    /// 固定資産の取得ではない。
    private static let investingRentalExcludedWords = rentalExcludedWords + [
        "債権", "投資資産", "ファイナンス", "使用権", "貸付", "回収", "収入", "手付", "前払",
    ]

    /// 設備投資（円、支出を正）。対象行が無ければ nil。
    static func capex(cashFlow: [StatementLineItem]) -> Double? {
        let rows = cashFlow.filter(isCapexLine)
        guard !rows.isEmpty else { return nil }
        return -rows.reduce(0) { $0 + $1.value }
    }

    static func isCapexLine(_ item: StatementLineItem) -> Bool {
        guard !item.isTotal else { return false }
        let label = stripBracketed(normalizedLabel(item.label), when: { _ in true })
        if item.section == .investing {
            if investingCapexTags.contains(item.tag) { return true }
            if containsAny(label, capexAssetWords)
                && containsAny(label, acquisitionWords)
                && !containsAny(label, capexExcludedWords) { return true }
            return containsAny(label, rentalWords)
                && containsAny(label, rentalAssetWords)
                && containsAny(label, acquisitionWords)
                && !containsAny(label, investingRentalExcludedWords)
        }
        if item.section == .operating {
            if operatingRentalAssetTags.contains(item.tag) { return true }
            return containsAny(label, rentalWords)
                && containsAny(label, rentalAssetWords)
                && containsAny(label, acquisitionWords)
                && !containsAny(label, rentalExcludedWords)
        }
        return false
    }

    // MARK: - 減価償却費

    static let depreciationTags: Set<String> = [
        "DepreciationAndAmortizationOpeCF",
        "DepreciationAndAmortizationOpeCFIFRS",
    ]

    private static let extraAmortizationWords = [
        "無形", "ソフトウ", "有形", "レンタル", "賃貸", "社用資産", "営業資産",
    ]
    private static let depreciationExcludedWords = [
        "のれん", "前払", "繰延", "敷金", "保証金", "顧客", "技術", "商標", "特許", "契約関連",
        "識別可能", "使用権", "売却原価", "核燃料", "原子力", "コンテンツ", "株式報酬", "未認識",
        "貸付", "出資", "借地", "営業権", "サービス資産", "新株予約権", "特別損失",
        "戻入", "除売却", "除却損", "減損額",
    ]

    /// 「減価償却」で始まらない会社（リース・レンタルなど）で、本体の行にできる資産名。
    private static let mainAssetPrefixes = [
        "賃貸資産", "レンタル資産", "社用資産", "その他の営業資産", "ソフトウ",
    ]

    /// 減価償却費（円、正）。営業CFに減価償却費の行が無ければ nil。
    ///
    /// 本体の行は「標準タグ・『減価償却』始まり」を先に探し、無い会社だけ次を順に探す。
    /// - 区分の付かない行（表示リンクに営業活動の見出しが無い会社）。タグ名が営業CF（`OpeCF`）の行に限る。
    /// - 「有形固定資産（の）減価償却費…」のように資産名で始まる行。
    /// - 賃貸・レンタル・社用資産やソフトウェアの償却費の行（リース・レンタルの会社など）。
    ///   除却損・売却原価が混ざる行は足さない。
    static func depreciation(cashFlow: [StatementLineItem]) -> Double? {
        let rows = cashFlow
            .filter { !$0.isTotal }
            .sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
        let operating = rows.filter { $0.section == .operating }
        let withUnclassified = rows.filter {
            $0.section == .operating || ($0.section == nil && $0.tag.contains("OpeCF"))
        }
        func label(_ item: StatementLineItem) -> String {
            // 「減価償却費（リース車両除く）」のような除外注記だけ外す。
            stripBracketed(normalizedLabel(item.label), when: { $0.contains("除") })
                .replacingOccurrences(of: #"^[(（]\d+[)）]\s*"#, with: "", options: .regularExpression)
        }
        func isStandard(_ item: StatementLineItem) -> Bool {
            depreciationTags.contains(item.tag) || label(item).hasPrefix("減価償却")
        }
        func isAssetPrefixed(_ item: StatementLineItem) -> Bool {
            let text = label(item)
            return text.hasPrefix("有形固定資産")
                && (text.contains("減価償却費") || text.hasSuffix("償却費"))
        }
        func isOtherAssetLine(_ item: StatementLineItem) -> Bool {
            let text = label(item)
            return mainAssetPrefixes.contains { text.hasPrefix($0) }
                && text.hasSuffix("償却費") && !containsAny(text, depreciationExcludedWords)
        }
        for isMain in [isStandard, isAssetPrefixed, isOtherAssetLine] {
            for candidates in [operating, withUnclassified] {
                guard let mainIndex = candidates.firstIndex(where: isMain) else { continue }
                return depreciationTotal(candidates, mainIndex: mainIndex, label: label)
            }
        }
        return nil
    }

    /// 本体の行に、別行の償却（無形固定資産・ソフトウェア・賃貸資産など）を足す。
    private static func depreciationTotal(
        _ rows: [StatementLineItem], mainIndex: Int, label: (StatementLineItem) -> String
    ) -> Double {
        var total = rows[mainIndex].value
        // 本体が有形固定資産だけの行の会社は、残りを「その他の償却費」にまとめる（ニデック: 大部分が無形資産の償却）。
        let tangibleOnly = label(rows[mainIndex]).hasPrefix("有形固定資産")
            && !label(rows[mainIndex]).contains("無形")
        for (index, item) in rows.enumerated() where index != mainIndex {
            let text = label(item)
            let isAmortization = text.contains("減価償却")
                || (text.contains("償却") && containsAny(text, extraAmortizationWords))
                || (tangibleOnly && text == "その他の償却費")
            guard isAmortization, !containsAny(text, depreciationExcludedWords) else { continue }
            total += item.value
        }
        return total
    }

    // MARK: - ラベル

    static func normalizedLabel(_ label: String?) -> String {
        USGAAPHtml.stripSectionPrefix(label ?? "")
    }

    static func containsAny(_ text: String, _ words: [String]) -> Bool {
        words.contains { text.contains($0) }
    }

    private static let bracketPairs: [(Character, Character)] = [
        ("（", "）"), ("(", ")"), ("＜", "＞"), ("<", ">"),
    ]

    /// 括弧書き（全角・半角の丸括弧と山括弧）のうち `when` が真の部分を外す。入れ子は外側ごと外す。
    static func stripBracketed(_ text: String, when shouldStrip: (String) -> Bool) -> String {
        var output = ""
        var stack: [(close: Character, start: String.Index)] = []
        var index = text.startIndex
        var pending: [(range: Range<String.Index>, inner: String)] = []
        while index < text.endIndex {
            let ch = text[index]
            if let pair = bracketPairs.first(where: { $0.0 == ch }) {
                stack.append((pair.1, index))
            } else if let top = stack.last, ch == top.close {
                stack.removeLast()
                if stack.isEmpty {
                    let range = top.start..<text.index(after: index)
                    let inner = String(text[text.index(after: top.start)..<index])
                    pending.append((range, inner))
                }
            }
            index = text.index(after: index)
        }
        var cursor = text.startIndex
        for item in pending where shouldStrip(item.inner) {
            output += text[cursor..<item.range.lowerBound]
            cursor = item.range.upperBound
        }
        output += text[cursor...]
        return output.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - リース返済（財務CF）

/// financials の `lease_repayment`（リース返済額）と `lease_repayment_basis`（その取り方）。
/// フリーCF（アプリで 営業CF − 設備投資 − リース返済 と計算）の材料。会計基準を問わず、財務CFにリース債務・
/// リース負債の返済の行があればその額（円、支出を正）。行が無ければ nil（アプリは 0 として引く）。
/// 注記だけで開示する会社（約25社）の読み取りは後の段階で、取り方は別の値（`note`）で足す。
enum LeaseRepaymentResolver {
    /// 取り方。`standard_tag` は標準タグの行、`label` は会社拡張タグ（ラベルの決まりで拾った行）。
    enum Basis: String {
        case standardTag = "standard_tag"
        case label = "label"
    }

    /// 財務CFのリース返済の標準タグ（日本基準・IFRS）。
    static let standardTags: Set<String> = [
        "RepaymentsOfLeaseObligationsFinCF",
        "RepaymentsOfFinanceLeaseObligationsFinCF",
        "RepaymentsOfLeaseObligationsFinCFIFRS",
        "LeaseLiabilitiesPaidFinCFIFRS",
    ]

    private static let leaseObligationWords = ["リース債務", "リース負債", "リース契約債務", "リース料"]
    private static let repaymentWords = ["返済", "支払", "償還"]
    private static let excludedWords = [
        "借入", "社債", "収入", "債権", "投資資産", "リースバック", "利息", "増加", "新規", "取得", "貸手", "貸付",
    ]

    /// リース返済（円、支出を正）と取り方。対象行が無ければ nil。
    static func resolve(cashFlow: [StatementLineItem]) -> (amount: Double, basis: Basis)? {
        let rows = cashFlow.filter { $0.section == .financing && !$0.isTotal }
        let tagged = rows.filter { standardTags.contains($0.tag) }
        if !tagged.isEmpty {
            return (-tagged.reduce(0) { $0 + $1.value }, .standardTag)
        }
        let labeled = rows.filter(isLeaseRepaymentLabel)
        guard !labeled.isEmpty else { return nil }
        return (-labeled.reduce(0) { $0 + $1.value }, .label)
    }

    static func isLeaseRepaymentLabel(_ item: StatementLineItem) -> Bool {
        let label = CapexDepreciationResolver.normalizedLabel(item.label)
        return CapexDepreciationResolver.containsAny(label, leaseObligationWords)
            && CapexDepreciationResolver.containsAny(label, repaymentWords)
            && !CapexDepreciationResolver.containsAny(label, excludedWords)
    }
}
