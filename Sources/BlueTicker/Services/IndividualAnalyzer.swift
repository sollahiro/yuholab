import Foundation

// MARK: - IndividualAnalyzer
// 個別銘柄の EDINET 書類から財務指標を抽出してメトリクスを組み立てる。

private let _cacheVersion = blueTickerVersion
private let millionYen = 1_000_000.0
private let percent = 100.0

/// `IndividualAnalyzer.fetchAndBuild` の結果。有報未提出（対象外）と抽出不可（失敗）を区別する。
enum IndividualAnalyzeOutcome {
    case result(MetricsResult)
    case notApplicable
    case failed
}

extension IndividualAnalyzeOutcome {
    /// 対象外・失敗の区別が不要な呼び出し元向けの Optional 変換。
    var resultOrNil: MetricsResult? {
        if case .result(let result) = self { return result }
        return nil
    }
}

struct IndividualAnalyzer {
    let edinetClient: EdinetAPIClient
    let cacheManager: CacheManager
    /// EDINET コードリストの提出者業種（`MasterStock.s33nm`）。銀行判定 `Xbrl.isBankFiling` に渡す。
    var edinetIndustry: String? = nil
    /// Summary `sga` の Jev フォールバック。キー未設定なら nil（タグ経路が空のまま）。
    var sgaLineDecider: (any SgaLineDeciding)? = nil
    /// 資金配分の財務CF行の Jev 区分。キー未設定なら nil（決定論で区分できない行があれば内訳は null）。
    var cashFlowFinancingDecider: (any CashFlowFinancingRowDeciding)? = nil

    // MARK: - Public Entry Point

    /// 銘柄コードの財務指標を取得する。キャッシュがあればそれを返す。
    func analyze(
        code: String,
        analysisYears: Int = Api.analyzeDefaultYears,
        useCache: Bool = true
    ) async -> IndividualAnalyzeOutcome {
        let cacheKey = "individual_analysis_\(code)"

        if useCache {
            let cached = await cacheManager.getJSON(cacheKey)
            if individualCacheIsReusable(cached, cacheVersion: _cacheVersion, requestedYears: analysisYears),
               let result = decodeMetricsResult(cached!) {
                return .result(trimMetrics(result, to: analysisYears))
            }
        }

        let outcome = await fetchAndBuild(code: code, analysisYears: analysisYears)
        if case .result(let r) = outcome {
            if var dict = encodeMetricsResult(r) {
                dict["_cache_version"] = _cacheVersion
                dict["_requested_years"] = analysisYears
                await cacheManager.setJSON(cacheKey, value: dict)
            }
        }
        return outcome
    }

    // MARK: - Fetch and Build

    private func fetchAndBuild(code: String, analysisYears: Int) async -> IndividualAnalyzeOutcome {
        let docs = await EdinetDiscovery.buildDocumentIndexForCode(
            code: code,
            client: edinetClient,
            analysisYears: analysisYears
        )
        guard !docs.isEmpty else { return .notApplicable }

        // 訂正(130)は索引・high-water 用。年次行は 120 のみ（有報年数が analysisYears 未満だと
        // prefix が末尾の訂正を拾い、同一 fy_end が二重になる。くふう 4376 / 2022-09）。
        // 同一会社・同一期間・同一親有報の訂正は、パースできるものを提出順に fact overlay する。
        let targetDocs = financialsAnnualDocuments(docs)
        let originals = targetDocs.compactMap(xbrlSourceDocument(fromEdinetFields:))
        let corrections = docs.compactMap(xbrlSourceDocument(fromEdinetFields:))
            .filter { $0.docTypeCode == Api.docTypeAmendment }
        let correctionIDsByOriginal = preferredCorrectionDocIDsByOriginal(
            originals: originals, corrections: corrections)

        // [String: Any] は Sendable 非準拠のため @unchecked Sendable ラッパーで渡す
        struct SendableDoc: @unchecked Sendable { let value: [String: Any] }
        var yearEntries: [YearEntry] = await withBoundedTaskGroup(
            items: targetDocs.map { SendableDoc(value: $0) },
            limit: Api.xbrlProcessConcurrency
        ) { d in
            let docID = d.value["docID"] as? String ?? ""
            return await self.processDocument(
                d.value, issuerCode: code,
                correctionDocIDs: correctionIDsByOriginal[docID] ?? [])
        }

        guard !yearEntries.isEmpty else { return .failed }

        yearEntries.sort { ($0.fyEnd ?? "") > ($1.fyEnd ?? "") }

        applyOperatingProfitChangeToYears(&yearEntries)
        applyRoeDuPontToYears(&yearEntries)
        applyWorkingCapitalAndCCCToYears(&yearEntries)

        // 上期（H1）の売上高・純利益。業績カードで通期を上期・下期に分けるためだけに読む。
        let firstHalves = await fetchFirstHalfIncomes(code: code, annualDocs: targetDocs)
        let latestFirstHalf = applyFirstHalfIncome(
            firstHalves, to: &yearEntries,
            fullYearFyEnds: twelveMonthFiscalYearEnds(targetDocs))

        var result = MetricsResult()
        result.latestFirstHalf = latestFirstHalf
        result.code = code
        result.latestFyEnd = yearEntries.first?.fyEnd
        result.analysisYears = yearEntries.count
        result.availableYears = yearEntries.count
        result.years = yearEntries
        result.dataValid = !yearEntries.isEmpty
        return .result(result)
    }

