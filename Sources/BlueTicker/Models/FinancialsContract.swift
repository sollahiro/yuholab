// financials API の公開契約（flatten 形）。サーバー・テストで共有する Codable 型。
//
// - ingest（computeFinancials → DB）と read（jsonObject()）のキー定義を CodingKeys に集約する。
// - 内部モデル（MetricsResult 等）は直シリアライズせず、公開用フラット形（snake_case）へ写像する。
// - 全キーを encode(to:) で符号化し、欠落値は null とする。
//
// Foundation のみ依存（NIO/Vapor 非依存）。

import Foundation

/// 財務取り込み（通期）の計算結果。「対象外」（有報未提出等）と「失敗」（抽出不可）を区別する。
/// ingest サマリで前者を failed カウントへ混入させない。
public enum FinancialsComputeResult: Sendable {
    case success(FinancialsResponse)
    case notApplicable
    case failed
}

/// Neon `company_financials.cache_version`。財務計算ロジックまたは本契約の意味変更時のみバンプ。
/// `blueTickerVersion` とは独立。経緯は Git。
/// 一部の項目の取り方だけを変えた版は、`financialsFieldChangesByVersion` にその項目を書く
/// （前の版の行はその項目だけを組み直す。`FinancialsFieldPatch.swift`）。
public let companyFinancialsCacheVersion = "fin-v26"

/// financials read（REST）が 200 を返す最低計算バージョン番号（`fin-vN` の N）。
/// **明示指定**であり、「現行から 2 つ前」のような機械オフセットではない。人手で上げる。
/// ingest の stale 判定・書き込みは常に `companyFinancialsCacheVersion`。床未満の行は 404。
/// 床の引き上げは、該当旧版の stale 消化が終わってから行う（引き上げ後に servable 穴を作らない）。
/// 不変条件: `companyFinancialsMinServableVersion` ≤ 現行 `fin-vN` の N。
public let companyFinancialsMinServableVersion = 4

/// `fin-vN` 形式から世代番号 N を取り出す。パース不能なら nil（非 servable 扱い）。
public func companyFinancialsCacheVersionNumber(_ version: String) -> Int? {
    guard version.hasPrefix("fin-v") else { return nil }
    let suffix = version.dropFirst("fin-v".count)
    guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber), let n = Int(suffix) else { return nil }
    return n
}

/// 格納行の `cache_version` が read 床以上か。文字列辞書順比較は使わない（`fin-v10` 対策）。
public func isServableCompanyFinancialsCacheVersion(_ version: String) -> Bool {
    guard let n = companyFinancialsCacheVersionNumber(version) else { return false }
    return n >= companyFinancialsMinServableVersion
}

// MARK: - 正本組立指紋（タスク #11）

/// `company_financials` 組立が読む正本の現行 `cache_version` を固定順で連結した指紋。
/// statement / notes / breakdown の抽出世代が変わったら `fin-vN` を上げなくても再組立する。
/// IA 配線だけの変更では指紋も `fin-vN` も変えない。
/// 設備投資等の概要の breakdown は 2026-12-13 に外した（capex は statement の CF 本表から取る）。
///
/// 対象は Summary 水準値が実際に読む正本だけ（PPE / goodwill 明細、business / geography 軸は含めない）。
public func financialsAssemblyFingerprint() -> String {
    [
        statementCacheVersion,
        perShareInformationNoteCacheVersion,
        issuedSharesAndCapitalNoteCacheVersion,
        borrowingsScheduleNoteCacheVersion,
        leaseLiabilitiesNoteCacheVersion,
        employeesBreakdownCacheVersion,
        researchAndDevelopmentBreakdownCacheVersion,
        interestBearingDebtBreakdownCacheVersion,
    ].joined(separator: "|")
}

/// 格納指紋が現行組立と一致するか。列導入前の NULL は不一致（再組立対象）。
public func isCurrentFinancialsAssemblyFingerprint(_ stored: String?) -> Bool {
    stored == financialsAssemblyFingerprint()
}

/// 組立の正本から外した抽出世代と、それだけを読んでいた項目。
private let retiredFinancialsAssemblySources: [String: Set<FinancialsPatchField>] = [
    "breakdown-capital-expenditures-overview-v3": [.capex]
]

/// 格納指紋の行に `fields` の項目だけの組み直しをしてよいか。現行と一致するか、違いが外した正本だけで、
/// その正本を読んでいた項目がすべて `fields` に入っていれば真（読み直せば現行の組立と同じになる）。
public func isFieldPatchableFinancialsAssemblyFingerprint(
    _ stored: String?, fields: Set<FinancialsPatchField>
) -> Bool {
    guard let stored else { return false }
    let kept = stored.split(separator: "|").map(String.init).filter { source in
        retiredFinancialsAssemblySources[source]?.isSubset(of: fields) != true
    }
    return isCurrentFinancialsAssemblyFingerprint(kept.joined(separator: "|"))
}

