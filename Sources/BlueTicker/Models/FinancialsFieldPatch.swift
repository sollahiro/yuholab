// financials の項目だけの組み直し。
//
// fin-vN を上げた理由が一部の項目の取り方だけなら、格納行の他の値（販管費・資金配分の Jev 判定を含む）は
// 現行の全組立と同じ。その版で変わった項目だけを各年度の書類の XBRL から読み直し、その項目から計算する値を
// 作り直せば、全組立と同じ行になる。全組立（書類ごとの全項目と Jev）より軽く、Jev を呼ばない。
//
// 項目を足すときは次の 3 つをそろえる。
// - `FinancialsPatchField` の case と、書類から読む `read`・年度へ書く `assign`
// - その項目から計算する値の作り直し（`recomputeDependents`）。全組立と同じ式で、他の項目は変えない
// - 版を上げたら `financialsFieldChangesByVersion` にその版で変わった項目を書く
// Jev で決まる項目（販管費・財務CFの内訳）は対象にしない（読み直すと Jev を呼ぶため、全組立に任せる）。

import Foundation

/// 項目だけを組み直せる financials の項目。`rawValue` は公開キー（`FinancialsYear` の JSON キー）。
public enum FinancialsPatchField: String, CaseIterable, Sendable, Comparable {
    case capex
    case depreciation
    /// リース返済額（財務CFのリース債務・リース負債の返済。取り方 `lease_repayment_basis` も一緒に書く）。
    case leaseRepayment = "lease_repayment"
    /// 自己資本比率（主要な経営指標等の推移の当期の開示値）。
    case equityRatio = "equity_ratio"
    /// 銀行の連結普通株式等 Tier1 比率（国際統一基準の銀行だけ）。
    case cet1Ratio = "cet1_ratio"
    /// 銀行の連結自己資本比率（国内基準の銀行だけ）。
    case domesticCapitalRatio = "domestic_capital_ratio"
    /// 銀行の貸出金。
    case loans
    /// 銀行の預金と譲渡性預金の合計。
    case deposits
    /// 従業員数（書類の全社合計、人）。
    case employees
    /// 自己株式の取得（株主資本等変動計算書）。
    case buybackSS = "buyback_ss"
    /// 自己株式の取得（CF 本表）。
    case buybackCF = "buyback_cf"
    /// 配当金の支払額（CF 本表）。
    case dividendPaidCF = "dividend_paid_cf"

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// fin-vN ごとに、前の版から変わった項目（キーは N）。ここに書いた版は、前の版の格納行の
/// この項目だけを書き換えれば現行の全組立と同じになる。書いていない版をまたぐ行は全組立。
/// fin-v26（2026-12-13）: capex を設備投資等の概要の総額から CF の取得支出に替え、depreciation を足した。
public let financialsFieldChangesByVersion: [Int: Set<FinancialsPatchField>] = [
    26: [.capex, .depreciation],
]

/// 格納行の `cache_version` から現行 `fin-vN` までに変わった項目。
/// 格納行が現行版・現行より新しい・解析できない、または間に項目を書いていない版があれば nil（全組立）。
public func financialsPatchFields(fromCacheVersion stored: String) -> Set<FinancialsPatchField>? {
    financialsPatchFields(
        fromCacheVersion: stored, toCacheVersion: companyFinancialsCacheVersion,
        changes: financialsFieldChangesByVersion)
}

func financialsPatchFields(
    fromCacheVersion stored: String, toCacheVersion current: String,
    changes: [Int: Set<FinancialsPatchField>]
) -> Set<FinancialsPatchField>? {
    guard let from = companyFinancialsCacheVersionNumber(stored),
        let to = companyFinancialsCacheVersionNumber(current), from < to
    else { return nil }
    var fields = Set<FinancialsPatchField>()
    for version in (from + 1)...to {
        guard let changed = changes[version], !changed.isEmpty else { return nil }
        fields.formUnion(changed)
    }
    return fields
}

/// `--fields capex,depreciation,lease_repayment,equity_ratio,cet1_ratio,domestic_capital_ratio,loans,deposits,employees,buyback_ss,buyback_cf,dividend_paid_cf` を読む。空・知らない項目を含めば nil。
public func parseFinancialsPatchFields(_ csv: String?) -> Set<FinancialsPatchField>? {
    guard let csv else { return nil }
    var result = Set<FinancialsPatchField>()
    for token in csv.split(separator: ",") {
        let value = token.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { continue }
        guard let field = FinancialsPatchField(rawValue: value) else { return nil }
        result.insert(field)
    }
    return result.isEmpty ? nil : result
}

/// 1 書類（訂正の overlay 済み XBRL）から項目を読むときの材料。同じ書類の解決を項目ごとに繰り返さない。
struct FinancialsPatchDocument {
    let xbrlDir: URL
    /// EDINET 提出者業種。銀行判定（全組立の RORA・規制比率と同じ）に使う。
    let edinetIndustry: String?
    private var cashFlowValues: (
        capex: Double?, depreciation: Double?, leaseRepayment: Double?, leaseRepaymentBasis: String?
    )?
    private var shareholderReturnValues: (buybackSS: Double?, buybackCF: Double?, dividendPaidCF: Double?)?
    private var bankCapital: (isBank: Bool, capital: BankRiskWeightedAssets.Capital?)?
    private var loanDepositValues: (loans: Double?, deposits: Double?)?