    // MARK: - First Half (H1)

    /// 直近 `Api.firstHalfFullYears` 年度と、その翌年度の上期の売上高・純利益（百万）。
    /// 書類は `EdinetDiscovery.buildHalfYearDocumentIndexForCode`（訂正は使わない）。
    private func fetchFirstHalfIncomes(
        code: String, annualDocs: [[String: Any]]
    ) async -> [FirstHalfIncome] {
        let newestAnnual = annualDocs
            .filter { ($0["docTypeCode"] as? String) == Api.docTypeAnnualReport }
            .sorted { ($0["edinet_fy_end"] as? String ?? "") > ($1["edinet_fy_end"] as? String ?? "") }
            .prefix(Api.firstHalfFullYears)
        guard !newestAnnual.isEmpty else { return [] }
        let halfDocs = await EdinetDiscovery.buildHalfYearDocumentIndexForCode(
            code: code, client: edinetClient,
            analysisYears: Api.firstHalfFullYears + 1,
            prebuiltAnnualDocs: Array(newestAnnual))

        struct SendableDoc: @unchecked Sendable { let value: [String: Any] }
        let client = edinetClient
        return await withBoundedTaskGroup(
            items: halfDocs.map { SendableDoc(value: $0) },
            limit: Api.xbrlProcessConcurrency
        ) { d in
            guard let docID = d.value["docID"] as? String,
                let fyEnd = d.value["edinet_fy_end"] as? String,
                let docType = d.value["docTypeCode"] as? String,
                let xbrlDir = await client.downloadDocument(docID)
            else { return nil }
            let values = FirstHalfIncomeResolver.resolve(xbrlDir: xbrlDir, docTypeCode: docType)
            guard values.sales != nil || values.netProfit != nil else { return nil }
            return FirstHalfIncome(
                fyEnd: fyEnd, docID: docID,
                sales: values.sales.map { $0 / millionYen },
                netProfit: values.netProfit.map { $0 / millionYen })
        }
    }

    // MARK: - Document Processing

