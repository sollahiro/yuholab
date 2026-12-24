import Foundation

struct CompanyHit: Codable, Hashable, Identifiable {
    var code: String
    var name: String
    var sector: String?
    var market: String?
    var location: String?
    var iconURL: String?

    var id: String { code }

    enum CodingKeys: String, CodingKey {
        case code, name, sector, market, location
        case iconURL = "icon_url"
    }
}

struct FinancialsResponse: Codable {
    var schemaVersion: Int
    var code: String
    var name: String
    var sector: String
    var market: String
    /// 全年度が同じ通貨のときだけ値がある（混在は null）。年度ごとは `years[].currency`。
    var currency: String?
    /// キー → 単位コード（`currency_amount` は通貨の基本単位）。
    var units: [String: String]?
    var years: [FinancialsYear]
    /// 最新の通期より後の年度で、上期だけ提出済みのもの。無ければ nil（古いサーバーはキー無し）。
    var latestH1: FirstHalfAmounts?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case code, name, sector, market, currency, units, years
        case latestH1 = "latest_h1"
    }
}

/// ある年度の上期（期首から6か月の累計）。金額は通貨の基本単位。
struct FirstHalfAmounts: Codable, Hashable {
    var fyEnd: String
    var docId: String?
    var sales: Double?
    var netProfit: Double?

    enum CodingKeys: String, CodingKey {
        case fyEnd = "fy_end"
        case docId = "doc_id"
        case sales
        case netProfit = "net_profit"
    }
}

/// 公開 JSON の手書き。Summary（`/financials`）は水準値、Waterfall（`/waterfall`）はそれに増減分解を足す。
/// Core の内部型はコピーしない。画面が読むキーだけ持つ。
struct FinancialsYear: Codable, Hashable, Identifiable {
    var fyEnd: String?
    var financialPeriod: String?
    var docId: String?
    /// 金額の通貨（ISO 4217）。金額は通貨の基本単位（円なら円）。
    var currency: String?

    var sales: Double?
    var grossProfit: Double?
    var grossProfitMargin: Double?
    var sga: Double?
    var operatingProfit: Double?
    var operatingMargin: Double?
    var netProfit: Double?
    /// 同じ年度の上期（期首から6か月の累計）。下期 = 通期 − 上期。
    var h1Sales: Double?
    var h1NetProfit: Double?
    /// アプリで足す、通期より後の上期だけの年度（売上高・純利益は上期の値）。応答には無い。
    var isFirstHalfOnly = false
    var roic: Double?
    var roe: Double?
    var nopatMargin: Double?
    var investedCapitalTurnover: Double?
    var netMargin: Double?
    var assetTurnover: Double?
    var financialLeverage: Double?
    var netDe: Double?
    var netCash: Double?
    var cashEquivalents: Double?
    var interestBearingDebt: Double?
    var cfo: Double?
    var cfi: Double?
    /// 設備投資。CF 計算書の有形・無形固定資産などの取得による支出（正の値）。
    var capex: Double?
    /// 減価償却費。CF 計算書（営業CF）の減価償却費の行。
    var depreciation: Double?
    /// リース返済額。財務CFのリース債務・リース負債の返済（正の値）。行が無い会社は nil（フリーCFでは 0 として引く）。
    var leaseRepayment: Double?
    /// リース返済の取り方（`standard_tag`＝標準タグの行、`label`＝会社拡張のラベル）。
    var leaseRepaymentBasis: String?
    /// 自己資本比率（％）。有報の主要な経営指標等の当期の開示値。
    var equityRatio: Double?
    /// 銀行の連結普通株式等 Tier1 比率（％。国際統一基準の銀行だけ）。
    var cet1Ratio: Double?
    /// 銀行の連結自己資本比率（％。国内基準の銀行だけ）。
    var domesticCapitalRatio: Double?
    /// 保険会社の連結規制ESR（％。手入力）。
    var esr: Double?
    var employees: Int?
    var totalAssets: Double?
    var currentAssets: Double?
    var nonCurrentAssets: Double?
    var currentLiabilities: Double?
    var netAssets: Double?
    /// 最新 FY の Summary 一株当たり当期純利益。単位は円/株。
    var eps: Double?
    /// 分割・併合が未補正だった EPS を直した倍率（EPS をこの値で割った）。補正した年度だけ。アプリで足す。応答には無い。
    var epsSplitFactor: Double?
    /// 最新 FY の Summary 一株当たり純資産。単位は円/株。
    var bps: Double?
    /// 期末の発行済株式総数（自己株式を控除する前）。単位は株。
    var issuedShares: Double?