    init(xbrlDir: URL, edinetIndustry: String? = nil) {
        self.xbrlDir = xbrlDir
        self.edinetIndustry = edinetIndustry
    }

    /// 銀行の規制比率の表。銀行でなければ nil（銀行子会社を持つ事業会社の MD&A の表は読まない。
    /// 全組立と同じ銀行判定: IBD の `isBank` または提出者業種＝銀行業）。
    mutating func bankCapitalTable() -> BankRiskWeightedAssets.Capital? {
        if let cached = bankCapital { return cached.capital }
        let isBank = isBankDocument()
        let capital = isBank ? BankRiskWeightedAssets.capital(xbrlDir: xbrlDir) : nil
        bankCapital = (isBank, capital)
        return capital
    }

    private func isBankDocument() -> Bool {
        edinetIndustry == Xbrl.bankEdinetIndustry
            || InterestBearingDebtBreakdown.inputs(xbrlDir: xbrlDir, edinetIndustry: edinetIndustry).isBank
    }

    /// 銀行の貸出金と預金（円）。銀行でなければ両方 nil。
    mutating func bankLoansAndDeposits() -> (loans: Double?, deposits: Double?) {
        if let cached = loanDepositValues { return cached }
        let values = isBankDocument() ? BankLoanDepositResolver.resolve(xbrlDir: xbrlDir) : (nil, nil)
        loanDepositValues = values
        return values
    }

    /// 自己株式の取得（SS / CF）と配当金の支払額（円）。
    mutating func shareholderReturns() -> (buybackSS: Double?, buybackCF: Double?, dividendPaidCF: Double?) {
        if let cached = shareholderReturnValues { return cached }
        let values = StatementFinancialsResolver.shareholderReturnValues(
            xbrlDir: xbrlDir, edinetIndustry: edinetIndustry)
        shareholderReturnValues = values
        return values
    }

    /// CF 本表の設備投資と減価償却費（円）。
    mutating func cashFlowCapexAndDepreciation() -> (capex: Double?, depreciation: Double?) {
        let values = cashFlow()
        return (values.capex, values.depreciation)
    }

    /// CF 本表の設備投資・減価償却費・リース返済（円）と、リース返済の取り方。
    mutating func cashFlow() -> (
        capex: Double?, depreciation: Double?, leaseRepayment: Double?, leaseRepaymentBasis: String?
    ) {
        if let cached = cashFlowValues { return cached }
        let values = StatementFinancialsResolver.cashFlowValues(xbrlDir: xbrlDir)
        cashFlowValues = values
        return values
    }
}

extension FinancialsPatchField {
    /// 書類から項目の値を読む（`FinancialsYear` と同じ単位。金額は百万円）。全組立（`processDocument`）と同じ規則。
    func read(from document: inout FinancialsPatchDocument) -> Double? {
        switch self {
        case .capex:
            return document.cashFlowCapexAndDepreciation().capex.map { $0 / Financial.millionYen }
        case .depreciation:
            return document.cashFlowCapexAndDepreciation().depreciation.map { $0 / Financial.millionYen }
        case .leaseRepayment:
            return document.cashFlow().leaseRepayment.map { $0 / Financial.millionYen }
        case .equityRatio:
            return EquityRatioResolver.resolve(xbrlDir: document.xbrlDir)
        case .cet1Ratio:
            return document.bankCapitalTable()?.cet1Ratio
        case .domesticCapitalRatio:
            return document.bankCapitalTable()?.domesticCapitalRatio
        case .loans:
            return document.bankLoansAndDeposits().loans.map { $0 / Financial.millionYen }
        case .deposits:
            return document.bankLoansAndDeposits().deposits.map { $0 / Financial.millionYen }
        case .employees:
            return BreakdownFinancialsResolver.financialsCanonicalEmployees(xbrlDir: document.xbrlDir)
        case .buybackSS:
            return document.shareholderReturns().buybackSS.map { $0 / Financial.millionYen }
        case .buybackCF:
            return document.shareholderReturns().buybackCF.map { $0 / Financial.millionYen }
        case .dividendPaidCF:
            return document.shareholderReturns().dividendPaidCF.map { $0 / Financial.millionYen }
        }
    }