    func processDocument(
        _ doc: [String: Any], issuerCode: String = "", correctionDocIDs: [String] = []
    ) async -> YearEntry? {
        guard let docID = doc["docID"] as? String,
              let fyEnd = doc["edinet_fy_end"] as? String else { return nil }

        guard let xbrlDir = await resolveAnnualXbrlDirectory(
            originalDocID: docID,
            correctionDocIDs: correctionDocIDs,
            download: { await edinetClient.downloadDocument($0) }
        ) else { return nil }
        for regression in readOverlayRegressions(in: xbrlDir) {
            printError(
                xbrlOverlayRegressionLogMessage(
                    code: issuerCode, fy: fyEnd, originalDocID: regression.originalDocID,
                    correctionDocID: regression.correctionDocID, reason: regression.reasonSummary)
                    + "\n")
        }

        let allTagElements = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        guard !allTagElements.isEmpty else { return nil }

        let accountingStandard = detectAccountingStandard(allTagElements)

        // 本表水準値は statement 正本のみ（#5 / #5b-1 / #5c / #8）。旧 Extractor への
        // フィールド単位フォールバックはしない。US-GAAP は USGAAPStatementHtml。
        let statementMain = await StatementFinancialsResolver.resolve(
            xbrlDir: xbrlDir, edinetIndustry: edinetIndustry,
            sgaLineDecider: sgaLineDecider,
            cashFlowFinancingDecider: cashFlowFinancingDecider)
        let ibd = await BreakdownFinancialsResolver.financialsCanonicalInterestBearingDebt(
            xbrlDir: xbrlDir, edinetIndustry: edinetIndustry)
        let interestExpense = statementMain?.interestExpense
            ?? StatementNotesResolver.financialsCanonicalInterestExpense(xbrlDir: xbrlDir)

        var raw = RawData()
        raw.curFYEn = fyEnd
        raw.curPerType = doc["period_type"] as? String ?? "FY"
        raw.discDate = doc["submitDateTime"] as? String
        raw.currency = statementMain?.currency
        raw.sales = statementMain?.sales.map { $0 / millionYen }
        raw.op = statementMain?.operatingProfit.map { $0 / millionYen }
        raw.np = statementMain?.netProfit.map { $0 / millionYen }
        raw.netAssets = statementMain?.netAssets.map { $0 / millionYen }
        raw.parentEquity = statementMain?.parentEquity.map { $0 / millionYen }
        raw.cfo = statementMain?.cfo.map { $0 / millionYen }
        raw.cfi = statementMain?.cfi.map { $0 / millionYen }
        // 設備投資: 設備投資等の概要の総額。CF の取得支出は使わず、タグが無ければ nil
        raw.capex = BreakdownFinancialsResolver.financialsCanonicalCapex(
            xbrlDir: xbrlDir, accountingStandard: accountingStandard
        ).value.map { $0 / millionYen }
        raw.rd = BreakdownFinancialsResolver.financialsCanonicalRd(xbrlDir: xbrlDir)
            .map { $0 / millionYen }
        raw.buyback = statementMain?.buyback.map { $0 / millionYen }
        raw.salesLabel = statementMain?.salesLabel
        raw.cashEq = statementMain?.cashEquivalents.map { $0 / millionYen }
        raw.eps = StatementNotesResolver.financialsCanonicalEps(xbrlDir: xbrlDir)
        raw.bps = StatementNotesResolver.financialsCanonicalBps(xbrlDir: xbrlDir)
        raw.shOutFY = StatementNotesResolver.financialsCanonicalIssuedShares(xbrlDir: xbrlDir)

        var calc = CalculatedData()
        calc.docID = docID
        calc.grossProfit = statementMain?.grossProfit.map { $0 / millionYen }
        calc.grossProfitLabel = statementMain?.grossProfitLabel
        calc.grossProfitMethod = statementMain?.grossProfit == nil ? nil : "statement"
        if let gp_ = calc.grossProfit, let s = raw.sales, s > 0 {
            calc.grossProfitMargin = (gp_ / s) * percent
        }
        calc.sellingGeneralAdministrativeExpenses = statementMain?.sga.map { $0 / millionYen }
        calc.sgaLabel = statementMain?.sgaLabel
        calc.sgaJevAudit = statementMain?.sgaJevAudit
        calc.opLabel = statementMain?.operatingProfitLabel

        calc.totalAssets = statementMain?.totalAssets.map { $0 / millionYen }
        calc.currentAssets = statementMain?.currentAssets.map { $0 / millionYen }
        calc.nonCurrentAssets = statementMain?.nonCurrentAssets.map { $0 / millionYen }
        calc.currentLiabilities = statementMain?.currentLiabilities.map { $0 / millionYen }
        calc.nonCurrentLiabilities = statementMain?.nonCurrentLiabilities.map { $0 / millionYen }
        calc.netAssets = statementMain?.netAssets.map { $0 / millionYen }
        calc.balanceSheetAccountingStandard = accountingStandard

        calc.interestBearingDebt = ibd.total.map { $0 / millionYen }
        calc.ibdAccountingStandard = ibd.accountingStandard

        if let e = BreakdownFinancialsResolver.financialsCanonicalEmployees(xbrlDir: xbrlDir) {
            calc.employees = Int(e)
        }

        let pretax = statementMain?.pretaxIncome
        let incomeTax = statementMain?.incomeTax
        let taxRateFraction: Double? = {
            guard let pretax, let incomeTax, pretax != 0 else { return nil }
            return incomeTax / pretax
        }()
        calc.pretaxIncome = pretax.map { $0 / millionYen }
        calc.incomeTax = incomeTax.map { $0 / millionYen }
        calc.effectiveTaxRate = taxRateFraction.map { $0 * percent }
        calc.interestExpense = interestExpense.map { $0 / millionYen }

        calc.ppeTotal = statementMain?.ppeTotal.map { $0 / millionYen }
        calc.ppeAccountingStandard = accountingStandard

        calc.cfTreasuryStock = statementMain?.cfTreasuryStock.map { $0 / millionYen }
        calc.dividendSS = statementMain?.dividendSS.map { $0 / millionYen }
        calc.dividendPaidCF = statementMain?.dividendPaidCF.map { $0 / millionYen }
        if let allocation = statementMain?.cashAllocation {
            calc.cff = allocation.cff.map { $0 / millionYen }
            calc.cfDebtChange = allocation.debtChange.map { $0 / millionYen }
            calc.cfDividendsParent = allocation.dividendsParent.map { $0 / millionYen }
            calc.cfBuyback = allocation.buyback.map { $0 / millionYen }
            calc.cfOtherFinancing = allocation.otherFinancing.map { $0 / millionYen }
            calc.cfFxEffect = allocation.fxEffect.map { $0 / millionYen }
            calc.cfCashChange = allocation.cashChange.map { $0 / millionYen }
            calc.cfOtherCashChange = allocation.otherCashChange.map { $0 / millionYen }
            calc.cashAllocationJevAudit = allocation.jevAudit
        }
        calc.accountsReceivable = statementMain?.accountsReceivable.map { $0 / millionYen }
        calc.inventory = statementMain?.inventory.map { $0 / millionYen }
        calc.accountsPayable = statementMain?.accountsPayable.map { $0 / millionYen }

        if let s = raw.sales, s > 0, let rawOP = raw.op {
            calc.operatingMargin = (rawOP / s) * percent
        }

        // 営業利益が調達コスト（営業費用内の金融費用）を引いた後の会社は、足し戻して投下資本
        // （有利子負債＋純資産）と整合させる。営業外の支払利息は営業利益に影響しないので足さない。
        let financeCostAddBack = (statementMain?.operatingFinanceCost).map { $0 / millionYen } ?? 0
        if let op_ = raw.op, let taxRate = taxRateFraction {
            let clampedTax = min(max(taxRate, Financial.nopatMinNormalTaxRate), Financial.nopatMaxNormalTaxRate)
            calc.nopat = (op_ + financeCostAddBack) * (1.0 - clampedTax)
        } else if let op_ = raw.op {
            calc.nopat = (op_ + financeCostAddBack) * (1.0 - Financial.nopatFallbackTaxRate)
        }

        // FCF
        if let cfo = raw.cfo, let cfi = raw.cfi {
            calc.cfc = cfo + cfi
        }

        // ROE（親会社株主に帰属する当期純利益 ÷ 期末の親会社持分）
        if let np = raw.np, let eq = raw.parentEquity, eq > 0 {
            calc.roe = (np / eq) * percent
        }

        // 銀行に加えて、証券・保険（EDINET 提出者業種）も有利子負債ベースの比率を出さない
        // （金融は預金・受入資金などが事業そのもので、投下資本が意味を持たない。2026-11-08 決定）。
        Self.applyInterestBearingDebtRatios(
            to: &calc, raw: raw,
            isBank: ibd.isBank || Xbrl.isFinancialEdinetIndustry(edinetIndustry))

        // 銀行だけ、`roic` の枠に RORA（親会社株主に帰属する当期純利益 ÷ 期末リスク・アセット）を入れる。
        // 証券・保険は RWA が定義できないので null のまま（Maintainer 判断 2026-12-06）。
        if ibd.isBank || edinetIndustry == Xbrl.bankEdinetIndustry {
            calc.roic = Self.rora(
                netProfitMillion: raw.np,
                riskWeightedAssetsYen: BankRiskWeightedAssets.resolve(xbrlDir: xbrlDir))
        }

        let period = formatFinancialPeriod(fyEnd: fyEnd, perType: raw.curPerType ?? "FY")

        return YearEntry(
            fyEnd: fyEnd,
            financialPeriod: period,
            rawData: raw,
            calculatedData: calc
        )
    }