    var businessProfit: Double?
    var businessProfitMargin: Double?
    var businessProfitChange: Double?
    var salesChangeImpact: Double?
    var grossMarginChangeImpact: Double?
    var sgaChangeImpact: Double?

    /// 現金増減のブリッジ（Waterfall のみ）。CF の符号（収入が正、支出が負）。
    /// cfo + cfi + cff + cfFxEffect + cfOtherCashChange = cfCashChange。
    var cff: Double?
    var cfFxEffect: Double?
    var cfCashChange: Double?
    var cfOtherCashChange: Double?

    var id: String { fyEnd ?? docId ?? financialPeriod ?? "" }

    enum CodingKeys: String, CodingKey {
        case fyEnd = "fy_end"
        case financialPeriod = "financial_period"
        case docId = "doc_id"
        case currency
        case sales
        case grossProfit = "gross_profit"
        case grossProfitMargin = "gross_profit_margin"
        case sga
        case operatingProfit = "operating_profit"
        case operatingMargin = "operating_margin"
        case netProfit = "net_profit"
        case h1Sales = "h1_sales"
        case h1NetProfit = "h1_net_profit"
        case roic, roe
        case nopatMargin = "nopat_margin"
        case investedCapitalTurnover = "invested_capital_turnover"
        case netMargin = "net_margin"
        case assetTurnover = "asset_turnover"
        case financialLeverage = "financial_leverage"
        case netDe = "net_de"
        case netCash = "net_cash"
        case cashEquivalents = "cash_equivalents"
        case interestBearingDebt = "interest_bearing_debt"
        case cfo
        case cfi
        case capex
        case depreciation
        case leaseRepayment = "lease_repayment"
        case leaseRepaymentBasis = "lease_repayment_basis"
        case equityRatio = "equity_ratio"
        case cet1Ratio = "cet1_ratio"
        case domesticCapitalRatio = "domestic_capital_ratio"
        case esr
        case employees
        case totalAssets = "total_assets"
        case currentAssets = "current_assets"
        case nonCurrentAssets = "non_current_assets"
        case currentLiabilities = "current_liabilities"
        case netAssets = "net_assets"
        case eps
        case bps
        case issuedShares = "issued_shares"
        case businessProfit = "business_profit"
        case businessProfitMargin = "business_profit_margin"
        case businessProfitChange = "business_profit_change"
        case salesChangeImpact = "sales_change_impact"
        case grossMarginChangeImpact = "gross_margin_change_impact"
        case sgaChangeImpact = "sga_change_impact"
        case cff
        case cfFxEffect = "cf_fx_effect"
        case cfCashChange = "cf_cash_change"
        case cfOtherCashChange = "cf_other_cash_change"
    }
}

struct CompanyOverviewResponse: Codable {
    var schemaVersion: Int
    var code: String
    var overview: String
    var docId: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case code, overview
        case docId = "doc_id"
    }
}

struct APIErrorBody: Codable {
    var error: String?
    var status: Int?
    /// 404 の理由（例: `single_segment_disclosed`）。内訳の「該当なし」応答にだけ付く。
    var reason: String?
}

enum APIClientError: LocalizedError {
    case badURL
    case http(status: Int, message: String)
    case decoding(Error)
    case transport(Error)
    case hapisUnavailable

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "API の URL が不正です"
        case .http(let status, let message):
            if status == 429 {
                return "アクセスが集中しています。少し待ってから再度お試しください"
            }
            return message
        case .decoding:
            return "応答の形式を解釈できません"
        case .transport(let error):
            return error.localizedDescription
        case .hapisUnavailable:
            return "一時的に更新できません"
        }
    }
}


/// `GET /v1/companies/{code}/shares` の1期分（`history` の要素）。値の無い項目は null。
struct SharesHistoryPoint: Decodable, Sendable, Equatable {
    var yearsAgo: Int
    var eps: Double?
    var dilutedEps: Double?
    var bps: Double?
    var issuedShares: Double?
    var continuingEps: Double?