// MARK: - フィールド正本（Summary 水準値の source 表、タスク #4）
//
// **正本抽出の原則**: Summary 生値は statement / notes / breakdown のみ。
// 組立は計算できることが前提。statement で取れればそれ、なければ notes、なければ breakdown。
// employees / rd は breakdown 分母が正本（PL の研究開発行は使わない）。
// 1 値を複数源から足さない。notes の表パースは notes 側。
//
// `FinancialsYear` の各公開フィールドについて「誰が正本か」と現行組立経路を固定する。
// 詳細・着手タスクは `docs/financials-summary-separation.md` が正本。本表は契約近傍の索引。
//
// 凡例:
// - **正本**: 値の意味的な出所（将来はここだけを信頼する）
// - **現行**: いま `IndividualAnalyzer` が実際に読む経路
// - **状態**: `done` = 正本パススルー済み / `extractor` = 旧 Extractor 直読み / `derived` = 他フィールドから再計算
//
// | フィールド | 正本 | 現行 | 状態 |
// |---|---|---|---|
// | sales, operating_profit, net_profit | statement（PL。net_profit は親会社帰属が SS のみなら changes_in_equity） | StatementFinancialsResolver | done |
// | （銀行業）operating_profit, op_label, sga, sga_label | 銀行判定（`Xbrl.isBankFiling`、IBD と同じ。預金マーカー `DepositsLiabilitiesBNK` または EDINET 提出者業種＝銀行業。ゆうちょ 7182 は後者）で営業利益行が無い銀行は operating_profit = 業務純益（業務粗利益 − 営業経費 `GeneralAndAdministrativeExpensesOEBNK`。持分法は足さない）、op_label「業務純益」、sga = 営業経費、sga_label「営業経費」。営業経費か業務粗利益が無ければ operating_profit / sga とも null（経常利益・差額で埋めない）。sga_label は販管費行のラベルが「販売費及び一般管理費」以外のときだけ入る（銀行「営業経費」、ガス「供給販売費及び一般管理費」、商品先物「営業費用」、一般管理費だけの PL「一般管理費」、「事業費用」）。それ以外は null（2026-10-12） | StatementFinancialsResolver.bankNetBusinessProfit | done |
// | gross_profit, sga | statement（income_statement 行）。GP は売上総利益（売上高−売上原価。両方ある年だけ。原価欠測を売上コピーしない）。営業総利益（営業収益合計−営業原価合計）が併記され販管費がその直上なら営業総利益。無ければ営業収益−営業費用+販管費、その次に銀行業務粗利益。sga は販管費合計タグ、無ければ保険の営業費・事業費、業種別合計（ガス「供給販売費及び一般管理費」、商品先物「営業費用合計」、IFRS 継続事業の販管費）、IFRS 販売費＋一般管理費、販売費行の無い PL の1行（「一般管理費」「事業費用」）、それも無ければ GP..OP 間の既存1行を Jev が選ぶ（値は発明しない。GP−OP ±1百万円、またはその他の収益・費用でギャップ説明。銀行・保険・失敗は null）。未開示は null（GP − OP の差額で埋めない） | StatementFinancialsResolver（#5c） / SgaLineJevPicker | done |
// | total_assets, current_assets, non_current_assets | statement（balance_sheet 行） | StatementFinancialsResolver（#5b-1） | done |
// | current_liabilities, non_current_liabilities, net_assets | statement | StatementFinancialsResolver（#5b-1） | done |
// | ppe_total | statement | StatementFinancialsResolver（#5b-1） | done |
// | accounts_receivable, inventory, accounts_payable | statement | StatementFinancialsResolver（#5b-1） | done |
// | cash_equivalents | statement | StatementFinancialsResolver（#5b-1） | done |
// | cfo, cfi | statement（cash_flow 合計行。IFRS は `NetCashProvidedByUsedIn*ActivitiesIFRS`。Summary は使わない） | StatementFinancialsResolver（#5c） | done |
// | dividend_paid_cf | statement | StatementFinancialsResolver（#5b-1） | done |
// | cff, cf_fx_effect, cf_cash_change, cf_other_cash_change | statement CF 本表行（Waterfall 専用） | StatementFinancialsResolver | done |
// | eps / bps | 公開しない（2026-12-15 廃止）。1株当たりの値は `get_shares` の `history`（株式分割の遡及修正済み）が正本 | — | removed |
// | issued_shares | notes `issued_shares_and_capital`（as_of_period_end） | StatementNotesResolver.financialsCanonicalIssuedShares | done |
// | capex | statement CF 本表の固定資産の取得による支出（支出を正）。投資CFの有形固定資産・無形固定資産（合算行・ソフトウェアを含む）・投資不動産・探鉱・評価資産と開発・生産資産の取得 ＋ 賃貸・レンタル・リース用資産の取得（投資CF・営業CFとも）。長期前払費用・使用権資産・除却による支出・リース債権／リース投資資産は含めない。行が無ければ null（設備投資等の概要の総額は 2026-12 に廃止） | CapexDepreciationResolver.capex | done |
// | depreciation | statement CF 本表の営業CFの減価償却費（標準タグ `DepreciationAndAmortizationOpeCF(IFRS)`、無ければ「減価償却」か「有形固定資産…減価償却費」で始まる行。区分の付かない営業CFタグの行も読む）。無形固定資産・ソフトウェア・賃貸資産・リース車両等の償却を別行で開示する会社は足す。本体が有形固定資産だけの行なら「その他の償却費」も足す。本体がどれにも当たらない会社は賃貸・レンタル・社用資産やソフトウェアの償却費の行を使う。除却損・売却原価が混ざる行は足さない（のれん・長期前払費用・顧客関連資産・コンテンツ等は足さない）。IFRS は使用権資産の減価償却を含む。行が無ければ null | CapexDepreciationResolver.depreciation | done |
// | lease_repayment, lease_repayment_basis | 財務CFのリース債務・リース負債の返済（支出を正、百万円）。会計基準を問わず、本表の財務CFに行があれば入れる（標準タグ `RepaymentsOfLeaseObligationsFinCF` ほか。標準タグが無い会社は「リース債務／リース負債の返済・支払」のラベル。借入・社債・利息・リースバックの収入は含めない）。基準は `lease_repayment_basis`＝`standard_tag`（標準タグの行）／`label`（会社拡張のラベル）。行が無ければ両方 null（アプリはフリーCF＝営業CF−設備投資−リース返済で 0 として引く）。注記だけで開示する会社の読み取りは後の段階（basis `note`）。旧 `cfc`（営業CF＋投資CF）は残す。`--fields lease_repayment` で項目だけ取り込める（2026-12-16） | LeaseRepaymentResolver | done |
// | equity_ratio | 主要な経営指標等の推移の当期の開示値（％）をそのまま読む（計算し直さない）。日本基準 `EquityToAssetRatioSummaryOfBusinessResults`、IFRS `RatioOfOwnersEquityToGrossAssetsIFRSSummaryOfBusinessResults`（`EquityToAssetRatioIFRS…` は 1 株当たり純資産なので使わない）、JMIS・US-GAAP の同名タグ。連結（接尾辞なしの文脈）を優先し、連結を作らない会社は `_NonConsolidatedMember`。銀行は純資産ベースの開示値（規制比率ではない）。`--fields equity_ratio` で項目だけ取り込める（2026-12-15） | EquityRatioResolver | done |
// | cet1_ratio, domestic_capital_ratio | 銀行だけ（RORA と同じ判定）。MD&A の自己資本比率の表（RORA の分母と同じ表。RWA が検算に通った表だけ）。国際統一基準の表の連結普通株式等 Tier1 比率は `cet1_ratio`（資本の額 ÷ RWA で検算）、国内基準の表の連結自己資本比率（連結なしは単体）は `domestic_capital_ratio`。銀行ごとにどちらか一方だけ値、もう一方は null。タグは無い（主要な経営指標等に規制比率のタグは使われていない）。`--fields cet1_ratio,domestic_capital_ratio` で項目だけ取り込める（2026-12-15） | BankRiskWeightedAssets.capital | done |
// | loans, deposits | 銀行だけ（RORA と同じ判定）。貸借対照表の期末の貸出金 `LoansAndBillsDiscountedAssetsBNK` と、預金（`DepositsLiabilitiesBNK`、ゆうちょは `DepositsLiabilities`）＋譲渡性預金 `NegotiableCertificatesOfDepositLiabilitiesBNK`。連結を優先し、無ければ単体（同じ文脈から読む）。預貸率はクライアントが loans ÷ deposits で計算する。`--fields loans,deposits` で項目だけ取り込める（2026-12-30） | BankLoanDepositResolver | done |
// | esr | 保険会社の連結規制ESR（％）。有報からは取らず、開示資料からの手入力（company_solvency_ratios）を読み出し時に fy_end で重ねる。保険10社以外と値のない年は null | StoredSolvencyRatios / withSolvencyRatios | done |
// | dividend_ss | statement SS 行（US-GAAP も HTML SS 合計列。減少額は負 → キャッシュアウト正） | StatementFinancialsResolver（#5c） | done |
// | employees | 有報の従業員数（連結。連結の当期が空のときは提出会社の非連結の当期値）。breakdown は経由しない（`employees` 軸は 2026-12 に廃止） | BreakdownFinancialsResolver.financialsCanonicalEmployees → EmployeesExtractor | done |
// | rd | breakdown `research_and_development` 分母 | BreakdownFinancialsResolver.financialsCanonicalRd | done |
// | interest_bearing_debt | breakdown `interest_bearing_debt` 軸の合計（軸と同じ decider。銀行は bank components 行）。軸が needs_review / not_found / 解決不能なら既存 IBDExtractor.extractCanonical 値をそのまま使い、内部 method `legacy_ibd_extractor_fallback` と warnings に理由を残す（公開フィールドは増やさない。null へ退行させない）。無借金の 0 は旧 Extractor の zero_debt のまま。銀行・証券・保険（提出者業種。例外 7148）は null | BreakdownFinancialsResolver.financialsCanonicalInterestBearingDebt | done |
// | interest_expense | statement PL 行（US-GAAP は △ を絶対値）。無ければ IFRS notes の支払利息タグ / TextBlock（PL の FinanceCostsIFRS は使わない） | StatementFinancialsResolver / StatementNotesResolver.financialsCanonicalInterestExpense | done |
// | buyback_ss | statement SS 行（US-GAAP は HTML の取得行。△ はキャッシュアウト正。CF へは落とさない） | StatementFinancialsResolver | done |
// | buyback_cf | statement CF 行（標準タグ → 財務CFの行見出し。キャッシュアウト正） | StatementFinancialsResolver | done |
// | h1_sales, h1_operating_profit, h1_net_profit, h1_doc_id, 封筒 latest_h1 | 例外: 半期報告書(160)・第2四半期報告書(140) の当期累計タグ（業績カード専用。statement 正本は通らない。通期の組立では読まず、`financials-h1` 取り込みが書類ごとに格納行へ足す。通期の組み直しは格納行から引き継ぐ。`docs/financials-summary-separation.md`「上期（H1）」。上期の営業利益は通期の営業利益が「営業利益」の年度だけ（業務純益・経常利益・事業利益の年度は null）） | FirstHalfIncomeResolver / firstHalfTargets / FinancialsResponse.applyFirstHalf・carryOverFirstHalf | extractor |
// | gross_profit_margin, operating_margin, nopat, nopat_margin | 派生（入力フィールドの組立後に再計算）。銀行・証券・保険（例外 7148）は nopat も null。営業利益より前（営業費用内）に金融費用がある会社（リース・信販・消費者金融・オリックス型）は、nopat に金融費用を足し戻し、interest_expense もその金融費用にする（2026-11-08） | IndividualAnalyzer 内計算 / StatementFinancialsResolver.operatingFinanceCost | derived |
// | roe, roic, net_cash, net_de, working_capital, dso/dio/dpo/ccc | 派生 | IndividualAnalyzer / Waterfall 投影 | derived |
// | （金融業）net_cash, net_de, roic, nopat_margin, invested_capital_turnover | 銀行（IBD の `isBank` = `DepositsLiabilitiesBNK` または EDINET 提出者業種＝銀行業）と、証券・保険（EDINET 提出者業種。全会計基準。その他金融業は対象外。2026-11-08）は null。預金を IBD に含めないため有利子負債ベースの比率は意味を持たない（2026-10-12）。interest_bearing_debt は残す。Waterfall の net_cash_change / debt_change_impact も null。例外: 銀行（IBD の `isBank` または提出者業種＝銀行業）の `roic` は RORA = 親会社株主に帰属する当期純利益 ÷ 期末リスク・アセット（％。MD&A の連結自己資本比率の表から `BankRiskWeightedAssets`。連結なしは単体。検算に合わなければ null）。キーは増やさず、iOS は sector＝銀行業のとき「RORA」と表示する。証券・保険は null のまま（2026-12-06） | IndividualAnalyzer.applyInterestBearingDebtRatios / FinancialsYear.withholdsBankRatios | derived |
// | business_profit*, net_margin / asset_turnover / financial_leverage（ROE デュポン3要素）, *_change_impact | Waterfall 専用派生（ROE・ROIC の前年差要因分解は 2026-10-28 廃止）。販管費が無い年の GP − OP 差額は Waterfall 内だけで使い sga へ書き戻さない。銀行は business_profit = 業務純益（= Summary operating_profit）で、既存3スロットに経常収益差・業務粗利益率差・営業経費差を入れ、和が前年差に一致する。両期の経常収益・業務粗利益・営業経費が揃わなければ前年差は null | Waterfall 関数（analysisOnlyKeys） | derived |
//
// Summary 非搭載（正本 API のみ、組立対象外）: goodwill 明細、PPE 区分明細、借入明細。