    // MARK: - Helpers

    private func formatFinancialPeriod(fyEnd: String, perType: String) -> String {
        let (year, month) = extractYearMonth(fyEnd)
        var period = ""
        if let y = year, let m = month {
            period = "\(y)年\(String(format: "%02d", m))月期"
        }
        if perType == "2Q" { period += " (2Q)" }
        return period
    }

    private func trimMetrics(_ result: MetricsResult, to years: Int) -> MetricsResult {
        guard let ys = result.years, ys.count > years else { return result }
        var r = result
        r.years = Array(ys.prefix(years))
        r.analysisYears = years
        r.availableYears = years
        return r
    }

    private func decodeMetricsResult(_ dict: [String: Any]) -> MetricsResult? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let result = try? JSONDecoder().decode(MetricsResult.self, from: data) else { return nil }
        return result
    }

    private func encodeMetricsResult(_ result: MetricsResult) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(result),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return dict
    }
}

// MARK: - Testable helpers

/// 期首〜期末が 12 か月の有報の `edinet_fy_end`。上期を付けてよい年度（決算期変更の年を除く）。
func twelveMonthFiscalYearEnds(_ annualDocs: [[String: Any]]) -> Set<String> {
    Set(annualDocs.compactMap { doc -> String? in
        guard let fyEnd = doc["edinet_fy_end"] as? String,
            isTwelveMonthFiscalPeriod(
                start: doc["periodStart"] as? String, end: doc["periodEnd"] as? String)
        else { return nil }
        return fyEnd
    })
}

