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
    /// 銀行の貸出金（期末残高）。
    var loans: Double?
    /// 銀行の預金と譲渡性預金の合計（期末残高）。
    var deposits: Double?
    /// 保険会社の連結規制ESR（％。手入力）。
    var esr: Double?
    var employees: Int?
    var totalAssets: Double?
    var currentAssets: Double?
    var nonCurrentAssets: Double?
    var currentLiabilities: Double?
    var netAssets: Double?
    /// 年度ごとの EPS（円/株）。`/financials` は返さない。アプリが `/shares` の history から入れる（`applyingEps`）。
    var eps: Double?
    /// 分割・併合が未補正だった EPS を直した倍率（EPS をこの値で割った）。補正した年度だけ。アプリで足す。応答には無い。
    var epsSplitFactor: Double?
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
        case loans
        case deposits
        case esr
        case employees
        case totalAssets = "total_assets"
        case currentAssets = "current_assets"
        case nonCurrentAssets = "non_current_assets"
        case currentLiabilities = "current_liabilities"
        case netAssets = "net_assets"
        case eps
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

    /// 利用者に出す文。原因の詳しい文（サーバーの 5xx・OS のエラー）は出さない。
    /// 404 だけは、何が無いかを伝えるサーバーの文をそのまま出す。
    var errorDescription: String? {
        let retry = "読み込めませんでした。少し待ってから、もう一度お試しください"
        switch self {
        case .http(let status, let message):
            switch status {
            case 404: return message
            case 429: return "アクセスが集中しています。少し待ってから再度お試しください"
            default: return retry
            }
        case .transport(let error):
            switch (error as? URLError)?.code {
            case .notConnectedToInternet, .dataNotAllowed:
                return "通信できません。通信環境を確認してください"
            default:
                return retry
            }
        case .badURL, .decoding, .hapisUnavailable:
            return retry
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
    /// 直せず桁が合わない年度（と、それより古い年度）の EPS は nil。
    /// 年度の対応は、通期の年度を期末の新しい順に並べて `years_ago` 番目に当てる（決算期変更で月が変わる会社や、
    /// 短い期を挟む会社でも、推移表は「期」を1つずつ並べているので並びで合う）。期末の間隔が長すぎて年度が抜けているとみなせる期から
    /// 先、および、決算月が変わっている会社で純利益と EPS の符号が食い違う期（対応が確かでない）は nil。
    /// 最新年度の書類 ID が history の書類 ID と違うとき（取り込みの時差）は、並びのずれを純利益÷EPS＝発行済株式数で確かめ、確かめられなければ nil。history に値の無い年度（5期より前、取れなかった期）は nil。
    func applyingEps(to years: [FinancialsYear]) -> [FinancialsYear] {
        var epsByEnd: [String: Double] = [:]
        var factorByEnd: [String: Double] = [:]
        if let latest = Format.latestYear(years) {
            let annual = years.filter { !$0.isFirstHalfOnly && !($0.fyEnd ?? "").isEmpty }
            let endByAgo = PeriodMatch.assign(periodEnds: annual.compactMap(\.fyEnd))
            // 決算月が変わっている会社だけ、並びの取り違えを符号で確かめる（優先配当などで黒字でも EPS がマイナスの会社を消さないため）。
            let monthChanged = Set(endByAgo.values.map { $0.dropFirst(5).prefix(2) }).count > 1
            let netProfitByEnd = Dictionary(
                annual.compactMap { year -> (String, Double)? in
                    guard let end = year.fyEnd, let net = year.netProfit else { return nil }
                    return (end, net)
                }, uniquingKeysWith: { first, _ in first })
            // 推移表の書類が財務の最新年度の書類と違う（取り込みの時差）ときは、推移表の並びが何期ずれているかを
            // 純利益 ÷ EPS ＝ 株数 で確かめる。確かめられなければ EPS は出さない。
            var shift: Int? = 0
            if latest.docId != docId {
                shift = PeriodMatch.shift(
                    history: history.map { (yearsAgo: $0.yearsAgo, eps: $0.eps, issuedShares: $0.issuedShares) },
                    netProfitByIndex: endByAgo.reduce(into: [:]) { out, pair in
                        if let net = netProfitByEnd[pair.value] { out[pair.key] = net }
                    })
            }
            if let shift {
                // 財務の並びの番号に合わせた推移表の点（財務に無い期は外す）。
                let points = history.compactMap { point -> SharesHistoryPoint? in
                    let index = point.yearsAgo - shift
                    guard index >= 0 else { return nil }
                    var copy = point
                    copy.yearsAgo = index
                    return copy
                }
                let adjustPoints = points.map {
                    SplitAdjust.Point(
                        yearsAgo: $0.yearsAgo, eps: $0.eps, bps: $0.bps, issuedShares: $0.issuedShares,
                        netProfit: endByAgo[$0.yearsAgo].flatMap { end in netProfitByEnd[end] })
                }
                let factors = SplitAdjust.factors(code: code, points: adjustPoints)
                let incomparable = SplitAdjust.incomparableYears(code: code, points: adjustPoints)
                for point in points {
                    guard let eps = point.eps, let end = endByAgo[point.yearsAgo],
                          !incomparable.contains(point.yearsAgo)
                    else { continue }
                    if monthChanged, let net = netProfitByEnd[end], net != 0, eps != 0, (net > 0) != (eps > 0) { continue }
                    let factor = factors[point.yearsAgo]
                    epsByEnd[end] = factor.map { eps / $0 } ?? eps
                    if let factor { factorByEnd[end] = factor }
                }
            }
        }
        return years.map { year in
            var copy = year
            if !year.isFirstHalfOnly, let end = year.fyEnd, !end.isEmpty {
                copy.eps = epsByEnd[end]
                copy.epsSplitFactor = factorByEnd[end]
            } else {
                copy.eps = nil
                copy.epsSplitFactor = nil
            }
            return copy
        }
    }
}

extension FinancialsResponse {
    /// EPS を `/shares` の history の値だけにした応答。`/shares` が取れなければ（404・未取り込み・通信失敗）EPS は全年度 nil。
    func withHistoryEps() async -> FinancialsResponse {
        var copy = self
        if var shares = try? await APIClient.shared.shares(code: code) {
            // 財務と shares の最新書類が食い違うときは、どちらかの端末キャッシュが古いことがある。
            // 向きは問わず（shares が新しくても財務が新しくても）、30分に1回だけ取り直して確かめる。
            if let latest = Format.latestYear(years), latest.docId != shares.docId,
                let fresh = await APIClient.shared.reconcileFinancialsAndShares(code: code)
            {
                copy.years = fresh.financials.years
                shares = fresh.shares
            }
            copy.years = shares.applyingEps(to: copy.years)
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