// MARK: - 年度エントリ（フラット形）

struct FinancialsYear: Codable, Sendable {
    var fyEnd: String?
    var financialPeriod: String?
    var curPerType: String?
    var docId: String?
    /// 金額の通貨（ISO 4217）。nil は円（通貨を持つ前の格納行）。
    var currency: String?
    var salesLabel: String?
    var grossProfitLabel: String?
    var opLabel: String?
    var sgaLabel: String?

    var sales: Double?
    var grossProfit: Double?
    var grossProfitMargin: Double?
    var sga: Double?
    var operatingProfit: Double?
    var operatingMargin: Double?
    var nopat: Double?
    var netProfit: Double?
    var effectiveTaxRate: Double?

    // 同じ年度の上期（期首から6か月の累計）。下期 = 通期 − 上期。
    var h1Sales: Double?
    var h1OperatingProfit: Double?
    var h1NetProfit: Double?
    var h1DocId: String?

    var roe: Double?
    var roic: Double?
    var nopatMargin: Double?
    var investedCapitalTurnover: Double?
    var interestBearingDebt: Double?
    var interestExpense: Double?

    var totalAssets: Double?
    var currentAssets: Double?
    var nonCurrentAssets: Double?
    var ppeTotal: Double?
    var currentLiabilities: Double?
    var nonCurrentLiabilities: Double?
    var netAssets: Double?
    var accountsReceivable: Double?
    var inventory: Double?
    var accountsPayable: Double?
    var workingCapital: Double?

    var cashEquivalents: Double?
    var netCash: Double?
    var netDe: Double?
    var cfo: Double?
    var cfi: Double?
    var capex: Double?
    var depreciation: Double?
    var leaseRepayment: Double?
    var leaseRepaymentBasis: String?
    var equityRatio: Double?
    var cet1Ratio: Double?
    var domesticCapitalRatio: Double?
    /// 銀行の貸出金（百万通貨単位）。
    var loans: Double?
    /// 銀行の預金と譲渡性預金の合計（百万通貨単位）。
    var deposits: Double?
    /// 保険会社の連結規制ESR（％）。手入力の行（`company_solvency_ratios`）を読み取り時に重ねる。格納行には入れない。
    var esr: Double?
    var buybackSS: Double?
    var rd: Double?
    var buybackCF: Double?
    var dividendSs: Double?
    var dividendPaidCf: Double?

    // 資金配分（現金増減ブリッジ）。CF の符号（収入が正、支出が負）。Waterfall 専用。
    var cff: Double?
    var cfFxEffect: Double?
    var cfCashChange: Double?
    var cfOtherCashChange: Double?

    var issuedShares: Double?
    var employees: Int?

    // 増減分析（事業利益）と ROE のデュポン3要素
    var businessProfit: Double?
    var businessProfitMargin: Double?
    var businessProfitChange: Double?
    var salesChangeImpact: Double?
    var grossMarginChangeImpact: Double?
    var sgaChangeImpact: Double?
    var netMargin: Double?
    var assetTurnover: Double?
    var financialLeverage: Double?