    private enum CodingKeys: String, CodingKey {
        case yearsAgo = "years_ago"
        case eps
        case dilutedEps = "diluted_eps"
        case bps
        case issuedShares = "issued_shares"
        case continuingEps = "continuing_eps"
    }
}

/// `GET /v1/companies/{code}/shares`。直近5期（最新年度が先頭）。
struct SharesResponse: Decodable, Sendable {
    var code: String
    var docId: String
    var currency: String
    var history: [SharesHistoryPoint]

    private enum CodingKeys: String, CodingKey {
        case code
        case docId = "doc_id"
        case currency
        case history
    }
}


extension SharesResponse {
    /// 財務の年度別 EPS を、最新有報の主要な経営指標等の推移（`history`）の値だけにする。
    /// EPS の正本は `/shares` の `history`。`/financials`・`/waterfall` の `eps` は使わない
    /// （サーバーが `eps` を返さなくなっても同じ表示になる）。
    /// 推移表は会社によって一部の年度の分割・併合の遡及修正が抜けるので、純利益・BPS・発行済株式数から
    /// 未補正の年度を見つけて直す（`SplitAdjust`）。直した年度は `epsSplitFactor` に倍率を入れる。
    /// 年度の対応は `years_ago` ではなく、最新年度の決算期末から数えた年・月で合わせる（決算期変更でずれないように）。
    /// 最新年度の書類 ID が history の書類 ID と違うとき（取り込みの時差）と、history に値の無い年度（5期より前、取れなかった期）は nil。
    func applyingEps(to years: [FinancialsYear]) -> [FinancialsYear] {
        var epsByEnd: [String: Double] = [:]
        var factorByEnd: [String: Double] = [:]
        if let latest = Format.latestYear(years), latest.docId == docId, let latestEnd = Self.yearMonth(latest.fyEnd) {
            let netProfitByEnd = Dictionary(
                years.compactMap { year -> (String, Double)? in
                    guard !year.isFirstHalfOnly, let end = Self.yearMonth(year.fyEnd), let net = year.netProfit else { return nil }
                    return ("\(end.year)-\(end.month)", net)
                }, uniquingKeysWith: { first, _ in first })
            func key(_ point: SharesHistoryPoint) -> String { "\(latestEnd.year - point.yearsAgo)-\(latestEnd.month)" }
            let factors = SplitAdjust.factors(points: history.map {
                SplitAdjust.Point(
                    yearsAgo: $0.yearsAgo, eps: $0.eps, bps: $0.bps, issuedShares: $0.issuedShares,
                    netProfit: netProfitByEnd[key($0)])
            })
            for point in history {
                guard let eps = point.eps else { continue }
                let factor = factors[point.yearsAgo]
                epsByEnd[key(point)] = factor.map { eps / $0 } ?? eps
                if let factor { factorByEnd[key(point)] = factor }
            }
        }
        return years.map { year in
            var copy = year
            if let end = Self.yearMonth(year.fyEnd) {
                let key = "\(end.year)-\(end.month)"
                copy.eps = epsByEnd[key]
                copy.epsSplitFactor = factorByEnd[key]
            } else {
                copy.eps = nil
                copy.epsSplitFactor = nil
            }
            return copy
        }
    }

    private static func yearMonth(_ fyEnd: String?) -> (year: Int, month: Int)? {
        guard let parts = fyEnd?.split(separator: "-"), parts.count >= 2,
              let year = Int(parts[0]), let month = Int(parts[1])
        else { return nil }
        return (year, month)
    }
}

extension FinancialsResponse {
    /// EPS を `/shares` の history の値だけにした応答。`/shares` が取れなければ（404・未取り込み・通信失敗）EPS は全年度 nil。
    func withHistoryEps() async -> FinancialsResponse {
        var copy = self
        if let shares = try? await APIClient.shared.shares(code: code) {
            copy.years = shares.applyingEps(to: years)
        } else {
            copy.years = years.map { year in
                var blank = year
                blank.eps = nil
                return blank
            }
        }
        return copy
    }
}
