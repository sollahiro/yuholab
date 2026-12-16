// 財務指標モデル

struct IBDComponent: Codable {
    var label: String?
    var current: Double?
    var prior: Double?
}

struct BalanceSheetComponent: Codable {
    var label: String?
    var current: Double?
    var prior: Double?
}

// MARK: - RawData

struct RawData: Codable {
    var curPerType: String?
    var curFYSt: String?
    var curFYEn: String?
    var discDate: String?
    var salesLabel: String?
    var sales: Double?
    var op: Double?
    var np: Double?
    var netAssets: Double?
    /// 期末の親会社持分（ROE の分母）。組立中だけ使い、`company_financials` には出さない。
    var parentEquity: Double?
    var cfo: Double?
    var cfi: Double?
    var capex: Double?
    var depreciation: Double?
    /// リース返済額（百万円、支出を正）。財務CFのリース債務・リース負債の返済の行。
    var leaseRepayment: Double?
    /// リース返済の取り方（`standard_tag` / `label`）。
    var leaseRepaymentBasis: String?
    /// 自己資本比率（％）。主要な経営指標等の推移の当期の開示値（`EquityRatioResolver`）。
    var equityRatio: Double?
    /// 銀行の連結普通株式等 Tier1 比率（％。国際統一基準の銀行だけ）。MD&A の自己資本比率の表から。
    var cet1Ratio: Double?
    /// 銀行の連結自己資本比率（％。国内基準の銀行だけ）。
    var domesticCapitalRatio: Double?
    var buyback: Double?
    var rd: Double?
    var eps: Double?
    // bps（1株当たり純資産）。financials 組立は notes `per_share_information`（tag=bps）をパススルーする。
    var bps: Double?
    var shOutFY: Double?
    var cashEq: Double?
    /// 金額の通貨（ISO 4217）。nil は円（通貨を持つ前の格納行）。
    var currency: String?
    /// 同じ年度の上期（期首から6か月の累計）の売上高・営業利益・純利益（百万）と、その書類。
    /// 半期報告書(160)、2024-04 開始より前の年度は第2四半期報告書(140)。通期と同じ 12 か月の年度だけ。
    var h1Sales: Double?
    var h1OP: Double?
    var h1NP: Double?
    var h1DocID: String?

    enum CodingKeys: String, CodingKey {
        case h1Sales = "H1Sales"; case h1OP = "H1OP"; case h1NP = "H1NP"; case h1DocID = "H1DocID"
        case curPerType = "CurPerType"; case curFYSt = "CurFYSt"; case curFYEn = "CurFYEn"
        case discDate = "DiscDate"; case salesLabel = "SalesLabel"; case sales = "Sales"
        case op = "OP"; case np = "NP"; case netAssets = "NetAssets"; case parentEquity = "ParentEquity"
        case cfo = "CFO"; case cfi = "CFI"; case capex = "Capex"
        case depreciation = "Depreciation"; case buyback = "Buyback"
        case leaseRepayment = "LeaseRepayment"; case leaseRepaymentBasis = "LeaseRepaymentBasis"
        case equityRatio = "EquityRatio"; case cet1Ratio = "Cet1Ratio"; case domesticCapitalRatio = "DomesticCapitalRatio"
        case rd = "RD"; case eps = "EPS"; case bps = "BPS"; case shOutFY = "ShOutFY"
        case cashEq = "CashEq"; case currency = "Currency"
    }
}

// MARK: - CalculatedData