    // 運転資本・CCC
    var dso: Double?
    var dio: Double?
    var dpo: Double?
    var ccc: Double?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case fyEnd = "fy_end"
        case financialPeriod = "financial_period"
        case curPerType = "cur_per_type"
        case docId = "doc_id"
        case currency
        case salesLabel = "sales_label"
        case grossProfitLabel = "gross_profit_label"
        case opLabel = "op_label"
        case sgaLabel = "sga_label"
        case sales
        case grossProfit = "gross_profit"
        case grossProfitMargin = "gross_profit_margin"
        case sga
        case operatingProfit = "operating_profit"
        case operatingMargin = "operating_margin"
        case nopat
        case netProfit = "net_profit"
        case effectiveTaxRate = "effective_tax_rate"
        case h1Sales = "h1_sales"
        case h1OperatingProfit = "h1_operating_profit"
        case h1NetProfit = "h1_net_profit"
        case h1DocId = "h1_doc_id"
        case roe
        case roic
        case nopatMargin = "nopat_margin"
        case investedCapitalTurnover = "invested_capital_turnover"
        case interestBearingDebt = "interest_bearing_debt"
        case interestExpense = "interest_expense"
        case totalAssets = "total_assets"
        case currentAssets = "current_assets"
        case nonCurrentAssets = "non_current_assets"
        case ppeTotal = "ppe_total"
        case currentLiabilities = "current_liabilities"
        case nonCurrentLiabilities = "non_current_liabilities"
        case netAssets = "net_assets"
        case accountsReceivable = "accounts_receivable"
        case inventory
        case accountsPayable = "accounts_payable"
        case workingCapital = "working_capital"
        case cashEquivalents = "cash_equivalents"
        case netCash = "net_cash"
        case netDe = "net_de"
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
        case esr = "esr"
        case buybackSS = "buyback_ss"
        case rd
        case buybackCF = "buyback_cf"
        case dividendSs = "dividend_ss"
        case dividendPaidCf = "dividend_paid_cf"
        case cff
        case cfFxEffect = "cf_fx_effect"
        case cfCashChange = "cf_cash_change"
        case cfOtherCashChange = "cf_other_cash_change"
        case issuedShares = "issued_shares"
        case employees
        case businessProfit = "business_profit"
        case businessProfitMargin = "business_profit_margin"
        case businessProfitChange = "business_profit_change"
        case salesChangeImpact = "sales_change_impact"
        case grossMarginChangeImpact = "gross_margin_change_impact"
        case sgaChangeImpact = "sga_change_impact"
        case netMargin = "net_margin"
        case assetTurnover = "asset_turnover"
        case financialLeverage = "financial_leverage"
        case dso
        case dio
        case dpo
        case ccc
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // `CodingKeys` 網羅。新しい case を足したらここがコンパイルエラーになる。
        for key in CodingKeys.allCases {
            switch key {
            case .fyEnd: try container.encode(fyEnd, forKey: key)
            case .financialPeriod: try container.encode(financialPeriod, forKey: key)
            case .curPerType: try container.encode(curPerType, forKey: key)
            case .docId: try container.encode(docId, forKey: key)
            case .currency: try container.encode(currency ?? AmountUnit.jpy, forKey: key)
            case .salesLabel: try container.encode(salesLabel, forKey: key)
            case .grossProfitLabel: try container.encode(grossProfitLabel, forKey: key)
            case .opLabel: try container.encode(opLabel, forKey: key)
            case .sgaLabel: try container.encode(sgaLabel, forKey: key)
            case .sales: try container.encode(sales, forKey: key)
            case .grossProfit: try container.encode(grossProfit, forKey: key)
            case .grossProfitMargin: try container.encode(grossProfitMargin, forKey: key)
            case .sga: try container.encode(sga, forKey: key)
            case .operatingProfit: try container.encode(operatingProfit, forKey: key)
            case .operatingMargin: try container.encode(operatingMargin, forKey: key)
            case .nopat: try container.encode(nopat, forKey: key)
            case .netProfit: try container.encode(netProfit, forKey: key)
            case .effectiveTaxRate: try container.encode(effectiveTaxRate, forKey: key)
            case .h1Sales: try container.encode(h1Sales, forKey: key)
            case .h1OperatingProfit: try container.encode(h1OperatingProfit, forKey: key)
            case .h1NetProfit: try container.encode(h1NetProfit, forKey: key)
            case .h1DocId: try container.encode(h1DocId, forKey: key)
            case .roe: try container.encode(roe, forKey: key)
            case .roic: try container.encode(roic, forKey: key)
            case .nopatMargin: try container.encode(nopatMargin, forKey: key)
            case .investedCapitalTurnover: try container.encode(investedCapitalTurnover, forKey: key)
            case .interestBearingDebt: try container.encode(interestBearingDebt, forKey: key)
            case .interestExpense: try container.encode(interestExpense, forKey: key)
            case .totalAssets: try container.encode(totalAssets, forKey: key)
            case .currentAssets: try container.encode(currentAssets, forKey: key)
            case .nonCurrentAssets: try container.encode(nonCurrentAssets, forKey: key)
            case .ppeTotal: try container.encode(ppeTotal, forKey: key)
            case .currentLiabilities: try container.encode(currentLiabilities, forKey: key)
            case .nonCurrentLiabilities: try container.encode(nonCurrentLiabilities, forKey: key)
            case .netAssets: try container.encode(netAssets, forKey: key)
            case .accountsReceivable: try container.encode(accountsReceivable, forKey: key)
            case .inventory: try container.encode(inventory, forKey: key)
            case .accountsPayable: try container.encode(accountsPayable, forKey: key)
            case .workingCapital: try container.encode(workingCapital, forKey: key)
            case .cashEquivalents: try container.encode(cashEquivalents, forKey: key)
            case .netCash: try container.encode(netCash, forKey: key)
            case .netDe: try container.encode(netDe, forKey: key)
            case .cfo: try container.encode(cfo, forKey: key)
            case .cfi: try container.encode(cfi, forKey: key)
            case .capex: try container.encode(capex, forKey: key)
            case .depreciation: try container.encode(depreciation, forKey: key)
            case .leaseRepayment: try container.encode(leaseRepayment, forKey: key)
            case .leaseRepaymentBasis: try container.encode(leaseRepaymentBasis, forKey: key)
            case .equityRatio: try container.encode(equityRatio, forKey: key)
            case .cet1Ratio: try container.encode(cet1Ratio, forKey: key)
            case .domesticCapitalRatio: try container.encode(domesticCapitalRatio, forKey: key)
            case .loans: try container.encode(loans, forKey: key)
            case .deposits: try container.encode(deposits, forKey: key)
            case .esr: try container.encode(esr, forKey: key)
            case .buybackSS: try container.encode(buybackSS, forKey: key)
            case .rd: try container.encode(rd, forKey: key)
            case .buybackCF: try container.encode(buybackCF, forKey: key)
            case .dividendSs: try container.encode(dividendSs, forKey: key)
            case .dividendPaidCf: try container.encode(dividendPaidCf, forKey: key)
            case .cff: try container.encode(cff, forKey: key)
            case .cfFxEffect: try container.encode(cfFxEffect, forKey: key)
            case .cfCashChange: try container.encode(cfCashChange, forKey: key)
            case .cfOtherCashChange: try container.encode(cfOtherCashChange, forKey: key)
            case .issuedShares: try container.encode(issuedShares, forKey: key)
            case .employees: try container.encode(employees, forKey: key)
            case .businessProfit: try container.encode(businessProfit, forKey: key)
            case .businessProfitMargin: try container.encode(businessProfitMargin, forKey: key)
            case .businessProfitChange: try container.encode(businessProfitChange, forKey: key)
            case .salesChangeImpact: try container.encode(salesChangeImpact, forKey: key)
            case .grossMarginChangeImpact: try container.encode(grossMarginChangeImpact, forKey: key)
            case .sgaChangeImpact: try container.encode(sgaChangeImpact, forKey: key)
            case .netMargin: try container.encode(netMargin, forKey: key)
            case .assetTurnover: try container.encode(assetTurnover, forKey: key)
            case .financialLeverage: try container.encode(financialLeverage, forKey: key)
            case .dso: try container.encode(dso, forKey: key)
            case .dio: try container.encode(dio, forKey: key)
            case .dpo: try container.encode(dpo, forKey: key)
            case .ccc: try container.encode(ccc, forKey: key)
            }
        }
    }
}