    /// 年度に値を書く。値が無ければ null にする（全組立と同じく 0 で埋めない）。
    func assign(_ value: Double?, to year: inout FinancialsYear) {
        switch self {
        case .capex: year.capex = value
        case .depreciation: year.depreciation = value
        case .leaseRepayment: year.leaseRepayment = value
        case .equityRatio: year.equityRatio = value
        case .cet1Ratio: year.cet1Ratio = value
        case .domesticCapitalRatio: year.domesticCapitalRatio = value
        case .loans: year.loans = value
        case .deposits: year.deposits = value
        case .employees: year.employees = value.map { Int($0) }
        case .buybackSS: year.buybackSS = value
        case .buybackCF: year.buybackCF = value
        case .dividendPaidCF: year.dividendPaidCf = value
        }
    }

    /// 項目と一緒に書く付随の値（リース返済の取り方）。値が無ければ取り方も null。
    func assignCompanion(from document: inout FinancialsPatchDocument, to year: inout FinancialsYear) {
        switch self {
        case .leaseRepayment: year.leaseRepaymentBasis = document.cashFlow().leaseRepaymentBasis
        default: break
        }
    }

    /// 書き換えた項目から計算する値を作り直す。`years` は新しい順の格納年度。
    /// 設備投資・減価償却費・自己資本比率・銀行の規制比率・貸出金・預金・従業員数・自己株式の取得・配当金の支払額から計算する値は無い。
    static func recomputeDependents(of fields: Set<FinancialsPatchField>, in years: inout [FinancialsYear]) {
        for field in fields {
            switch field {
            case .capex, .depreciation, .leaseRepayment, .equityRatio, .cet1Ratio, .domesticCapitalRatio,
                .loans, .deposits, .employees, .buybackSS, .buybackCF, .dividendPaidCF:
                break
            }
        }
    }
}

/// 格納年度の書類と、全組立が今読む書類（`financialsAnnualDocuments` 済み）が同じときだけ組み直せる。
/// 窓が変わっていれば（新しい有報・遅れた有報・解けなかった年）全組立に戻す。
enum FinancialsFieldPatchPlan {
    /// 格納年度の doc_id ごとの書類。
    case patch(documentsByDocID: [String: [String: Any]])
    case fullRebuild(reason: String)
}

func planFinancialsFieldPatch(
    targetDocuments: [[String: Any]], stored: [FinancialsYear]
) -> FinancialsFieldPatchPlan {
    guard !stored.isEmpty else { return .fullRebuild(reason: "no_stored_years") }
    var storedDocIDs = Set<String>()
    for year in stored {
        guard let docID = year.docId, !docID.isEmpty else {
            return .fullRebuild(reason: "stored_year_without_doc")
        }
        storedDocIDs.insert(docID)
    }
    var documents: [String: [String: Any]] = [:]
    for doc in targetDocuments {
        guard let docID = doc["docID"] as? String, !docID.isEmpty else {
            return .fullRebuild(reason: "target_document_without_doc_id")
        }
        guard storedDocIDs.contains(docID) else {
            return .fullRebuild(reason: "document_window_changed")
        }
        documents[docID] = doc
    }
    guard Set(documents.keys) == storedDocIDs else {
        return .fullRebuild(reason: "document_window_changed")
    }
    return .patch(documentsByDocID: documents)
}