/// 通期 financials の年次計算対象。訂正(130)は索引・high-water・XBRL 差替用で、年次行にしない。
func financialsAnnualDocuments(_ docs: [[String: Any]]) -> [[String: Any]] {
    docs.filter { ($0["_is_amendment"] as? Bool) != true }
}

/// individual_analysis キャッシュが再利用可能か判定する。
///
/// キャッシュキー（`individual_analysis_<code>`）は年数を含まないため、
/// 要求年数より少ない年数で構築されたキャッシュを再利用すると
/// `trimMetrics`（縮小のみ）では要求年数まで拡張できず結果が不足する。
/// バージョン一致かつ構築時要求年数 `_requested_years` が要求年数以上のときのみ true。
func individualCacheIsReusable(_ cached: [String: Any]?, cacheVersion: String, requestedYears: Int) -> Bool {
    guard let c = cached,
          (c["_cache_version"] as? String) == cacheVersion,
          (c["_requested_years"] as? Int ?? 0) >= requestedYears else { return false }
    return true
}

extension IndividualAnalyzer {
    /// RORA（％）。`netProfitMillion` は百万円、`riskWeightedAssetsYen` は円。どちらかが無い、または RWA が 0 以下なら nil。
    static func rora(netProfitMillion: Double?, riskWeightedAssetsYen: Double?) -> Double? {
        guard let np = netProfitMillion, let rwa = riskWeightedAssetsYen, rwa > 0 else { return nil }
        return np / (rwa / millionYen) * percent
    }

    /// 有利子負債ベースの比率（net_cash / net_de / roic / nopat_margin / invested_capital_turnover）を埋める。
    ///
    /// 銀行業（`InterestBearingDebtBreakdown.inputs` の `isBank` = 預金の銀行マーカータグあり、または
    /// EDINET 提出者業種が銀行業。
    /// IBD を bank components で出す判定と同じ）と、証券・保険（呼び出し側が `isBank` に
    /// 含めて渡す）は、これらの比率が意味を持たない。値を出さずに null のままにする（Maintainer 判断 2026-10-12。キーは増やさない）。
    /// `interest_bearing_debt` 自体（預金を除く）は呼び出し側で残す。
    static func applyInterestBearingDebtRatios(to calc: inout CalculatedData, raw: RawData, isBank: Bool) {
        guard !isBank else { return }

        // ネットキャッシュ・ネットD/E
        if let cash = raw.cashEq {
            let ibdM = calc.interestBearingDebt ?? 0
            calc.netCash = cash - ibdM
            if let na = calc.netAssets, na > 0 {
                calc.netDE = (ibdM - cash) / na
            }
        }

        // ROIC (NOPAT / 投下資本)
        if let nopat = calc.nopat,
           let ibd = calc.interestBearingDebt,
           let na = calc.netAssets {
            let investedCapital = ibd + na
            if investedCapital > 0 {
                calc.roic = (nopat / investedCapital) * percent
                if let s = raw.sales, s > 0 {
                    calc.nopatMargin = (nopat / s) * percent
                    calc.investedCapitalTurnover = s / investedCapital
                }
            }
        }
    }
}