extension FinancialsYear {
    /// 内部モデル（YearEntry）→ 公開フラット形。サーバー側で使う。
    init(_ entry: YearEntry) {
        let raw = entry.rawData
        let calc = entry.calculatedData
        fyEnd = entry.fyEnd
        financialPeriod = entry.financialPeriod
        curPerType = raw.curPerType
        docId = calc.docID
        currency = raw.currency
        salesLabel = raw.salesLabel
        grossProfitLabel = calc.grossProfitLabel
        opLabel = calc.opLabel
        sgaLabel = calc.sgaLabel

        sales = raw.sales
        grossProfit = calc.grossProfit
        grossProfitMargin = calc.grossProfitMargin
        sga = calc.sellingGeneralAdministrativeExpenses
        operatingProfit = raw.op
        operatingMargin = calc.operatingMargin
        nopat = calc.nopat
        netProfit = raw.np
        effectiveTaxRate = calc.effectiveTaxRate
        h1Sales = raw.h1Sales
        h1OperatingProfit = raw.h1OP
        h1NetProfit = raw.h1NP
        h1DocId = raw.h1DocID

        roe = calc.roe
        roic = calc.roic
        nopatMargin = calc.nopatMargin
        investedCapitalTurnover = calc.investedCapitalTurnover
        interestBearingDebt = calc.interestBearingDebt
        interestExpense = calc.interestExpense

        totalAssets = calc.totalAssets
        currentAssets = calc.currentAssets
        nonCurrentAssets = calc.nonCurrentAssets
        ppeTotal = calc.ppeTotal
        currentLiabilities = calc.currentLiabilities
        nonCurrentLiabilities = calc.nonCurrentLiabilities
        netAssets = calc.netAssets
        accountsReceivable = calc.accountsReceivable
        inventory = calc.inventory
        accountsPayable = calc.accountsPayable
        workingCapital = calc.workingCapital

        cashEquivalents = raw.cashEq
        netCash = calc.netCash
        netDe = calc.netDE
        cfo = raw.cfo
        cfi = raw.cfi
        capex = raw.capex
        depreciation = raw.depreciation
        leaseRepayment = raw.leaseRepayment
        leaseRepaymentBasis = raw.leaseRepaymentBasis
        equityRatio = raw.equityRatio
        cet1Ratio = raw.cet1Ratio
        domesticCapitalRatio = raw.domesticCapitalRatio
        loans = raw.loans
        deposits = raw.deposits
        buybackSS = raw.buyback
        rd = raw.rd
        buybackCF = calc.cfTreasuryStock
        dividendSs = calc.dividendSS
        dividendPaidCf = calc.dividendPaidCF
        cff = calc.cff
        cfFxEffect = calc.cfFxEffect
        cfCashChange = calc.cfCashChange
        cfOtherCashChange = calc.cfOtherCashChange

        issuedShares = raw.shOutFY
        employees = calc.employees

        businessProfit = calc.businessProfit
        businessProfitMargin = calc.businessProfitMargin
        businessProfitChange = calc.businessProfitChange
        salesChangeImpact = calc.salesChangeImpact
        grossMarginChangeImpact = calc.grossMarginChangeImpact
        sgaChangeImpact = calc.sgaChangeImpact
        netMargin = calc.netMargin
        assetTurnover = calc.assetTurnover
        financialLeverage = calc.financialLeverage

        dso = calc.dso
        dio = calc.dio
        dpo = calc.dpo
        ccc = calc.ccc
    }

    /// 公開フラット形 → 内部モデル（YearEntry）。
    /// レンダラが参照するフィールドのみ詰める（その他は nil）。
    func toYearEntry() -> YearEntry {
        var raw = RawData.blank
        raw.curPerType = curPerType
        raw.currency = currency
        raw.salesLabel = salesLabel
        raw.sales = sales
        raw.op = operatingProfit
        raw.np = netProfit
        raw.cfo = cfo
        raw.cfi = cfi
        raw.capex = capex
        raw.depreciation = depreciation
        raw.leaseRepayment = leaseRepayment
        raw.leaseRepaymentBasis = leaseRepaymentBasis
        raw.equityRatio = equityRatio
        raw.cet1Ratio = cet1Ratio
        raw.domesticCapitalRatio = domesticCapitalRatio
        raw.loans = loans
        raw.deposits = deposits
        raw.buyback = buybackSS
        raw.rd = rd
        raw.shOutFY = issuedShares
        raw.cashEq = cashEquivalents
        raw.h1Sales = h1Sales
        raw.h1OP = h1OperatingProfit
        raw.h1NP = h1NetProfit
        raw.h1DocID = h1DocId

        var calc = CalculatedData.blank
        calc.docID = docId
        calc.grossProfit = grossProfit
        calc.grossProfitMargin = grossProfitMargin
        calc.grossProfitLabel = grossProfitLabel
        calc.sellingGeneralAdministrativeExpenses = sga
        calc.operatingMargin = operatingMargin
        calc.opLabel = opLabel
        calc.sgaLabel = sgaLabel
        calc.nopat = nopat
        calc.effectiveTaxRate = effectiveTaxRate
        calc.roe = roe
        calc.roic = roic
        calc.nopatMargin = nopatMargin
        calc.investedCapitalTurnover = investedCapitalTurnover
        calc.interestBearingDebt = interestBearingDebt
        calc.interestExpense = interestExpense
        calc.totalAssets = totalAssets
        calc.currentAssets = currentAssets
        calc.nonCurrentAssets = nonCurrentAssets
        calc.ppeTotal = ppeTotal
        calc.currentLiabilities = currentLiabilities
        calc.nonCurrentLiabilities = nonCurrentLiabilities
        calc.netAssets = netAssets
        calc.accountsReceivable = accountsReceivable
        calc.inventory = inventory
        calc.accountsPayable = accountsPayable
        calc.workingCapital = workingCapital
        calc.netCash = netCash
        calc.netDE = netDe
        calc.cfTreasuryStock = buybackCF
        calc.dividendSS = dividendSs
        calc.dividendPaidCF = dividendPaidCf
        calc.cff = cff
        calc.cfFxEffect = cfFxEffect
        calc.cfCashChange = cfCashChange
        calc.cfOtherCashChange = cfOtherCashChange
        calc.employees = employees
        calc.businessProfit = businessProfit
        calc.businessProfitMargin = businessProfitMargin
        calc.businessProfitChange = businessProfitChange
        calc.salesChangeImpact = salesChangeImpact
        calc.grossMarginChangeImpact = grossMarginChangeImpact
        calc.sgaChangeImpact = sgaChangeImpact
        calc.netMargin = netMargin
        calc.assetTurnover = assetTurnover
        calc.financialLeverage = financialLeverage
        calc.dso = dso
        calc.dio = dio
        calc.dpo = dpo
        calc.ccc = ccc

        return YearEntry(
            fyEnd: fyEnd,
            financialPeriod: financialPeriod ?? "",
            rawData: raw,
            calculatedData: calc
        )
    }

    /// 全キーを含む JSON オブジェクト（欠落値は null）。既存契約の「全キー存在」を維持する。
    func jsonObject() -> [String: Any] {
        encodeToDictionary(self) ?? encodeToDictionary(FinancialsYear()) ?? [:]
    }

    /// Waterfall（`docs/financials-summary-separation.md`）専用の増減分解フィールド。Summary（financials）の応答からは
    /// これらを外す。値自体は 財務取り込み ingest で計算済みで DB には残したまま、read 応答でのみ絞り込む。
    /// 対象は Waterfall（増減分析）が使う前年差・要因分解・運転資本/CCC水準値。
    /// 注意: 「`SummaryRendering.levelMetrics` に無いフィールド」全般ではない
    /// （`eps`/`bps`/`issuedShares`/`employees` 等はどちらの表示にも使われず対象外のまま）。
    static let analysisOnlyKeys: Set<String> = [
        "business_profit", "business_profit_margin",
        "business_profit_change", "sales_change_impact",
        "gross_margin_change_impact", "sga_change_impact",
        "net_margin", "asset_turnover", "financial_leverage",
        "working_capital", "dso", "dio", "dpo", "ccc",
        "cff",
        "cf_fx_effect", "cf_cash_change", "cf_other_cash_change",
    ]