struct CalculatedData: Codable {
    // 収益性
    var cfc: Double?
    var roe: Double?
    var cfcvr: Double?
    // 粗利
    var grossProfit: Double?
    var grossProfitMargin: Double?
    var grossProfitMethod: String?
    var grossProfitLabel: String?
    // 有利子負債
    var interestBearingDebt: Double?
    var ibdComponents: [IBDComponent]?
    var ibdAccountingStandard: String?
    var roic: Double?
    // ネットキャッシュ
    var netCash: Double?
    var netDE: Double?
    // 貸借対照表
    var totalAssets: Double?
    var currentAssets: Double?
    var nonCurrentAssets: Double?
    var currentLiabilities: Double?
    var nonCurrentLiabilities: Double?
    var netAssets: Double?
    var balanceSheetComponents: [BalanceSheetComponent]?
    var balanceSheetAccountingStandard: String?
    // 損益
    var interestExpense: Double?
    var pretaxIncome: Double?
    var incomeTax: Double?
    var effectiveTaxRate: Double?
    var nopat: Double?
    var operatingMargin: Double?
    var opLabel: String?
    // SGA・営業利益分解
    var sellingGeneralAdministrativeExpenses: Double?
    /// 販管費の表示名（銀行は「営業経費」。null は販売費及び一般管理費）。
    var sgaLabel: String?
    /// Jev 販管費行選択の非公開監査。CodingKeys に出さず `/financials` にも載せない。
    var sgaJevAudit: SegmentNoteJevAuditPayload? = nil
    var businessProfit: Double?
    var businessProfitMargin: Double?
    var businessProfitChange: Double?
    var salesChangeImpact: Double?
    var grossMarginChangeImpact: Double?
    var sgaChangeImpact: Double?
    // 従業員・受注
    var employees: Int?
    var orderIntake: Double?
    var orderBacklog: Double?
    // 有形固定資産
    var ppeTotal: Double?
    var ppeAccountingStandard: String?
    // 書類ID
    var docID: String?
    var amendmentDocID: String?
    // ROIC の構成要素
    var nopatMargin: Double?
    var investedCapitalTurnover: Double?
    // ROE のデュポン3要素
    var netMargin: Double?
    var assetTurnover: Double?
    var financialLeverage: Double?
    // CF自己株式・配当
    var cfTreasuryStock: Double?
    var dividendSS: Double?
    var dividendPaidCF: Double?
    // 資金配分（現金増減ブリッジ）。CF の符号（収入が正、支出が負）、百万円。
    var cff: Double?
    var cfDebtChange: Double?
    var cfDividendsParent: Double?
    var cfBuyback: Double?
    var cfOtherFinancing: Double?
    var cfFxEffect: Double?
    var cfCashChange: Double?
    var cfOtherCashChange: Double?
    /// 資金配分の財務CF行を Jev で区分した非公開監査。CodingKeys に出さない。
    var cashAllocationJevAudit: SegmentNoteJevAuditPayload? = nil
    // BS運転資本
    var accountsReceivable: Double?
    var inventory: Double?
    var accountsPayable: Double?
    // 運転資本・CCC
    var workingCapital: Double?
    var dso: Double?
    var dio: Double?
    var dpo: Double?
    var ccc: Double?