    /// Summary（financials）応答用 JSON。`analysisOnlyKeys` を除いた水準値のみを返す。
    /// `fields` を渡すと、そのキー（＋`financialsSummaryIdentityKeys`）だけへ射影する。値は変えない。
    func summaryJsonObject(fields: Set<String>? = nil) -> [String: Any] {
        var dict = jsonObject()
        for key in Self.analysisOnlyKeys { dict.removeValue(forKey: key) }
        guard let fields else { return dict }
        let kept = fields.union(financialsSummaryIdentityKeys)
        return dict.filter { kept.contains($0.key) }
    }

    /// 銀行業の年か（`IndividualAnalyzer` は銀行の net_cash / net_de / roic 等を null にする）。
    /// 公開キーは増やさず、組立済みの値から読む: 現金があるのに net_cash が null なのは銀行規則だけ
    /// （非銀行は現金があれば net_cash = 現金 − 有利子負債(無ければ 0) を必ず出す）。
    var withholdsBankRatios: Bool { cashEquivalents != nil && netCash == nil }

    /// Waterfall（waterfall）応答用 JSON。`jsonObject()` の全キーに加えて、CLI `ticker waterfall` の
    /// ④⑤ブロック（ネットキャッシュ差分・運転資本/CCC差分の要因分解）を `prior`（直前期。無ければ nil）
    /// との差分からその場で計算して追加する。DB には保存しない（read 時のみの投影）。
    func analysisJsonObject(prior: FinancialsYear?) -> [String: Any] {
        var dict = jsonObject()
        func delta(_ a: Double?, _ b: Double?) -> Any {
            guard let a, let b else { return NSNull() }
            return a - b
        }
        dict["net_cash_change"] = delta(netCash, prior?.netCash)
        dict["cash_change_impact"] = delta(cashEquivalents, prior?.cashEquivalents)
        // ネットキャッシュ差分の有利子負債要因。銀行業は net_cash を出さない（預金を除く IBD では
        // 意味が無い）ので、この要因も null にする（どちらかの期が銀行なら null）。
        dict["debt_change_impact"] = (withholdsBankRatios || prior?.withholdsBankRatios == true)
            ? NSNull() : delta(prior?.interestBearingDebt, interestBearingDebt)
        dict["working_capital_change"] = delta(workingCapital, prior?.workingCapital)
        dict["accounts_receivable_change_impact"] = delta(accountsReceivable, prior?.accountsReceivable)
        dict["inventory_change_impact"] = delta(inventory, prior?.inventory)
        dict["accounts_payable_change_impact"] = delta(prior?.accountsPayable, accountsPayable)
        dict["ccc_change"] = delta(ccc, prior?.ccc)
        // CCC 前年差の要因（日）。和が ccc_change に一致する向き（DPO は前期 − 当期）。
        dict["ccc_dso_effect"] = delta(dso, prior?.dso)
        dict["ccc_dio_effect"] = delta(dio, prior?.dio)
        dict["ccc_dpo_effect"] = delta(prior?.dpo, dpo)
        return dict
    }
}

// MARK: - Summary 射影（REST `?fields=`）

/// 射影しても落とさない年度識別キー。どの年度・どの書類の値かを失わせないため常に残す。
public let financialsSummaryIdentityKeys: Set<String> = ["fy_end", "financial_period", "doc_id", "currency"]

/// `?fields=` に指定できる Summary 公開キー（`years[]` 要素のキー）。Waterfall 専用キーは含まない。
public let financialsSummaryFieldKeys: Set<String> = Set(
    FinancialsYear.CodingKeys.allCases.map(\.rawValue)
).subtracting(FinancialsYear.analysisOnlyKeys)

// MARK: - 単位（schema 3）

/// financials / waterfall の `years[]` 各キーの単位。応答の `units` に載せる正本。
/// 金額（`currency_amount`）は基本単位（円・ドル）の整数、通貨は `years[].currency`。
/// waterfall の要因（`*_effect` / `*_change_impact`）は、和が親の前年差に一致する向きの符号。
let financialsUnits: [String: AmountUnit.Code] = {
    var units: [String: AmountUnit.Code] = [:]
    let amounts = [
        "sales", "gross_profit", "sga", "operating_profit", "nopat", "net_profit",
        "h1_sales", "h1_operating_profit", "h1_net_profit",
        "interest_bearing_debt", "interest_expense", "total_assets", "current_assets",
        "non_current_assets", "ppe_total", "current_liabilities", "non_current_liabilities",
        "net_assets", "accounts_receivable", "inventory", "accounts_payable", "working_capital",
        "cash_equivalents", "net_cash", "loans", "deposits", "cfo", "cfi", "capex", "depreciation", "lease_repayment", "buyback_ss", "rd",
        "buyback_cf", "dividend_ss", "dividend_paid_cf",
        "cff",
        "cf_fx_effect", "cf_cash_change", "cf_other_cash_change",
        "business_profit", "business_profit_change", "sales_change_impact",
        "gross_margin_change_impact", "sga_change_impact",
        "net_cash_change", "cash_change_impact", "debt_change_impact", "working_capital_change",
        "accounts_receivable_change_impact", "inventory_change_impact", "accounts_payable_change_impact",
    ]
    for key in amounts { units[key] = .currencyAmount }
    for key in [
        "gross_profit_margin", "operating_margin", "effective_tax_rate", "roe", "roic",
        "nopat_margin", "business_profit_margin", "net_margin",
        "equity_ratio", "cet1_ratio", "domestic_capital_ratio", "esr",
    ] { units[key] = .percent }
    for key in ["invested_capital_turnover", "net_de", "asset_turnover", "financial_leverage"] {
        units[key] = .times
    }
    for key in ["dso", "dio", "dpo", "ccc", "ccc_change", "ccc_dso_effect", "ccc_dio_effect", "ccc_dpo_effect"] {
        units[key] = .days
    }
    units["issued_shares"] = .shares
    units["employees"] = .persons
    return units
}()

/// 格納値（百万通貨単位）の金額キーを基本単位の整数へ直す。それ以外の値は変えない。
func financialsPublicYearObject(_ object: [String: Any]) -> [String: Any] {
    var out = object
    for (key, value) in object where financialsUnits[key] == .currencyAmount {
        guard let number = value as? Double ?? (value as? Int).map(Double.init) else { continue }
        // 整数値の Double（JSON では小数点なしで出る）。円の上限 ~4e14 は Double で正確に表せる。
        out[key] = (number * Financial.millionYen).rounded()
    }
    return out
}

/// `?fields=` クエリの解析結果。
public enum FinancialsFieldsQuery: Sendable, Equatable {
    /// 指定なし（従来どおり全キーを返す）。
    case all
    /// 射影するキー集合。
    case projection(Set<String>)
    /// Summary 公開キーに無いキーが含まれていた（呼び出し側は 400）。
    case unknownFields([String])
}

/// `fields=sales,operating_profit` 形式を解析する。空・空白のみは指定なし（全キー）として扱う。
public func parseFinancialsFieldsQuery(_ raw: String?) -> FinancialsFieldsQuery {
    guard let raw else { return .all }
    let keys = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    if keys.isEmpty { return .all }
    let unknown = keys.filter { !financialsSummaryFieldKeys.contains($0) }
    guard unknown.isEmpty else { return .unknownFields(unknown.sorted()) }
    return .projection(Set(keys))
}

// MARK: - レスポンス（トップレベル封筒）

// public: BltServerCore（財務取り込み derived キャッシュ）がこの型を JSONB として保存・読込する。
// 内部メンバーは internal のまま（モジュール外からは Codable 経由でのみ扱う）。
public struct FinancialsResponse: Codable, Sendable {
    var schemaVersion: Int
    var code: String
    var name: String
    var sector: String
    var market: String
    var currency: String
    var unit: String
    var years: [FinancialsYear]
    /// 最新の通期（`years` の先頭）より後の年度で、上期だけ提出済みのもの（売上高・純利益）。無ければ nil。
    /// 公開応答では封筒の `latest_h1`（無ければ null）。格納行に無いキーは nil で読む。
    var latestFirstHalf: FirstHalfIncome?
    /// 非公開。Codable / `/financials` には出さない。ingest が `company_financials.llm_audit` へ書く。
    var sgaJevAudits: [SegmentNoteJevAuditPayload] = []

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case code, name, sector, market, currency, unit, years
        case latestFirstHalf = "latest_h1"
    }
}

/// `company_financials.llm_audit`。公開契約ではない。
public struct FinancialsLlmAuditPayload: Codable, Sendable, Equatable {
    public var sgaJev: [SegmentNoteJevAuditPayload]

    public init(sgaJev: [SegmentNoteJevAuditPayload]) {
        self.sgaJev = sgaJev
    }
}

extension FinancialsResponse {
    /// 旧キー（`buyback` / `cf_treasury_stock`）で格納した行は新しい名前で読む。
    private struct RenamedYearKeys: Decodable {
        var buyback: Double?
        var cfTreasuryStock: Double?

        enum CodingKeys: String, CodingKey {
            case buyback
            case cfTreasuryStock = "cf_treasury_stock"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        code = try container.decode(String.self, forKey: .code)
        name = try container.decode(String.self, forKey: .name)
        sector = try container.decode(String.self, forKey: .sector)
        market = try container.decode(String.self, forKey: .market)
        currency = try container.decode(String.self, forKey: .currency)
        unit = try container.decode(String.self, forKey: .unit)
        var decoded = try container.decode([FinancialsYear].self, forKey: .years)
        let renamed = try container.decode([RenamedYearKeys].self, forKey: .years)
        for (index, old) in zip(decoded.indices, renamed) {
            decoded[index].buybackSS = decoded[index].buybackSS ?? old.buyback
            decoded[index].buybackCF = decoded[index].buybackCF ?? old.cfTreasuryStock
        }
        years = decoded
        latestFirstHalf = try container.decodeIfPresent(FirstHalfIncome.self, forKey: .latestFirstHalf)
    }

    /// 内部モデル（MetricsResult）→ 公開契約レスポンス。サーバー側で使う。
    init(code: String, name: String, sector: String, market: String, result: MetricsResult) {
        schemaVersion = Api.financialsSchemaVersion
        self.code = code
        self.name = name
        self.sector = sector
        self.market = market
        currency = "JPY"
        unit = "百万円"
        years = uniquedYearsByFyEnd((result.years ?? []).map { FinancialsYear($0) })
        latestFirstHalf = result.latestFirstHalf
        sgaJevAudits = (result.years ?? []).compactMap { year in
            guard var audit = year.calculatedData.sgaJevAudit else { return nil }
            if audit.code.isEmpty { audit.code = code }
            return audit
        }
    }

    /// 公開契約レスポンス → 内部モデル（MetricsResult）。
    func toMetricsResult() -> MetricsResult {
        var result = MetricsResult.blank
        result.code = code
        result.years = years.map { $0.toYearEntry() }
        result.latestFirstHalf = latestFirstHalf
        return result
    }

    /// 有価証券報告書未提出等、計算対象外だった企業のプレースホルダ（`years` 空）。
    /// public: 財務取り込み ingest（BltServerCore）が `.notApplicable` 判定時にこの行を保存し、
    /// 次回 ingest で highWater 一致のまま無駄な再計算を繰り返さないようにするために使う
    /// （読み取り経路 `loadStoredFinancials`/`loadStoredAnalysis` は `years` 空を検出し 404 を維持する。
    /// issue #86）。
    public static func notApplicablePlaceholder(code: String) -> FinancialsResponse {
        FinancialsResponse(
            schemaVersion: Api.financialsSchemaVersion, code: code, name: "", sector: "", market: "",
            currency: "JPY", unit: "百万円", years: [])
    }

    /// 格納済み `years` の件数。public: 財務取り込み read 経路（BltServerCore）が
    /// notApplicable プレースホルダ（`years` 空）を検出して 404 を維持するために使う（issue #86）。
    public var yearCount: Int { years.count }

    /// Jev 販管費監査。空なら nil。public: 財務取り込みが `company_financials.llm_audit` へ書く。
    public var sgaJevLlmAudit: FinancialsLlmAuditPayload? {
        sgaJevAudits.isEmpty ? nil : FinancialsLlmAuditPayload(sgaJev: sgaJevAudits)
    }

    /// 格納 `years` のうち最新の fy_end（先頭 10 文字 YYYY-MM-DD）とその年の doc_id。years 空なら nil。
    /// public: 財務取り込み（BltServerCore）が、最新 FY を失う縮小上書きを拒否する判定に使う。
    public var newestFiscalYearEnd: (fyEnd: String, docID: String?)? {
        var newest: (fyEnd: String, docID: String?)?
        for year in years {
            guard let raw = year.fyEnd, !raw.isEmpty else { continue }
            let fyEnd = String(raw.prefix(10))
            if fyEnd > (newest?.fyEnd ?? "") { newest = (fyEnd, year.docId) }
        }
        return newest
    }

    /// 全キーを含む JSON オブジェクト（years 各要素も null 補完する）。サーバー応答用。
    /// 金額は基本単位（円・ドル）へ直し、`units` を付ける（`publicEnvelope`）。
    public func jsonObject() -> [String: Any] {
        publicEnvelope(years.map { $0.jsonObject() })
    }

    /// Summary（financials）応答用の全キー JSON オブジェクト（`years` 各要素は
    /// `analysisOnlyKeys` を除いた水準値のみ）。public: BltServerCore の financials read 経路が使う。
    /// `fields` を渡すと `years[]` の各要素をそのキー集合へ射影する（封筒キーは常に全て返す）。
    public func summaryJsonObject(fields: Set<String>? = nil) -> [String: Any] {
        publicEnvelope(
            years.map { $0.summaryJsonObject(fields: fields) },
            keys: fields.map { $0.union(financialsSummaryIdentityKeys) } ?? financialsSummaryFieldKeys)
    }

    /// Waterfall（waterfall）応答用の全キー JSON オブジェクト。`years`（新しい順）を隣接ペアで走査し、
    /// 各年度に増減分解フィールド（④⑤ブロック含む）を付与する。呼び出し側は `trimmed(toYears:)` を
    /// 先に適用してから呼ぶこと（trim 後の集合内で前年差を計算するため。`FinancialsYear.jsonObject()`
    /// が保持する①②③の増減分解フィールドは ingest 時に計算済みで、trim 済みの集合とも整合している）。
    /// public: BltServerCore の waterfall read 経路が使う。
    public func analysisJsonObject() -> [String: Any] {
        publicEnvelope(
            years.indices.map { i in
                years[i].analysisJsonObject(prior: i + 1 < years.count ? years[i + 1] : nil)
            },
            keys: Set(financialsUnits.keys).union(financialsSummaryIdentityKeys))
    }