    enum CodingKeys: String, CodingKey {
        case cfc = "CFC"; case roe = "ROE"; case cfcvr = "CFCVR"
        case grossProfit = "GrossProfit"; case grossProfitMargin = "GrossProfitMargin"
        case grossProfitMethod = "GrossProfitMethod"; case grossProfitLabel = "GrossProfitLabel"
        case interestBearingDebt = "InterestBearingDebt"; case ibdComponents = "IBDComponents"
        case ibdAccountingStandard = "IBDAccountingStandard"; case roic = "ROIC"
        case netCash = "NetCash"; case netDE = "NetDE"
        case totalAssets = "TotalAssets"; case currentAssets = "CurrentAssets"
        case nonCurrentAssets = "NonCurrentAssets"; case currentLiabilities = "CurrentLiabilities"
        case nonCurrentLiabilities = "NonCurrentLiabilities"; case netAssets = "NetAssets"
        case balanceSheetComponents = "BalanceSheetComponents"
        case balanceSheetAccountingStandard = "BalanceSheetAccountingStandard"
        case interestExpense = "InterestExpense"
        case pretaxIncome = "PretaxIncome"; case incomeTax = "IncomeTax"
        case effectiveTaxRate = "EffectiveTaxRate"; case nopat = "NOPAT"
        case operatingMargin = "OperatingMargin"; case opLabel = "OPLabel"
        case sellingGeneralAdministrativeExpenses = "SellingGeneralAdministrativeExpenses"
        case sgaLabel = "SGALabel"
        case businessProfit = "BusinessProfit"; case businessProfitMargin = "BusinessProfitMargin"
        case businessProfitChange = "BusinessProfitChange"
        case salesChangeImpact = "SalesChangeImpact"
        case grossMarginChangeImpact = "GrossMarginChangeImpact"
        case sgaChangeImpact = "SGAChangeImpact"
        case employees = "Employees"; case orderIntake = "OrderIntake"; case orderBacklog = "OrderBacklog"
        case ppeTotal = "PPETotal"; case ppeAccountingStandard = "PPEAccountingStandard"
        case docID = "DocID"; case amendmentDocID = "AmendmentDocID"
        case nopatMargin = "NOPATMargin"; case investedCapitalTurnover = "InvestedCapitalTurnover"
        case netMargin = "NetMargin"; case assetTurnover = "AssetTurnover"
        case financialLeverage = "FinancialLeverage"
        case cfTreasuryStock = "CFTreasuryStock"
        case dividendSS = "DividendSS"; case dividendPaidCF = "DividendPaidCF"
        case cff = "CFF"; case cfDebtChange = "CFDebtChange"
        case cfDividendsParent = "CFDividendsParent"; case cfBuyback = "CFBuyback"
        case cfOtherFinancing = "CFOtherFinancing"
        case cfFxEffect = "CFFxEffect"; case cfCashChange = "CFCashChange"
        case cfOtherCashChange = "CFOtherCashChange"
        case accountsReceivable = "AccountsReceivable"
        case inventory = "Inventory"; case accountsPayable = "AccountsPayable"
        case workingCapital = "WorkingCapital"
        case dso = "DSO"; case dio = "DIO"; case dpo = "DPO"; case ccc = "CCC"
    }
}

// MARK: - YearEntry / MetricsResult

struct YearEntry: Codable {
    var fyEnd: String?
    var financialPeriod: String
    var rawData: RawData
    var calculatedData: CalculatedData

    enum CodingKeys: String, CodingKey {
        case fyEnd = "fy_end"
        case financialPeriod = "FinancialPeriod"
        case rawData = "RawData"
        case calculatedData = "CalculatedData"
    }
}

struct MetricsResult: Codable {
    var code: String?
    var latestFyEnd: String?
    var analysisYears: Int?
    var availableYears: Int?
    var years: [YearEntry]?
    var dataAvailability: String?
    var dataAvailabilityMessage: String?
    var dataValid: Bool?
    var validationMessage: String?
    /// 最新の通期（`years` の先頭）より後の年度で、上期だけ提出済みのもの。無ければ nil。
    var latestFirstHalf: FirstHalfIncome?

    enum CodingKeys: String, CodingKey {
        case latestFirstHalf = "latest_h1"
        case code; case latestFyEnd = "latest_fy_end"
        case analysisYears = "analysis_years"; case availableYears = "available_years"
        case years; case dataAvailability = "data_availability"
        case dataAvailabilityMessage = "data_availability_message"
        case dataValid = "data_valid"; case validationMessage = "validation_message"
    }
}

// MARK: - 上期（H1）

/// ある年度の上期（期首から6か月の累計）の売上高・純利益。金額は百万（通貨単位）。
struct FirstHalfIncome: Codable, Sendable, Equatable {
    var fyEnd: String
    var docID: String?
    var sales: Double?
    var operatingProfit: Double?
    var netProfit: Double?

    enum CodingKeys: String, CodingKey {
        case fyEnd = "fy_end"
        case docID = "doc_id"
        case sales
        case operatingProfit = "operating_profit"
        case netProfit = "net_profit"
    }

    // 欠落値も null で出す（公開応答の `latest_h1` と同じ形）。
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fyEnd, forKey: .fyEnd)
        try container.encode(docID, forKey: .docID)
        try container.encode(sales, forKey: .sales)
        try container.encode(operatingProfit, forKey: .operatingProfit)
        try container.encode(netProfit, forKey: .netProfit)
    }
}