    /// 公開封筒。格納値は百万（通貨単位）建てなので、`currency_amount` のキーだけ基本単位の整数へ直す。
    /// `currency` は全年度が同じ通貨のときだけ値を持つ（年度ごとの `years[].currency` が正）。
    /// `schema_version` は格納行の値ではなく現行の契約版。
    private func publicEnvelope(
        _ yearObjects: [[String: Any]], keys: Set<String>? = nil
    ) -> [String: Any] {
        let converted = yearObjects.map(financialsPublicYearObject)
        let currencies = Set(years.map { $0.currency ?? AmountUnit.jpy })
        let unitKeys = keys ?? Set(financialsUnits.keys)
        return [
            "schema_version": Api.financialsSchemaVersion,
            "code": code,
            "name": name,
            "sector": sector,
            "market": market,
            "currency": currencies.count <= 1 ? (currencies.first ?? AmountUnit.jpy) as Any : NSNull(),
            "units": financialsUnits.filter { unitKeys.contains($0.key) }.mapValues(\.rawValue),
            "years": converted,
            "latest_h1": latestFirstHalfPublicObject() as Any,
        ]
    }

    /// 封筒の `latest_h1`。金額は基本単位の整数（`years[]` と同じ変換）。無ければ NSNull。
    /// 書類を読んだが売上高・営業利益・純利益とも取れなかったとき（`doc_id` だけの記録）も NSNull。
    private func latestFirstHalfPublicObject() -> Any {
        guard let half = latestFirstHalf,
            half.sales != nil || half.operatingProfit != nil || half.netProfit != nil
        else {
            return NSNull()
        }
        func amount(_ value: Double?) -> Any {
            value.map { ($0 * Financial.millionYen).rounded() as Any } ?? NSNull()
        }
        return [
            "fy_end": half.fyEnd,
            "doc_id": half.docID.map { $0 as Any } ?? NSNull(),
            "sales": amount(half.sales),
            "operating_profit": amount(half.operatingProfit),
            "net_profit": amount(half.netProfit),
        ] as [String: Any]
    }

    /// years を新しい順の先頭 n 件に縮めたコピーを返す（n 以上ならそのまま）。
    /// 財務取り込み derived キャッシュは要求年数以上で格納し、read 時に要求年数へ縮める。
    ///
    /// ライブ計算経路は要求年数ちょうどの年度集合で waterfall を回すため、最古年は前年が無く
    /// 増減系フィールドが null になる（Waterfall.swift の各ループは k>=1 のみ設定）。DB 経路は
    /// 多めの年数で計算してから縮めるので、縮めた集合の最古年（より古い年を落とした結果）は
    /// 前年依存値を保持してしまう。両経路の出力を一致させるため、縮めて最古になった年の
    /// 前年依存フィールドを null へ戻す（実際に古い年を落とした＝n 未満に縮めた場合のみ）。
    ///
    /// 同一 `fy_end` の重複行（訂正有報が年次行に混入した格納済み応答）は先勝ちで 1 行にする。
    public func trimmed(toYears n: Int) -> FinancialsResponse {
        let base = uniquedByFyEnd()
        guard n >= 0, base.years.count > n else { return base }
        var copy = base
        copy.years = Array(base.years.prefix(n))
        if n > 0 {
            copy.years[n - 1].clearPriorDependentMetrics()
        }
        return copy
    }

    /// 手入力の連結規制ESR（決算期末 → ％）を `esr` に重ねる。該当しない年は変えない。
    public func withSolvencyRatios(_ ratiosByFyEnd: [String: Double]) -> FinancialsResponse {
        guard !ratiosByFyEnd.isEmpty else { return self }
        var copy = self
        for index in copy.years.indices {
            if let fyEnd = copy.years[index].fyEnd, let ratio = ratiosByFyEnd[fyEnd] {
                copy.years[index].esr = ratio
            }
        }
        return copy
    }

    /// 売上高がある年の決算期末・書類・売上高（同じ決算期末は 1 行）。
    public func salesByYear() -> [(fyEnd: String, docID: String?, sales: Double)] {
        uniquedByFyEnd().years.compactMap { year in
            guard let fyEnd = year.fyEnd, !fyEnd.isEmpty, let sales = year.sales else { return nil }
            return (fyEnd, year.docId, sales)
        }
    }

    /// 同一 `fy_end` は配列先頭（新しい順の先勝ち）だけ残す。`fy_end` が空の行は落とさない。
    public func uniquedByFyEnd() -> FinancialsResponse {
        var copy = self
        copy.years = uniquedYearsByFyEnd(years)
        return copy
    }

    /// 当該 `periodEnd`（`fy_end`）の capex（百万円）。無ければ nil。
    public func capexMillionYen(periodEnd: String) -> Double? {
        years.first { $0.fyEnd == periodEnd }?.capex
    }

    /// 当該 FY の capex だけを差し替える。該当年が無ければ false。
    @discardableResult
    public mutating func replaceCapex(periodEnd: String, millionYen: Double) -> Bool {
        guard let index = years.firstIndex(where: { $0.fyEnd == periodEnd }) else { return false }
        years[index].capex = millionYen
        return true
    }
}

/// 同一 `fy_end` は配列先頭だけ残す。空の期末はキーにしない（誤って 1 行に畳まない）。
///
/// ingest 後は 120 のみなのでこのガードは格納済み 120+130 重複向け。Core は `doc_type`
/// を持たず、同じ fy_end の並びは `withBoundedTaskGroup` 由来で 120/130 の tie-break は
/// しない。くふう 4376 の 22/09 は 120 と 130 の数値が同一なので first-wins で足りる。
func uniquedYearsByFyEnd(_ years: [FinancialsYear]) -> [FinancialsYear] {
    var seen = Set<String>()
    var unique: [FinancialsYear] = []
    unique.reserveCapacity(years.count)
    for year in years {
        if let fyEnd = year.fyEnd, !fyEnd.isEmpty {
            guard seen.insert(fyEnd).inserted else { continue }
        }
        unique.append(year)
    }
    return unique
}

extension FinancialsYear {
    /// Waterfall.swift が「前年あり」のとき（ループ k>=1）だけ設定する増減系フィールドを null へ戻す。
    /// trim で最古になった年をライブ経路（最古年は前年なし＝null）と一致させるために使う。
    /// 対象は op 増減分解の出力のみ（businessProfit/netMargin 等の
    /// 各年で設定される項目は対象外）。Waterfall.swift の k>=1 代入箇所と対応させて維持すること。
    mutating func clearPriorDependentMetrics() {
        businessProfitChange = nil
        salesChangeImpact = nil
        grossMarginChangeImpact = nil
        sgaChangeImpact = nil
    }
}

// MARK: - 内部ヘルパー

/// Encodable を [String: Any] へ変換する。
private func encodeToDictionary(_ value: some Encodable) -> [String: Any]? {
    guard let data = try? JSONEncoder().encode(value),
        let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
        return nil
    }
    return dict
}

// 全 Optional の内部モデルを「空（全 nil）」で生成する。
// メンバーワイズ init は全フィールド指定が必要なため、空 JSON のデコードで生成する
// （全フィールド Optional なので必ず成功する。リモート復元で必要分だけ後から詰める）。
extension RawData {
    static var blank: RawData {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(RawData.self, from: Data("{}".utf8))
    }
}

extension CalculatedData {
    static var blank: CalculatedData {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(CalculatedData.self, from: Data("{}".utf8))
    }
}

extension MetricsResult {
    static var blank: MetricsResult {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(MetricsResult.self, from: Data("{}".utf8))
    }
}
