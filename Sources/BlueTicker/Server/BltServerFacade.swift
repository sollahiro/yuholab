// blt-server の REST API が呼ぶ Core 側ファサード。
// HTTP トランスポート（BltServerCore ターゲット）から呼ばれ、計算済みの応答データを返す。
// このファイルは NIO に依存しない（トランスポートと分離）。
// 内部では CLI と同じ Services / Analysis 層を呼ぶ。

import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: - BltServerResponse

/// ファサードの応答。HTTP ステータスコードはトランスポート側が決める。
/// 戻り値パターン（`.agents/rules/data-handling.md`）に従い、失敗は throw せず case で表現する。
public enum BltServerResponse {
    /// 成功。JSON 値（オブジェクト or 配列）。
    case ok(Any)
    /// リクエストが不正（400 相当）。
    case badRequest(String)
    /// 対象が見つからない（404 相当）。
    case notFound(String)
    /// 外部取得の失敗（502 相当）。
    case upstreamFailure(String)
}

// MARK: - BltServerContext

/// blt-server が共有するコンテキスト兼ファサード（EDINET クライアント・キャッシュを保持）。
/// クライアント参照は不変。決定論指標軸の XBRL 再パース回避だけ actor メモを持つ。
public struct BltServerContext: Sendable {
    let edinetClient: EdinetAPIClient
    let cacheManager: CacheManager
    let cacheDir: URL
    /// Overview 生成。`OPENROUTER_OVERVIEW_API_KEY` 未設定なら `UnavailableChatClient`。
    let overviewChatClient: ChatCompleting
    let overviewModel: String
    /// セグメント注記の Jev。`OPENROUTER_DECISION_API_KEY` 未設定なら nil（今日の分類のまま）。
    let segmentNoteDecider: (any SegmentNoteDeciding)?
    /// 収益分解の当期列選択。同じキーが無いときは nil（Chat Completions には落とさない）。
    let revenueRecognitionColumnDecider: (any RevenueRecognitionColumnDeciding)?
    /// geography html_table の当期列選択。同じキーが無いときは nil。
    let geographyColumnDecider: (any RevenueRecognitionColumnDeciding)?
    /// セグメント情報 html_table の列・行選択。同じキーが無いときは列デサイダへ落とす。
    let segmentInfoDecider: (any SegmentInfoDeciding)?
    /// 設備投資マトリクスの本文総額。同じキーが無いときは nil。
    let capexProseDecider: (any CapexProseDeciding)?
    /// 有利子負債の行分類と近似重複判定。同じキーが無いときは nil（未分類行は needs_review）。
    let interestBearingDebtDecider: (any InterestBearingDebtDeciding)?
    /// Summary `sga` の Jev 行選択。同じキーが無いときは nil（タグ経路が空のまま）。
    let sgaLineDecider: (any SgaLineDeciding)?
    /// 資金配分の財務CF行の区分。同じキーが無いときは nil（決定論で区分できない行があれば内訳は null）。
    let cashFlowFinancingDecider: (any CashFlowFinancingRowDeciding)?
    /// 会社拡張 member のうち調整・消去・全社の列の判定。同じキーが無いときは nil（標準一覧だけ）。
    let segmentMemberRoleDecider: (any SegmentMemberRoleDeciding)?
    /// 事業別内訳 profit の行選択。決定論で利益タグが決まらないときだけ。キーが無いときは nil（profit は null）。
    let segmentProfitDecider: (any SegmentProfitDeciding)?
    /// 収益分解表の金額なし行が見出しか説明かの判定。同じキーが無いときは nil（見出しのまま）。
    let revenueRecognitionRowRoleDecider: (any RevenueRecognitionRowRoleDeciding)?
    /// 合計だけタグの従業員表がセグメント別かの判定。同じキーが無いときは nil（not_found のまま）。
    let employeesTableDecider: (any EmployeesTableDeciding)?
    /// 設備投資等の概要で未タグ行の種別（reconciling / segment）の判定。同じキーが無いときは nil（行を足さない）。
    let capexOverviewRowDecider: (any CapexOverviewRowDeciding)?
    /// 関係会社表の区分（目印の無い表だけ）。同じキーが無いときは nil（区分は unclassified のまま）。
    let relationKindDecider: (any RelationKindDeciding)?
    let segmentReorgDecider: (any SegmentReorgDeciding)?
    /// employees / rd / goodwill / 報告セグメント指標軸が同一 doc を軸ループで再パースしないためのメモ。
    let businessSegmentDimensionCache: BusinessSegmentDimensionCache

    init(
        apiKey: String, cacheDir: URL,
        overviewChatClient: ChatCompleting = UnavailableChatClient(),
        overviewModel: String = companyOverviewDefaultModel,
        segmentNoteDecider: (any SegmentNoteDeciding)? = nil,
        revenueRecognitionColumnDecider: (any RevenueRecognitionColumnDeciding)? = nil,
        geographyColumnDecider: (any RevenueRecognitionColumnDeciding)? = nil,
        segmentInfoDecider: (any SegmentInfoDeciding)? = nil,
        capexProseDecider: (any CapexProseDeciding)? = nil,
        interestBearingDebtDecider: (any InterestBearingDebtDeciding)? = nil,
        sgaLineDecider: (any SgaLineDeciding)? = nil,
        cashFlowFinancingDecider: (any CashFlowFinancingRowDeciding)? = nil,
        segmentMemberRoleDecider: (any SegmentMemberRoleDeciding)? = nil,
        segmentProfitDecider: (any SegmentProfitDeciding)? = nil,
        revenueRecognitionRowRoleDecider: (any RevenueRecognitionRowRoleDeciding)? = nil,
        employeesTableDecider: (any EmployeesTableDeciding)? = nil,
        capexOverviewRowDecider: (any CapexOverviewRowDeciding)? = nil,
        relationKindDecider: (any RelationKindDeciding)? = nil,
        segmentReorgDecider: (any SegmentReorgDeciding)? = nil
    ) {
        self.cacheDir = cacheDir
        let store = EdinetCacheStore(cacheDir: edinetCacheDir(cacheDir))
        let xbrlObjectStore: (any XbrlObjectStoring)? =
            R2StorageConfig.resolveXbrlFromEnvironment().map { R2XbrlObjectStore(config: $0) }
        self.edinetClient = EdinetAPIClient(
            apiKey: apiKey, cacheStore: store, xbrlObjectStore: xbrlObjectStore)
        self.cacheManager = CacheManager(cacheDir: derivedCacheDir(cacheDir))
        self.overviewChatClient = overviewChatClient
        self.overviewModel = overviewModel
        self.segmentNoteDecider = segmentNoteDecider
        self.revenueRecognitionColumnDecider = revenueRecognitionColumnDecider
        self.geographyColumnDecider = geographyColumnDecider
        self.segmentInfoDecider = segmentInfoDecider
        self.capexProseDecider = capexProseDecider
        self.interestBearingDebtDecider = interestBearingDebtDecider
        self.sgaLineDecider = sgaLineDecider
        self.cashFlowFinancingDecider = cashFlowFinancingDecider
        self.segmentMemberRoleDecider = segmentMemberRoleDecider
        self.segmentProfitDecider = segmentProfitDecider
        self.revenueRecognitionRowRoleDecider = revenueRecognitionRowRoleDecider
        self.employeesTableDecider = employeesTableDecider
        self.capexOverviewRowDecider = capexOverviewRowDecider
        self.relationKindDecider = relationKindDecider
        self.segmentReorgDecider = segmentReorgDecider
        self.businessSegmentDimensionCache = BusinessSegmentDimensionCache()
    }
}

/// 事業セグメント dimension の fact / ラベルを docID 単位でメモする。
/// ingest が軸ごとに `runBreakdownIngest` するため、同一書類の XML 再パースを避ける落とし所。
/// doc 単位の一括解決（軸ループ自体の再設計）は別スコープ。
actor BusinessSegmentDimensionCache {
    struct Entry: Sendable {
        let facts: [BreakdownFact]
        let labelsByTag: [String: String]
    }

    private var entries: [String: Entry] = [:]
    private var reconcilingMembers: [String: Set<String>] = [:]

    /// 書類ごとに1回だけ Jev に聞く（`SegmentMemberRoleJevPicker`）。キーが無ければ空。
    /// Jev に全サンプルが届かなかったとき（通信失敗など）は nil。キャッシュせず、次の呼び出しで聞き直す。
    func reconcilingMembers(
        docID: String, xbrlDir: URL, decider: (any SegmentMemberRoleDeciding)?
    ) async -> Set<String>? {
        if let hit = reconcilingMembers[docID] { return hit }
        guard let decider else { return [] }
        let entry = load(docID: docID, xbrlDir: xbrlDir)
        let candidates = SegmentMemberRoleJevPicker.candidates(
            facts: entry.facts, labelsByTag: entry.labelsByTag)
        let picked = await SegmentMemberRoleJevPicker.pick(
            candidates: candidates, decider: decider, docID: docID)
        if !picked.members.isEmpty || candidates.count >= 2 {
            printError("segment member roles \(docID): \(picked.sentences.joined(separator: " "))\n")
        }
        if picked.unavailable { return nil }
        reconcilingMembers[docID] = picked.members
        return picked.members
    }

    func load(docID: String, xbrlDir: URL) -> Entry {
        if let hit = entries[docID] { return hit }
        let contextMap = BreakdownExtractor.loadDimensionContextMap(xbrlDir: xbrlDir)
        let facts = BreakdownExtractor.extractFactsByDimension(
            xbrlDir: xbrlDir, dimensionKeywords: Xbrl.businessSegmentDimensionKeywords,
            contextMap: contextMap)
        let labelsByTag = XBRLUtils.breakdownMemberLabels(in: xbrlDir)
        let entry = Entry(facts: facts, labelsByTag: labelsByTag)
        entries[docID] = entry
        return entry
    }
}

// MARK: - Factory

/// EDINET API キーを解決する。blt-server はヘッドレスなサーバープロセスのため、
/// BLT_EDINET_API_KEY 環境変数のみを見る。
private func resolveEdinetApiKey() async -> String? {
    let envKey = ProcessInfo.processInfo.environment["BLT_EDINET_API_KEY"]
    return (envKey?.isEmpty == false) ? envKey : nil
}

/// Overview 生成の OpenRouter エンドポイント。
/// `OPENROUTER_OVERVIEW_API_KEY` のみ読む。未設定なら nil。
func resolveOverviewLLMEndpoint(
    _ env: [String: String] = ProcessInfo.processInfo.environment
) -> ChatCompletionEndpoint? {
    func nonEmpty(_ key: String) -> String? {
        let value = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }
    guard let apiKey = nonEmpty(companyOverviewAPIKeyEnv) else { return nil }
    let model = nonEmpty(companyOverviewModelEnv) ?? companyOverviewDefaultModel
    let baseURL = nonEmpty(companyOverviewBaseURLEnv) ?? Api.openrouterBaseURL
    return ChatCompletionEndpoint(
        baseURL: baseURL, apiKey: apiKey, model: model, timeoutSeconds: 90,
        provider: .openrouter, maxTokens: 1024)
}

/// EDINET API キー（env 優先）と設定から BltServerContext を構築する。
/// EDINET API キーが未設定なら nil を返す（呼び出し元がユーザー向けメッセージを出す）。
/// Decisions キー未設定でも 内訳取り込み の xbrl_facts 経路は動く（html_table の Jev 列選択のみに影響）。
public func makeBltServerContext() async -> BltServerContext? {
    let env = ProcessInfo.processInfo.environment
    guard let key = await resolveEdinetApiKey() else {
        return nil
    }
    let cacheDirStr = await settingsStore.get(.cacheDir) ?? ""
    let cacheDir = URL(
        fileURLWithPath: cacheDirStr.isEmpty ? settingsStore.cacheDir.path : cacheDirStr)
    let overviewEndpoint = resolveOverviewLLMEndpoint(env)
    let overviewChatClient: ChatCompleting =
        overviewEndpoint.map { ChatCompletionClient(endpoint: $0) } ?? UnavailableChatClient()
    let decisionsClient = resolveOpenRouterDecisionsEndpoint(env).map {
        OpenRouterDecisionsClient(endpoint: $0)
    }
    let segmentNoteDecider: (any SegmentNoteDeciding)? = decisionsClient.map {
        OpenRouterSegmentNoteDecider(client: $0)
    }
    let revenueRecognitionColumnDecider: (any RevenueRecognitionColumnDeciding)? =
        decisionsClient.map {
            OpenRouterRevenueRecognitionColumnDecider(client: $0)
        }
    let geographyColumnDecider: (any RevenueRecognitionColumnDeciding)? =
        decisionsClient.map {
            OpenRouterGeographyColumnDecider(client: $0)
        }
    let segmentInfoDecider: (any SegmentInfoDeciding)? = decisionsClient.map {
        OpenRouterSegmentInfoDecider(client: $0)
    }
    let capexProseDecider: (any CapexProseDeciding)? = decisionsClient.map {
        OpenRouterCapexProseDecider(client: $0)
    }
    let interestBearingDebtDecider: (any InterestBearingDebtDeciding)? = decisionsClient.map {
        OpenRouterInterestBearingDebtDecider(client: $0)
    }
    let sgaLineDecider: (any SgaLineDeciding)? = decisionsClient.map {
        OpenRouterSgaLineDecider(client: $0)
    }
    let cashFlowFinancingDecider: (any CashFlowFinancingRowDeciding)? = decisionsClient.map {
        OpenRouterCashFlowFinancingRowDecider(client: $0)
    }
    let segmentMemberRoleDecider: (any SegmentMemberRoleDeciding)? = decisionsClient.map {
        OpenRouterSegmentMemberRoleDecider(client: $0)
    }
    let segmentProfitDecider: (any SegmentProfitDeciding)? = decisionsClient.map {
        OpenRouterSegmentProfitDecider(client: $0)
    }
    let revenueRecognitionRowRoleDecider: (any RevenueRecognitionRowRoleDeciding)? = decisionsClient.map {
        OpenRouterRevenueRecognitionRowRoleDecider(client: $0)
    }
    let employeesTableDecider: (any EmployeesTableDeciding)? = decisionsClient.map {
        OpenRouterEmployeesTableDecider(client: $0)
    }
    let capexOverviewRowDecider: (any CapexOverviewRowDeciding)? = decisionsClient.map {
        OpenRouterCapexOverviewRowDecider(client: $0)
    }
    let segmentReorgDecider: (any SegmentReorgDeciding)? = decisionsClient.map {
        OpenRouterSegmentReorgDecider(client: $0)
    }
    let relationKindDecider: (any RelationKindDeciding)? = decisionsClient.map {
        OpenRouterRelationKindDecider(client: $0)
    }
    return BltServerContext(
        apiKey: key, cacheDir: cacheDir, overviewChatClient: overviewChatClient,
        overviewModel: overviewEndpoint?.model ?? companyOverviewDefaultModel,
        segmentNoteDecider: segmentNoteDecider,
        revenueRecognitionColumnDecider: revenueRecognitionColumnDecider,
        geographyColumnDecider: geographyColumnDecider,
        segmentInfoDecider: segmentInfoDecider,
        capexProseDecider: capexProseDecider,
        interestBearingDebtDecider: interestBearingDebtDecider,
        sgaLineDecider: sgaLineDecider,
        cashFlowFinancingDecider: cashFlowFinancingDecider,
        segmentMemberRoleDecider: segmentMemberRoleDecider,
        segmentProfitDecider: segmentProfitDecider,
        revenueRecognitionRowRoleDecider: revenueRecognitionRowRoleDecider,
        employeesTableDecider: employeesTableDecider,
        capexOverviewRowDecider: capexOverviewRowDecider,
        relationKindDecider: relationKindDecider,
        segmentReorgDecider: segmentReorgDecider)
}

// MARK: - REST Facade

public extension BltServerContext {
    func searchCompanies(q: String) async -> BltServerResponse {
        let results = await masterDataManager.search(q, limit: Api.companySearchLimit)
        return .ok(results.map(companyJSON))
    }

    func getFilings(code: String, maxYears: Int) async -> BltServerResponse {
        let stock = await masterDataManager.getByCode(code)
        let service = FilingService(edinetClient: edinetClient)
        let docs = await service.searchFilings(
            code: code, maxYears: maxYears, maxDocuments: Api.filingsMaxDocuments)

        let filings: [[String: Any]] = docs.map { doc in
            filingDict(
                docID: doc["docID"] as? String ?? "",
                docType: doc["docTypeCode"] as? String ?? "",
                rawFyEnd: doc["edinet_fy_end"] as? String ?? "",
                submitAt: (doc["submitDateTime"] as? String) ?? (doc["submitDate"] as? String) ?? "",
                docDescription: doc["docDescription"] as? String ?? "")
        }

        return .ok(["code": code, "name": stock?.coName ?? "", "filings": filings])
    }

    /// 書類同期 DB（`edinet_documents`）から取り込んだ書類レコードで filings 応答を組み立てる。
    /// ライブ EDINET 探索（getFilings）と同一スキーマを返す read 経路。EDINET 取得を伴わず OOM を避ける。
    /// records は呼び出し側（BltServerCore）が当該銘柄分を DB から引いて渡す（空なら呼ばれない）。
    func getFilingsFromRecords(
        code: String, records: [EdinetDocumentRecord], maxYears: Int
    ) async -> BltServerResponse {
        let stock = await masterDataManager.getByCode(code)
        let filings = filingsList(from: records, maxYears: maxYears)
        return .ok(["code": code, "name": stock?.coName ?? "", "filings": filings])
    }

    /// 財務サマリ（公開契約 `FinancialsResponse`）を計算する。
    /// 財務取り込み（`blt-ingest ingest` → Neon 保存）の単一の実装点。
    /// EDINET 取得・XBRL パースを伴う高コスト処理。「有価証券報告書未提出」（対象外）と
    /// 「抽出失敗」を区別して返す（戻り値パターン、issue #86）。
    func computeFinancials(code: String, years: Int) async -> FinancialsComputeResult {
        let stock = await masterDataManager.getByCode(code)
        let analyzer = IndividualAnalyzer(
            edinetClient: edinetClient, cacheManager: cacheManager,
            edinetIndustry: stock?.s33nm, sgaLineDecider: sgaLineDecider,
            cashFlowFinancingDecider: cashFlowFinancingDecider)
        // Ingest は derived `individual_analysis_*` を使わない。そのキーは
        // `blueTickerVersion` であり `companyFinancialsCacheVersion`（fin-vN）ではない。
        // 既定 `useCache: true` のままだと fin-vN ingest が古 IBD/ROIC を現行として書く。
        switch await analyzer.analyze(code: code, analysisYears: years, useCache: false) {
        case .result(let result):
            return .success(
                FinancialsResponse(
                    code: code,
                    name: stock?.coName ?? result.code ?? "",
                    sector: stock?.s33nm ?? "",
                    market: stock?.mktNm ?? "",
                    result: result))
        case .notApplicable:
            return .notApplicable
        case .failed:
            return .failed
        }
    }

    /// 上場ユニバース（東証上場）の 4 桁コード集合。有報セクション取り込みの対象選定に使う
    /// （EDINET 公式 CSV の「上場区分」から導出。roadmap の著作権判断参照）。
    func listedCompanyCodes() async -> Set<String> {
        await masterDataManager.listedCodes()
    }

    /// 提出者種別が「外国法人・組合」の 4 桁コード。書類同期で `edinet_documents` から除外する。
    func foreignFilerCodes() async -> Set<String> {
        await masterDataManager.foreignFilerCodes()
    }

    /// 上場・国内法人の EDINETコード → 5 桁証券コード。書類の空 `secCode` を補う。
    func listedSecCodeByEdinetCode() async -> [String: String] {
        await masterDataManager.listedSecCodeByEdinetCode()
    }

    /// 4 桁上場コードに対応する EDINET 提出者コード。未収録は nil。
    func edinetCode(forListedCode code: String) async -> String? {
        await masterDataManager.edinetCode(forListedCode: code)
    }

    /// 4 桁コードごとの社名・業種（東証 33 業種名）。マスターに無いコードは含めない。
    /// 業種別の一覧（`/v1/benchmark/{group}`）が行に社名を付けるために使う。
    func companyDirectory(codes: [String]) async -> [String: (name: String, sector: String)] {
        var out: [String: (name: String, sector: String)] = [:]
        for code in codes {
            if let stock = await masterDataManager.getByCode(code) {
                out[code] = (name: stock.coName, sector: stock.s33nm)
            }
        }
        return out
    }

    /// 上場ユニバースのうち提出者業種が銀行業の 4 桁コード。業種 KPI（銀行）の対象選定に使う。
    /// 業種が銀行業でなくても許可リスト・銀行様式 IS・預金マーカーの会社は ingest 側で足す。
    func bankIndustryListedCodes() async -> Set<String> {
        await masterDataManager.listedCodes(inIndustry: Xbrl.bankEdinetIndustry)
    }

    /// 業種 KPI ステップ 1: 銀行の jppfs BNK 数値と預貸率・OHR。決定論のみ。
    /// 対象は ingest が「業種が銀行業」または「statements に預金マーカー / 銀行様式 IS」または
    /// 許可リストで先に絞る。抽出側は預金マーカーだけでは対象にせず、業種＝銀行業・許可リスト・
    /// 損益計算書の銀行様式（`OrdinaryIncomeBNK`）で判定する。
    func extractIndustryKpis(
        docID: String, code: String, correctionDocIDs: [String] = []
    ) async -> IndustryKpiResolveResult {
        let industry = await masterDataManager.getByCode(code)?.s33nm
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        return BankIndustryKpiExtractor.resolve(
            xbrlDir: xbrlDir, edinetIndustry: industry, listedCode: code)
    }

    /// Statement 取り込み（Statement 本体）: 単一書類の XBRL から BS/PL/CF/SS を抽出する。決定論のみ（LLM不要）。
    /// statements 取り込みと同型: 1書類分のみを扱い、複数年度の履歴集約は
    /// 行わない。US-GAAP は `.notApplicable`（連結に数値 fact が無く正規化不可。notes と同方針）。
    /// ダウンロード失敗は `.failed`。
    func extractStatement(
        docID: String, statementTypes: Set<StatementSectionType> = Set(StatementSectionType.allCases),
        correctionDocIDs: [String] = []
    ) async -> StatementDocResolveResult {
        let analyzer = StatementAnalyzer(edinetClient: edinetClient)
        return await analyzer.extract(
            docID: docID, statementTypes: statementTypes, correctionDocIDs: correctionDocIDs)
    }

    /// ユーザーが用意した優先コード一覧（`assets/nikkei225.csv`）の証券コード集合。
    /// financials/breakdowns/statement-notes 取り込みの処理順序づけに使う
    /// （対象選定ではなく優先度のみ）。ファイル未配置なら空集合（優先なし・従来どおりの順序にフォールバック）。
    func priorityIngestCodes() async -> Set<String> {
        loadPriorityIngestCodes()
    }

    /// ローカル XBRL キャッシュに展開済みの docID。内訳取り込みが軸を跨いで同じ書類を先に回すため。
    func cachedXbrlDocIDs() async -> Set<String> {
        await edinetClient.cachedXbrlDocIDs()
    }

    /// 財務諸表注記取り込み: 書類1件分の `borrowings_schedule` note_type を解決する。ロジックは
    /// `StatementNotesResolver.resolveBorrowingsSchedule`（＝`BorrowingsSchedule.extractRows`、
    /// `IBDExtractor` が使う `extract` と表探索ロジックを共有）に委譲する。
    func resolveBorrowingsScheduleNote(docID: String, correctionDocIDs: [String] = [])
        async -> StatementNoteResolveResult
    {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        return statementNoteByRecordingOverlayRegressions(
            StatementNotesResolver.resolveBorrowingsSchedule(xbrlDir: xbrlDir), xbrlDir: xbrlDir)
    }

    /// 財務諸表注記取り込み: 書類1件分の `lease_liabilities` note_type を解決する。
    /// 連結 BS タグまたは IFRS リース注記 TextBlock（`IFRSLease`）から決定論で抽出する。
    func resolveLeaseLiabilitiesNote(docID: String, correctionDocIDs: [String] = [])
        async -> StatementNoteResolveResult
    {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        return statementNoteByRecordingOverlayRegressions(
            StatementNotesResolver.resolveLeaseLiabilities(xbrlDir: xbrlDir), xbrlDir: xbrlDir)
    }

    /// 財務諸表注記取り込み: 書類1件分の `sga_expense_breakdown` note_type を解決する。
    /// 連結損益計算書関係注記の構造化 `*SGA` / IFRS 販管費費目タグから決定論で抽出する。
    func resolveSgaExpenseBreakdownNote(docID: String, correctionDocIDs: [String] = [])
        async -> StatementNoteResolveResult
    {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        return statementNoteByRecordingOverlayRegressions(
            StatementNotesResolver.resolveSgaExpenseBreakdown(xbrlDir: xbrlDir), xbrlDir: xbrlDir)
    }

    /// 財務諸表注記取り込み: 書類1件分の `per_share_information` note_type を解決する。ロジックは
    /// `StatementNotesResolver.resolvePerShareInformation` に委譲する（「業績等の概要」の
    /// 離散数値タグから決定論で抽出、LLM 不要）。財務取り込み の単一値（EPSのみ）passthrough を
    /// 置き換える（実データレビューでBPS・潜在株式調整後EPSも取得可能と判明、2026-08-02）。
    func resolvePerShareInformationNote(docID: String, correctionDocIDs: [String] = [])
        async -> StatementNoteResolveResult
    {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        return statementNoteByRecordingOverlayRegressions(
            StatementNotesResolver.resolvePerShareInformation(xbrlDir: xbrlDir), xbrlDir: xbrlDir)
    }

    /// 財務諸表注記取り込み: 書類1件分の `issued_shares_and_capital` note_type を解決する。ロジックは
    /// `StatementNotesResolver.resolveIssuedSharesAndCapital` に委譲する。期末スナップショット（離散タグ:
    /// 発行済・資本金・資本準備金）と textblock 表のイベント列を併記（LLM不要）。
    func resolveIssuedSharesAndCapitalNote(docID: String, correctionDocIDs: [String] = [])
        async -> StatementNoteResolveResult
    {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        return statementNoteByRecordingOverlayRegressions(
            StatementNotesResolver.resolveIssuedSharesAndCapital(xbrlDir: xbrlDir), xbrlDir: xbrlDir)
    }

    /// 有報(120)の XBRL。同一 FY の訂正(130)があれば、パースできるものを提出順に overlay する。
    func downloadAnnualFilingXbrl(docID: String, correctionDocIDs: [String] = []) async -> URL? {
        await resolveAnnualXbrlDirectory(
            originalDocID: docID,
            correctionDocIDs: correctionDocIDs,
            download: { await edinetClient.downloadDocument($0) })
    }
}

// MARK: - Overview

/// Overview 生成結果（ingest 用）。ダウンロード失敗と生成完了を分ける。
/// 入力空（applicable=false）も `.generated`（行を残して次回 skip する）。
public enum CompanyOverviewResolveResult: Sendable {
    /// 生成できた（検証失敗の `ok=false` も含む。`needs_review` で再試行する）。
    case generated(draft: CompanyOverviewDraft, sourceText: String)
    /// 書類取得自体が失敗。行は作らない。
    case failed
}

// MARK: - 内訳取り込み（事業別・地域別内訳）

/// 内訳取り込み 内訳（business / geography）の解決結果（`computeFinancials` と同じ3値パターン）。
public enum BreakdownResolveResult: Sendable {
    /// 解決成功。格納用ペイロード一式。
    case resolved(
        payload: BreakdownSnapshotPayload, source: String, contentHash: String,
        audit: LLMBreakdownAuditPayload?)
    /// 書類の取得・抽出自体は成功したが、当該軸の内訳が解決できなかった。
    /// `reason` は `breakdownNotApplicable*`（`Models/BreakdownContract.swift`）のいずれか。
    /// 呼び出し元の `BreakdownIngest` が `company_breakdowns.not_applicable_reason` へ永続化する
    /// （business / geography どちらも REST/MCP の 404 応答へ反映）。
    case notApplicable(reason: String, audit: LLMBreakdownAuditPayload?)
    /// 書類取得・抽出自体が失敗（EDINET ダウンロード不可等）。行は作らない。
    case failed

    /// 監査の無い not_applicable。既存の呼び出しはこちら。
    public static func notApplicable(reason: String) -> BreakdownResolveResult {
        .notApplicable(reason: reason, audit: nil)
    }
}

public extension BltServerContext {
    /// 関係（顧客・グループ会社・出資先・大株主）の抽出（ingest 用。stage は `relations`）。
    /// 区分の目印が無い関係会社表だけ Jev（`RelationKindJev`）。キーが無ければ `unclassified` のまま。
    func extractCompanyRelations(
        docID: String, correctionDocIDs: [String] = []
    ) async -> CompanyRelationsResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let result = CompanyRelationsExtractor.extract(xbrlDir: xbrlDir)
        return .extracted(
            await RelationKindJev.apply(result, decider: relationKindDecider, docID: docID))
    }

    /// 関係会社表の Jev が使えるか（キー未設定なら Jev 保留の書類を再試行しない）。
    var canDecideRelationKinds: Bool { relationKindDecider != nil }

    /// 名前解決の EDINET 提出者索引（`assets/EdinetcodeDlInfo.csv` の全行）。
    func relationNameDirectory() async -> RelationNameDirectory {
        RelationNameDirectory(filers: await edinetFilerNames())
    }
}

public extension BltServerContext {
    /// Overview 生成（ingest 用）。Filing `texts` には足さない。格納先は `company_overviews`
    /// （会社1社=1行。stage は `overviews`。公開 REST は `GET /v1/companies/{code}/overview`）。
    /// 社名・業種はマスタから引く（プロンプト用。本文からの補完には使わない）。
    func generateCompanyOverview(
        docID: String, code: String, correctionDocIDs: [String] = []
    ) async -> CompanyOverviewResolveResult {
        let stock = await masterDataManager.getByCode(code)
        return await generateCompanyOverview(
            docID: docID, code: code, name: stock?.coName ?? "", sector: stock?.s33nm ?? "",
            correctionDocIDs: correctionDocIDs)
    }

    /// Overview 生成（ingest 用）。社名・業種を呼び出し側が渡す。
    func generateCompanyOverview(docID: String, code: String, name: String, sector: String,
        correctionDocIDs: [String] = [])
        async -> CompanyOverviewResolveResult
    {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let businessText = DescriptionOfBusinessExtractor.extract(in: xbrlDir)
        var sourceText = businessText
        var input = CompanyOverviewInput(
            code: code, name: name, sector: sector, docID: docID, sourceText: sourceText)
        var draft = await CompanyOverviewGenerator.generate(
            input: input, client: overviewChatClient, model: overviewModel)
        if !draft.applicable {
            let fallback = ReportableSegmentsOverviewExtractor.extract(in: xbrlDir)
            if !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sourceText = fallback
                input = CompanyOverviewInput(
                    code: code, name: name, sector: sector, docID: docID, sourceText: fallback,
                    inputKey: companyOverviewSegmentOverviewInputKey,
                    sectionTitle: companyOverviewSegmentOverviewSectionTitle)
                draft = await CompanyOverviewGenerator.generate(
                    input: input, client: overviewChatClient, model: overviewModel,
                    retryWhenApplicableFalse: true)
            } else if !draft.ok, draft.attempts < companyOverviewMaxAttempts {
                draft = await CompanyOverviewGenerator.generate(
                    input: input, client: overviewChatClient, model: overviewModel,
                    retryWhenApplicableFalse: true)
            }
        }
        return .generated(draft: draft, sourceText: sourceText)
    }

    /// セグメント注記の Jev。`extracted == nil` は省略確定（呼び出し側が not_applicable にする）。
    /// business の専用タグに**当期**本文があるとき、収益認識の分解表も製品・サービス別表も無く、
    /// かつ当期の報告セグメント売上 member が 1 以下なら `single_segment_disclosed`。
    /// 製品・サービス別表があるときは専用タグで短絡せず表ステップへ進む（475A S100YJX2）。
    /// 前期だけの製品・サービス別表は数えない（4167 S100OFB9）。
    /// 当期 member が 2 以上ならタグを信じず表ステップへ進む。分解表があるときは表ステップへ進む。
    /// 選んだ表が合計行だけでカテゴリが無いときは専用タグへ戻す（8771）。
    /// 顧客表・製品90％・本邦90％はその省略を取り消さない。
    /// 専用タグは geography を飛ばさない。キーがある geography は Jev のまま。
    /// キーが無いとき、応答が無いときは、専用タグ以外は抽出結果をそのまま返す。
    /// 呼び出し失敗では `needsReview` を足さない。
    /// 表を選んだときは確率に関係なくその表を残す。ただし組立不能・前期・非製品（製品表あり）
    /// の keepTable は1表に閉じない。`none_of_these` の確率が閾値未満のときは
    /// 抽出結果を変えず、`needsReview` を立てる。
    /// 決定論が単一セグメントまたは LLM の NR にしたあとは Jev 第二パスで妥当性を聞く。
    /// 低信頼は提案を維持する（published-wrong=0）。
    internal func segmentsAfterNoteDecision(
        axis: SegmentNoteAxis, docID: String, extracted: ExtractedBreakdown, xbrlDir: URL,
        consolidatedSales: Double?, labelsByTag: [String: String]
    ) async -> (extracted: ExtractedBreakdown?, outcome: SegmentNoteDecisionOutcome) {
        let pass = (extracted: extracted as ExtractedBreakdown?, outcome: SegmentNoteDecisionOutcome.unchanged)
        let currentYearReportableCount =
            BreakdownExtractor.currentYearReportableOperatingSegmentSalesMemberCount(xbrlDir: xbrlDir)
        let fiscalYearEnd = BreakdownExtractor.currentFiscalYearEnd(fromXbrlDir: xbrlDir)
        let sentences = BreakdownExtractor.segmentNoteOmissionSentences(xbrlDir: xbrlDir)
        if axis == .business,
            let tagText = BreakdownExtractor.dedicatedSingleSegmentTagTrustedForOmission(xbrlDir: xbrlDir),
            !extracted.tables.contains(where: {
                $0.heading == BreakdownExtractor.revenueRecognitionHeading
            }),
            !SegmentInfoLLMNormalizer.hasUsableProductOrBusinessTable(
                extracted.tables.filter { !BreakdownExtractor.isPriorOnlyProductOrServiceTable($0) })
        {
            let omitted = SegmentNoteDecision.dedicatedTagBusinessOutcome(docID: docID, tagText: tagText)
            return await applyingReviewedOmission(
                omitted, axis: axis, docID: docID, extracted: extracted, sentences: sentences,
                fiscalYearEnd: fiscalYearEnd)
        }
        guard let decider = segmentNoteDecider else { return pass }
        let tablesForDecision: [BreakdownTable]
        if axis == .geography {
            let current = extracted.tables.filter {
                $0.period != "前期" || BreakdownExtractor.htmlTableHasCurrentPeriodRow($0)
            }
            tablesForDecision = current
        } else {
            tablesForDecision = extracted.tables
        }
        guard !tablesForDecision.isEmpty else { return pass }
        let clean: Bool
        if let snapshot = BreakdownNormalizer.normalize(
            extracted, consolidatedSales: consolidatedSales, labelsByTag: labelsByTag)
        {
            switch axis {
            case .business:
                clean = snapshot.axis == breakdownAxisProductService && !snapshot.needsReview
            case .geography:
                clean = snapshot.axis == "geography" && !snapshot.needsReview
            }
        } else {
            clean = false
        }
        let outcome = await SegmentNoteDecision.decide(
            axis: axis, docID: docID, tables: tablesForDecision,
            sentences: sentences,
            hasCleanDeterministicSnapshot: clean, decider: decider)
        switch outcome.action {
        case .unchanged:
            return (extracted, outcome)
        case .omitBusiness:
            guard axis == .business else { return (extracted, outcome) }
            if currentYearReportableCount >= 2 {
                var kept = outcome
                kept.action = .unchanged
                kept.omissionReason = nil
                kept.needsReview = true
                return (extracted, kept)
            }
            let resolved = SegmentNoteDecision.resolveBusinessOmissionReason(
                outcome,
                reportedSegmentsAreGeographic: BreakdownExtractor.reportedOperatingSegmentsAreGeographic(
                    xbrlDir: xbrlDir))
            if resolved.action == .omitBusiness {
                if SegmentInfoLLMNormalizer.hasUsableProductOrBusinessTable(extracted.tables) {
                    var kept = resolved
                    kept.action = .unchanged
                    kept.omissionReason = nil
                    return (extracted, kept)
                }
                return await applyingReviewedOmission(
                    resolved, axis: axis, docID: docID, extracted: extracted, sentences: sentences,
                    fiscalYearEnd: fiscalYearEnd)
            }
            return (extracted, resolved)
        case .omitGeography:
            return (axis == .geography ? nil : extracted, outcome)
        case .keepTable(let index):
            let originalIndex: Int
            if axis == .geography {
                let current = extracted.tables.enumerated().filter {
                    $0.element.period != "前期"
                        || BreakdownExtractor.htmlTableHasCurrentPeriodRow($0.element)
                }
                originalIndex = current.indices.contains(index) ? current[index].offset : index
            } else {
                originalIndex = index
            }
            return isolatingKeptTableIfSafe(
                extracted, index: originalIndex, outcome: outcome, fiscalYearEnd: fiscalYearEnd)
        }
    }

    /// 単一セグメント提案を Jev 第二パスで確認する。表が高信頼なら keepTable。
    /// キー無し・表無しは提案のまま省略する。
    private func applyingReviewedOmission(
        _ omitted: SegmentNoteDecisionOutcome,
        axis: SegmentNoteAxis,
        docID: String,
        extracted: ExtractedBreakdown,
        sentences: [String],
        fiscalYearEnd: String?
    ) async -> (extracted: ExtractedBreakdown?, outcome: SegmentNoteDecisionOutcome) {
        guard let decider = segmentNoteDecider, !extracted.tables.isEmpty else {
            return (nil, omitted)
        }
        let reviewed = await SegmentNoteDecision.review(
            proposal: .singleSegment(
                reason: omitted.audit?.decisionSource ?? breakdownNotApplicableSingleSegmentDisclosed),
            axis: axis, docID: docID, tables: extracted.tables, sentences: sentences,
            existing: omitted, decider: decider)
        if case .keepTable(let index) = reviewed.action {
            return isolatingKeptTableIfSafe(
                extracted, index: index, outcome: reviewed, fiscalYearEnd: fiscalYearEnd)
        }
        return (nil, reviewed)
    }

    private func isolatingKeptTableIfSafe(
        _ extracted: ExtractedBreakdown,
        index: Int,
        outcome: SegmentNoteDecisionOutcome,
        fiscalYearEnd: String?
    ) -> (extracted: ExtractedBreakdown?, outcome: SegmentNoteDecisionOutcome) {
        guard extracted.tables.indices.contains(index) else { return (extracted, outcome) }
        guard SegmentInfoLLMNormalizer.shouldIsolateKeptTable(
            index: index, tables: extracted.tables, fiscalYearEnd: fiscalYearEnd)
        else {
            return (extracted, outcome)
        }
        var copy = extracted
        copy.tables = [extracted.tables[index]]
        return (copy, outcome)
    }

    /// 報告セグメント軸。出典はセグメント情報の報告セグメント表と XBRL ReportableSegment facts。
    /// 製品表・地域別関連情報からは作らない。単一セグメント / 90%省略は連結売上の1行（単一セグメントで売上が無い年は金額 0）。
    func resolveSegmentBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let reportable = BreakdownExtractor.extractReportableSegmentInfo(xbrlDir: xbrlDir)
        let financials = StatementFinancialsResolver.resolve(xbrlDir: xbrlDir)
        let consolidatedSales = financials?.geographyCoverageSales ?? financials?.sales
        let labelsByTag = XBRLUtils.loadLabelsByTag(in: xbrlDir)
        let pattern = await classifySegmentNotePattern(
            axis: .segment, docID: docID, xbrlDir: xbrlDir, reportable: reportable)
        let employeeLabels = await employeeJoinLabels(
            docID: docID, xbrlDir: xbrlDir, labelsByTag: labelsByTag)
        let hash = breakdownContentHash(extracted: reportable, consolidatedSales: consolidatedSales)
        let result = await SegmentBreakdownResolver.resolve(
            reportable: reportable, consolidatedSales: consolidatedSales,
            labelsByTag: labelsByTag, denominatorTag: nil,
            segmentInfoDecider: segmentInfoDecider,
            columnDecider: revenueRecognitionColumnDecider,
            segmentProfitDecider: segmentProfitDecider,
            fiscalYearEnd: BreakdownExtractor.currentFiscalYearEnd(fromXbrlDir: xbrlDir),
            docID: docID, xbrlDir: xbrlDir, pattern: pattern, employeeLabels: employeeLabels)
        if let snapshot = result.snapshot {
            var payload = await segmentPayloadWithMetricCells(
                breakdownSnapshotPayload(from: snapshot), docID: docID, xbrlDir: xbrlDir)
            payload.segmentStructure = SegmentV3.segmentStructure(
                classification: pattern.classification, rows: payload.rows)
            return attachingPattern(
                pattern,
                to: breakdownByRecordingOverlayRegressions(
                    .resolved(
                        payload: payload,
                        source: result.source.rawValue, contentHash: hash,
                        audit: result.audit.map(llmBreakdownAuditPayload(from:))),
                    xbrlDir: xbrlDir))
        }
        if pattern.classification == .notDisclosed || reportable.method == "not_found" {
            return attachingPattern(
                pattern, to: .notApplicable(reason: breakdownNotApplicableNotFound))
        }
        return attachingPattern(
            pattern, to: .notApplicable(reason: breakdownNotApplicableUnknown,
                                        audit: result.audit.map(llmBreakdownAuditPayload(from:))))
    }

    /// segment-v3: 売上・利益・資産・CE・NAA を member 和集合の1行に載せ、Overview は別ブロック。
    fileprivate func segmentPayloadWithMetricCells(
        _ payload: BreakdownSnapshotPayload, docID: String, xbrlDir: URL
    ) async -> BreakdownSnapshotPayload {
        let cached = await businessSegmentDimensionCache.load(docID: docID, xbrlDir: xbrlDir)
        let memberParents = XBRLUtils.operatingSegmentMemberParents(in: xbrlDir)
        let ceTags = SegmentMetricDiscovery.capitalExpenditureTags(in: cached.facts)
        let naaTags = Xbrl.segmentNoncurrentAssetAdditionTags
        let cePresent = CapexNormalizer.filingHasCurrentTags(in: xbrlDir, tags: ceTags)
        let naaPresent = CapexNormalizer.filingHasCurrentTags(in: xbrlDir, tags: naaTags)
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let durationFS = fieldSetFromDuration(allTags)
        let ceItem = resolveItem(durationFS, tags: ceTags)
        let naaItem = resolveItem(durationFS, tags: naaTags)
        let ceTotal: (value: Double, tag: String)? =
            ceItem.current.flatMap { value in
                guard let tag = ceItem.tag, value != 0 else { return nil }
                return (value, tag)
            }
        let naaTotal: (value: Double, tag: String)? =
            naaItem.current.flatMap { value in
                guard let tag = naaItem.tag, value != 0 else { return nil }
                return (value, tag)
            }
        var assets = BreakdownNormalizer.normalizeSegmentAssets(
            facts: cached.facts, labelsByTag: cached.labelsByTag, memberParents: memberParents)
        assets = BreakdownNormalizer.enrichSegmentAssetsWithDifferenceTable(
            snapshot: assets, xbrlDir: xbrlDir)
        var capitalExpenditures = BreakdownNormalizer.normalizeCapitalExpenditures(
            facts: cached.facts, labelsByTag: cached.labelsByTag, memberParents: memberParents)
        capitalExpenditures = CapexNormalizer.withCompanyTotalDenominator(
            capitalExpenditures, companyTotal: ceTotal, warningPrefix: "capital_expenditures")
            ?? (cePresent
                ? CapexNormalizer.companyTotalSnapshot(
                    axis: breakdownAxisCapitalExpenditures, total: ceTotal,
                    warningPrefix: "capital_expenditures")
                : nil)
        var noncurrent = BreakdownNormalizer.normalizeNoncurrentAssetAdditions(
            facts: cached.facts, labelsByTag: cached.labelsByTag, memberParents: memberParents)
        noncurrent = CapexNormalizer.withCompanyTotalDenominator(
            noncurrent, companyTotal: naaTotal, warningPrefix: "noncurrent_asset_additions")
            ?? (!cePresent && naaPresent
                ? CapexNormalizer.companyTotalSnapshot(
                    axis: breakdownAxisNoncurrentAssetAdditions, total: naaTotal,
                    warningPrefix: "noncurrent_asset_additions")
                : nil)
        var overviewFacts = BreakdownNormalizer.normalizeCapitalExpendituresOverview(
            facts: cached.facts, labelsByTag: cached.labelsByTag, memberParents: memberParents)
        if let snapshot = overviewFacts {
            let filled = await CapexOverviewUntaggedRowFill.fill(
                snapshot: snapshot, facts: cached.facts, xbrlDir: xbrlDir,
                decider: capexOverviewRowDecider, docID: docID)
            overviewFacts = filled.snapshot
        }
        var overviewHTML: BreakdownSnapshot?
        if case .resolved(let note, _, _) =
            StatementNotesResolver.resolveCapitalExpendituresOverview(xbrlDir: xbrlDir),
            let segments = note.capexSegments
        {
            overviewHTML = BreakdownNormalizer.normalizeCapitalExpendituresOverview(
                segments: segments)
        }
        let overviewItem = BreakdownFinancialsResolver.breakdownCanonicalCapexOverviewItem(
            xbrlDir: xbrlDir)
        let overviewTotal: BreakdownMetricCellPayload? =
            overviewItem.value.flatMap { value in
                guard let tag = overviewItem.tag, value != 0 else { return nil }
                return BreakdownMetricCellPayload(
                    value: value, basis: breakdownSourceXbrlFacts, source: tag)
            }
        let overview = SegmentV3.pickOverview(html: overviewHTML, facts: overviewFacts)
        let equityMethod = BreakdownNormalizer.normalizeEquityMethodInvestments(
            facts: cached.facts, labelsByTag: cached.labelsByTag)
        // 「外部顧客への売上高」と「その他の収益を含む計」が両方あるときは、連結売上高に一致する計を採る。
        let externalResolution = SegmentExternalSales.resolve(
            facts: cached.facts,
            consolidatedSales: BreakdownFinancialsResolver.financialsCanonicalSales(xbrlDir: xbrlDir),
            labelsByTag: cached.labelsByTag, memberParents: memberParents)
        let external = externalResolution?.snapshot
        let edinetCode = XBRLUtils.extractTextblockHtml(
            in: xbrlDir, textblockTag: Xbrl.edinetCodeDEITag)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var memberPrefixes: [String: String] = [:]
        for fact in cached.facts {
            guard let member = XBRLUtils.primaryBreakdownMember(fact.dimensions),
                let prefix = fact.memberPrefix
            else { continue }
            if memberPrefixes[member] == nil { memberPrefixes[member] = prefix }
        }
        var assembled = SegmentV3.assemble(
            segment: payload, assets: assets, capitalExpenditures: capitalExpenditures,
            noncurrentAssetAdditions: noncurrent, overview: overview,
            overviewTotal: overviewTotal, equityMethod: equityMethod, external: external,
            externalSalesBasis: externalResolution?.salesBasis,
            priorYearExternal: externalResolution?.salesBasis == segmentSalesBasisExternal
                ? SegmentExternalSales.priorYear(
                    facts: cached.facts, labelsByTag: cached.labelsByTag,
                    memberParents: memberParents)
                : nil,
            edinetCode: edinetCode, memberPrefixes: memberPrefixes,
            labelsByTag: cached.labelsByTag)
        if assembled.overview?.total == nil {
            let filled = await fillCapexProse(
                payload: BreakdownSnapshotPayload(
                    axis: breakdownAxisCapex, denominator: 0, denominatorTag: "",
                    rows: [], sourceKind: assembled.sourceKind, needsReview: false, warnings: []),
                xbrlDir: xbrlDir, docID: docID)
            if case .resolved(let result) = filled,
                let yen = result.payload.capitalExpendituresOverview, yen.denominator > 0
            {
                var block = assembled.overview ?? SegmentOverviewPayload(total: nil, categories: [])
                block.total = BreakdownMetricCellPayload(
                    value: yen.denominator, basis: result.source, source: yen.denominatorTag)
                assembled.overview = block
            }
        }
        return assembled
    }

    /// 内訳取り込み: 書類1件分の geography 軸内訳を解決する。`GeographyBreakdownResolver` が
    /// xbrl_facts / geography_llm へ振り分ける。正当欠測（地域注記なし、または Jev が
    /// none_of_these）は `not_applicable` / `not_found`、正規化・列選択失敗は
    /// `unknown`（要再試行）。売上分母は同一 XBRL パスで直接解決する。
    func resolveGeographyBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let financials = StatementFinancialsResolver.resolve(xbrlDir: xbrlDir)
        let consolidatedSales = financials?.sales
        if consolidatedSales == nil || consolidatedSales == 0 {
            return .notApplicable(reason: breakdownNotApplicableNotFound)
        }
        let geography = BreakdownExtractor.extractGeographyInfo(xbrlDir: xbrlDir)
        if geography.method == "not_found" {
            // 本邦90%超・海外売上なしは related-info の地域ごとの情報の省略。のれん注記の
            // 「セグメント情報に同様」より先に採用する（6577 S100Z940）。
            let omission = BreakdownExtractor.geographyNotFoundReason(xbrlDir: xbrlDir)
            if BreakdownExtractor.geographyOmissionTakesPriority(overSameAs: omission) {
                return .notApplicable(reason: omission)
            }
            if let sameAs = await relatedInfoSameAsResult(
                axis: .geography, docID: docID, xbrlDir: xbrlDir)
            {
                return sameAs
            }
            return .notApplicable(reason: omission)
        }
        let labelsByTag = XBRLUtils.loadLabelsByTag(in: xbrlDir)
        // カバー判定と share の分母は PL トップライン（売上高の上の合計行など）。無ければ Summary 売上。
        // 注記ゲートの決定論スナップショット（clean 判定）も同じ分母で照らす。
        let coverageSales = financials?.geographyCoverageSales ?? consolidatedSales
        let gate = await segmentsAfterNoteDecision(
            axis: .geography, docID: docID, extracted: geography, xbrlDir: xbrlDir,
            consolidatedSales: coverageSales, labelsByTag: labelsByTag)
        guard let resolvedGeography = gate.extracted else {
            return .notApplicable(
                reason: BreakdownExtractor.geographyNotFoundReason(xbrlDir: xbrlDir),
                audit: gate.outcome.audit.map(LLMBreakdownAuditPayload.segmentNoteJev))
        }

        let hash = breakdownContentHash(extracted: resolvedGeography, consolidatedSales: coverageSales)
        let result = await GeographyBreakdownResolver.resolve(
            geography: resolvedGeography, consolidatedSales: coverageSales,
            columnDecider: geographyColumnDecider, labelsByTag: labelsByTag,
            fiscalYearEnd: BreakdownExtractor.currentFiscalYearEnd(fromXbrlDir: xbrlDir),
            docID: docID,
            salesLabel: financials?.geographyCoverageSalesLabel ?? financials?.salesLabel)
        guard let snapshot = result.snapshot else {
            // Resolver の notFound は「地域注記なし」または列が無い／none_of_these。
            // audit があれば Jev が明示的に非該当と答えた、または当期の地域表が無く前期表だけ
            // （本邦90％省略。6706）の正当欠測。audit 無しで表だけある場合は
            // 列選択失敗の可能性が高いので unknown（再試行）に落とす。
            // 前期の表だけで not_found にした書類は、その根拠（`prior_period_tables_only`）を llm_audit に残す。
            // Jev の非該当 audit は従来どおり載せない（jev.needs_review で行の needs_review が変わるため）。
            let reason: String
            var audit: LLMBreakdownAuditPayload?
            if result.source == .notFound {
                if result.audit != nil || geography.tables.isEmpty {
                    // 前期の表だけ残る本邦90％省略（6706）もここ。省略文があれば国内中心の reason にする。
                    reason = BreakdownExtractor.geographyNotFoundReason(xbrlDir: xbrlDir)
                    if result.audit?.notes == GeographyBreakdownLLMNormalizer.priorPeriodTablesOnlyNote {
                        audit = result.audit.map(llmBreakdownAuditPayload(from:))
                    }
                } else {
                    // 表がある（1 セルのレイアウト表など）が列を選べない。本邦90％・海外なしの省略文があれば
                    // その reason（決定論）、無ければ unknown（再試行）。
                    reason = BreakdownExtractor.classifyGeographyOmission(
                        sentences: BreakdownExtractor.segmentNoteSentences(xbrlDir: xbrlDir))
                        ?? breakdownNotApplicableUnknown
                }
            } else {
                reason = breakdownNotApplicableUnknown
            }
            return applyingSegmentNoteDecision(
                gate.outcome, to: .notApplicable(reason: reason, audit: audit))
        }
        // 地域ごとの有形固定資産／非流動資産のセル（決定論。表が確定できなければ付けない）。
        var payload = breakdownSnapshotPayload(from: snapshot)
        if let assets = GeographyAssetCells.extract(xbrlDir: xbrlDir) {
            payload = GeographyAssetCells.attach(assets, to: payload)
        }
        return applyingSegmentNoteDecision(
            gate.outcome,
            to: breakdownByRecordingOverlayRegressions(
                .resolved(
                    payload: payload, source: result.source.rawValue,
                    contentHash: hash, audit: result.audit.map(llmBreakdownAuditPayload(from:))),
                xbrlDir: xbrlDir))
    }
}

public extension BltServerContext {
    /// 再編の移り先を Jev で判定できるか（Decisions キーがあるか）。
    var judgesSegmentReorg: Bool { segmentReorgDecider != nil }

    /// 前年と当年の有報のセグメント注記を根拠に、旧区分ごとの主な移り先（決められなければ理由）と区分の切り方の
    /// 変更を判定する。書類か注記が取れなければ空。
    func judgeSegmentReorg(
        _ question: SegmentReorgQuestion, previousDocID: String, docID: String
    ) async -> SegmentReorgJudgement {
        guard let decider = segmentReorgDecider,
            let previousDir = await downloadAnnualFilingXbrl(docID: previousDocID),
            let currentDir = await downloadAnnualFilingXbrl(docID: docID),
            let previousText = BreakdownExtractor.segmentNoteOverviewText(xbrlDir: previousDir),
            let currentText = BreakdownExtractor.segmentNoteOverviewText(xbrlDir: currentDir)
        else { return SegmentReorgJudgement(verdicts: []) }
        return await SegmentReorgJev.judge(
            question, previousFilingText: previousText, currentFilingText: currentText,
            decider: decider)
    }

    /// 内訳の1軸を、その書類の会社拡張 member の役割（Jev 判定、書類ごとに1回）を載せて解決する。
    func withSegmentMemberRoles(
        docID: String, correctionDocIDs: [String] = [],
        _ body: @Sendable () async -> BreakdownResolveResult
    ) async -> BreakdownResolveResult {
        guard segmentMemberRoleDecider != nil,
              let xbrlDir = await downloadAnnualFilingXbrl(docID: docID, correctionDocIDs: correctionDocIDs)
        else { return await body() }
        guard let roles = await businessSegmentDimensionCache.reconcilingMembers(
            docID: docID, xbrlDir: xbrlDir, decider: segmentMemberRoleDecider)
        else {
            // Jev に届かなかった。調整 member なしの行として確定させず、次回に再試行する。
            return .failed
        }
        return await BreakdownMemberRoles.$extraReconciling.withValue(roles) { await body() }
    }

    /// 内訳取り込み: 書類1件分の employees 軸内訳を解決する（2026-08-01追加）。`NumberOfEmployees` /
    /// `NumberOfGroupEmployees` のセグメント dimension 付き fact のみを対象にした決定論経路
    /// （LLM フォールバックなし）。全社合計は同一 XBRL パスで `BreakdownFinancialsResolver` が
    /// 直接解決する（#9 / #10b）。
    func resolveEmployeesBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let total = BreakdownFinancialsResolver.financialsCanonicalEmployees(xbrlDir: xbrlDir)
        let cached = await businessSegmentDimensionCache.load(docID: docID, xbrlDir: xbrlDir)
        let memberParents = XBRLUtils.operatingSegmentMemberParents(in: xbrlDir)
        var normalized = BreakdownNormalizer.normalizeEmployees(
            facts: cached.facts, total: total, axis: breakdownAxisEmployees,
            labelsByTag: cached.labelsByTag, memberParents: memberParents)
        if normalized == nil {
            // セグメント member の fact が無く、表の合計だけにタグが付く会社（8354）。
            let segmentLabels = Set(cached.facts.compactMap { XBRLUtils.primaryBreakdownMember($0.dimensions) })
                .compactMap { cached.labelsByTag[$0] }.sorted()
            normalized = await EmployeesUntaggedRowFill.fromTotalOnlyTable(
                total: total, xbrlDir: xbrlDir, segmentLabels: segmentLabels,
                decider: employeesTableDecider, docID: docID)
        }
        guard let snapshot = normalized else {
            return .notApplicable(reason: breakdownNotApplicableNotFound)
        }
        // 表の一部の行に fact が付かない会社（純粋持株会社等）は、差額と整数一致する未タグ行だけ補う。
        // 単一セグメントの事業部門表（タグは全社だけ）はアンカーが無いので部門表を別に読む。
        var filled = EmployeesUntaggedRowFill.fill(
            snapshot: snapshot, facts: cached.facts, xbrlDir: xbrlDir)
        filled = EmployeesUntaggedRowFill.fillDepartmentTable(snapshot: filled, xbrlDir: xbrlDir)
        let extracted = ExtractedBreakdown(method: "xbrl_facts", tables: [], facts: cached.facts)
        let hash = breakdownContentHash(extracted: extracted, consolidatedSales: nil)
        return breakdownByRecordingOverlayRegressions(
            .resolved(
                payload: breakdownSnapshotPayload(from: filled), source: breakdownSourceXbrlFacts,
                contentHash: hash, audit: nil),
            xbrlDir: xbrlDir)
    }

    /// 内訳取り込み: 書類1件分の goodwill 軸内訳を解決する（2026-08-12追加）。決定論のみ、LLMなし。
    /// セルは opening / closing / amortization / impairment。会社合計の Instant のれんは
    /// 期末分母のフォールバック（銀行の Goodwill / GoodwillBeforeOffsetting 分離）にだけ使う。
    func resolveGoodwillBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let cached = await businessSegmentDimensionCache.load(docID: docID, xbrlDir: xbrlDir)
        let memberParents = XBRLUtils.operatingSegmentMemberParents(in: xbrlDir)
        let goodwill = BreakdownFinancialsResolver.financialsCanonicalGoodwillItem(xbrlDir: xbrlDir)
        let companyTotal: (value: Double, tag: String)? =
            goodwill.value.flatMap { value in
                guard let tag = goodwill.tag else { return nil }
                return (value, tag)
            }
        let notes = GoodwillNoteFlags.load(from: xbrlDir)
        guard
            let payload = GoodwillNormalizer.normalize(
                facts: cached.facts, labelsByTag: cached.labelsByTag,
                memberParents: memberParents, companyClosingTotal: companyTotal, notes: notes)
        else {
            return .notApplicable(reason: breakdownNotApplicableNotFound)
        }
        let extracted = ExtractedBreakdown(method: "xbrl_facts", tables: [], facts: cached.facts)
        let hash = breakdownPayloadContentHash(payload)
        return breakdownByRecordingOverlayRegressions(
            .resolved(
                payload: payload, source: breakdownSourceXbrlFacts,
                contentHash: hash, audit: nil),
            xbrlDir: xbrlDir)
    }
}

private extension BltServerContext {
    /// 報告セグメント別の決定論指標を共通の XBRL fact 経路で解決する。
    func resolveSegmentMetricBreakdown(docID: String, axis: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let cached = await businessSegmentDimensionCache.load(docID: docID, xbrlDir: xbrlDir)
        let snapshot: BreakdownSnapshot?
        switch axis {
        case breakdownAxisEquityMethodInvestments:
            snapshot = BreakdownNormalizer.normalizeEquityMethodInvestments(
                facts: cached.facts, labelsByTag: cached.labelsByTag)
        default:
            snapshot = nil
        }
        guard let snapshot else {
            return .notApplicable(reason: breakdownNotApplicableNotFound)
        }
        let extracted = ExtractedBreakdown(method: "xbrl_facts", tables: [], facts: cached.facts)
        let hash = breakdownContentHash(extracted: extracted, consolidatedSales: snapshot.denominator)
        return breakdownByRecordingOverlayRegressions(
            .resolved(
                payload: breakdownSnapshotPayload(from: snapshot), source: breakdownSourceXbrlFacts,
                contentHash: hash, audit: nil),
            xbrlDir: xbrlDir)
    }

    /// 設備投資マトリクス。旧 4 軸を 1 軸にまとめる。Jev は Role だけ、円はコード。
    func resolveCapexBreakdownImpl(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs
        ) else { return .failed }
        let cached = await businessSegmentDimensionCache.load(docID: docID, xbrlDir: xbrlDir)
        let memberParents = XBRLUtils.operatingSegmentMemberParents(in: xbrlDir)
        let cePresent = CapexNormalizer.filingHasCurrentTags(
            in: xbrlDir, tags: Xbrl.segmentCapitalExpenditureTags)
        let naaPresent = CapexNormalizer.filingHasCurrentTags(
            in: xbrlDir, tags: Xbrl.segmentNoncurrentAssetAdditionTags)
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let durationFS = fieldSetFromDuration(allTags)
        let flowTags = cePresent
            ? Xbrl.segmentCapitalExpenditureTags : Xbrl.segmentNoncurrentAssetAdditionTags
        let flowItem = resolveItem(durationFS, tags: flowTags)
        let flowTotal: (value: Double, tag: String)? =
            flowItem.current.flatMap { value in
                guard let tag = flowItem.tag, value > 0 else { return nil }
                return (value, tag)
            }
        let overviewItem = BreakdownFinancialsResolver.breakdownCanonicalCapexOverviewItem(
            xbrlDir: xbrlDir)
        let overviewTotal: (value: Double, tag: String)? =
            overviewItem.value.flatMap { value in
                guard let tag = overviewItem.tag, value > 0 else { return nil }
                return (value, tag)
            }
        var overviewHTML: BreakdownSnapshot?
        if case .resolved(let note, _, _) =
            StatementNotesResolver.resolveCapitalExpendituresOverview(xbrlDir: xbrlDir),
            let segments = note.capexSegments
        {
            overviewHTML = BreakdownNormalizer.normalizeCapitalExpendituresOverview(
                segments: segments)
        }
        var assets = BreakdownNormalizer.normalizeSegmentAssets(
            facts: cached.facts, labelsByTag: cached.labelsByTag, memberParents: memberParents)
        assets = BreakdownNormalizer.enrichSegmentAssetsWithDifferenceTable(
            snapshot: assets, xbrlDir: xbrlDir)
        var overviewFacts = BreakdownNormalizer.normalizeCapitalExpendituresOverview(
            facts: cached.facts, labelsByTag: cached.labelsByTag, memberParents: memberParents)
        var overviewRowAudit: SegmentNoteJevAuditPayload?
        if let snapshot = overviewFacts {
            let filled = await CapexOverviewUntaggedRowFill.fill(
                snapshot: snapshot, facts: cached.facts, xbrlDir: xbrlDir,
                decider: capexOverviewRowDecider, docID: docID)
            overviewFacts = filled.snapshot
            overviewRowAudit = filled.audit
        }

        let payload = CapexNormalizer.normalize(
            facts: cached.facts, labelsByTag: cached.labelsByTag, memberParents: memberParents,
            capitalExpendituresPresent: cePresent, noncurrentAssetAdditionsPresent: naaPresent,
            overviewHTML: overviewHTML, overviewCompanyTotal: overviewTotal,
            flowCompanyTotal: flowTotal, prebuiltAssets: assets,
            prebuiltOverviewFacts: overviewFacts)

        let filled = await fillCapexProse(
            payload: payload, xbrlDir: xbrlDir, docID: docID)
        switch filled {
        case .failed:
            return .failed
        case .notFound:
            return .notApplicable(reason: breakdownNotApplicableNotFound)
        case .resolved(let result):
            var extracted = ExtractedBreakdown(
                method: result.source, tables: [], facts: cached.facts)
            if let html = SegmentAssetsDifferenceTable.differenceTextBlockHtml(in: xbrlDir) {
                extracted.tables = [
                    BreakdownTable(
                        heading: SegmentAssetsDifferenceTable.textBlockTag, markdown: html,
                        period: "当期", unitCaption: nil),
                ]
            }
            let hash = breakdownContentHash(
                extracted: extracted, consolidatedSales: result.payload.segmentAssets?.denominator
                    ?? result.payload.flow?.denominator
                    ?? result.payload.capitalExpendituresOverview?.denominator)
            return breakdownByRecordingOverlayRegressions(
                .resolved(
                    payload: result.payload, source: result.source, contentHash: hash,
                    audit: result.audit ?? overviewRowAudit.map { .segmentNoteJev($0) }),
                xbrlDir: xbrlDir)
        }
    }

    /// 本文総額と remainder / exclusion。タグが無い書類で応答が無いときは行を作らず failed。
    /// 決定論のマトリクスがあるときは、Overview 本文の応答無しで既存セルを捨てない。
    internal func fillCapexProse(
        payload: BreakdownSnapshotPayload?, xbrlDir: URL, docID: String
    ) async -> CapexProseFillResult {
        if var payload {
            let filled = await fillCapexTaggedShortfalls(
                payload: payload, xbrlDir: xbrlDir, docID: docID)
            payload = filled.payload
            if payload.capitalExpendituresOverview == nil,
                let decider = capexProseDecider,
                let text = CapexProseTotalDecision.overviewPlainText(in: xbrlDir)
            {
                switch await CapexProseTotalDecision.decide(
                    plainText: text, docID: docID, decider: decider)
                {
                case .applied(let total):
                    payload = CapexProseTotalDecision.applyCompanyTotal(to: payload, total: total)
                    let audit = filled.audit ?? .segmentNoteJev(total.audit)
                    return .resolved((payload, payload.sourceKind, audit))
                case .unavailable:
                    // Jev が不達のまま概要なしの行を確定すると、現行版の決定論の行として以後 skip され、
                    // 本文の総額が入らない。確定せず再試行する(既存の行は変えない)。
                    return .failed
                case .notApplied:
                    break
                }
            }
            return .resolved((payload, payload.sourceKind, filled.audit))
        }
        guard let decider = capexProseDecider else { return .notFound }
        guard let text = CapexProseTotalDecision.overviewPlainText(in: xbrlDir) else { return .notFound }
        switch await CapexProseTotalDecision.decide(plainText: text, docID: docID, decider: decider)
        {
        case .applied(let total):
            let snapshot = CapexProseTotalDecision.snapshotFromCompanyTotal(total)
            return .resolved((snapshot, breakdownSourceCapexProse, .segmentNoteJev(total.audit)))
        case .notApplied:
            return .notFound
        case .unavailable:
            return .failed
        }
    }

    func fillCapexTaggedShortfalls(
        payload: BreakdownSnapshotPayload, xbrlDir: URL, docID: String
    ) async -> (payload: BreakdownSnapshotPayload, audit: LLMBreakdownAuditPayload?) {
        guard let decider = capexProseDecider,
            let text = CapexProseTotalDecision.overviewPlainText(in: xbrlDir)
        else { return (payload, nil) }
        var current = payload
        var audit: LLMBreakdownAuditPayload?
        for cell in [CapexProseCell.segmentAssets, .flow, .overview] {
            let remainder = await CapexProseTotalDecision.fillShortfall(
                payload: current, cell: cell, plainText: text, docID: docID, decider: decider)
            if remainder.audit != nil {
                current = remainder.payload
                audit = remainder.audit.map { .segmentNoteJev($0) }
                continue
            }
            let excluded = await CapexProseTotalDecision.fillExclusion(
                payload: current, cell: cell, plainText: text, docID: docID, decider: decider)
            if excluded.audit != nil {
                current = excluded.payload
                audit = excluded.audit.map { .segmentNoteJev($0) }
            }
        }
        return (current, audit)
    }
}

private extension BltServerContext {
    /// 有利子負債の内訳（axis=`interest_bearing_debt`）を解決する。
    /// Jev の応答無し（`.unavailable`）は行を作らず `.failed`（再試行する）。
    func resolveInterestBearingDebtBreakdownImpl(
        docID: String, correctionDocIDs: [String] = []
    ) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs)
        else { return .failed }
        // 銀行判定に EDINET 提出者業種を渡す（financials の IBD と同じ判定にする）。
        // 内訳取り込みは docID だけなので、DEI の EDINET コードから master を引く。
        let edinetIndustry = await edinetIndustry(xbrlDir: xbrlDir)
        let inputs = InterestBearingDebtBreakdown.inputs(xbrlDir: xbrlDir, edinetIndustry: edinetIndustry)
        switch await InterestBearingDebtBreakdown.resolve(
            inputs: inputs, decider: interestBearingDebtDecider, docID: docID)
        {
        case .resolved(let payload, let audit):
            return breakdownByRecordingOverlayRegressions(
                .resolved(
                    payload: payload, source: breakdownSourceXbrlFacts,
                    contentHash: ibdBreakdownContentHash(payload: payload),
                    audit: .segmentNoteJev(audit)),
                xbrlDir: xbrlDir)
        case .notApplicable(let reason):
            return .notApplicable(reason: reason)
        case .unavailable:
            return .failed
        }
    }
}

extension BltServerContext {
    func resolveFixedAssetsBreakdownImpl(
        docID: String, correctionDocIDs: [String]
    ) async -> BreakdownResolveResult {
        guard let xbrlDir = await downloadAnnualFilingXbrl(
            docID: docID, correctionDocIDs: correctionDocIDs)
        else { return .failed }
        guard let payload = FixedAssetsBreakdown.resolve(xbrlDir: xbrlDir) else {
            return .notApplicable(reason: breakdownNotApplicableNotFound)
        }
        return breakdownByRecordingOverlayRegressions(
            .resolved(
                payload: payload, source: breakdownSourceXbrlFacts,
                contentHash: breakdownPayloadContentHash(payload), audit: nil),
            xbrlDir: xbrlDir)
    }
}

enum CapexProseFillResult {
    case resolved((payload: BreakdownSnapshotPayload, source: String, audit: LLMBreakdownAuditPayload?))
    case failed
    case notFound
}

public extension BltServerContext {
    /// 報告セグメント別の持分法会計処理される投資を解決する。
    func resolveEquityMethodInvestmentsBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        await resolveSegmentMetricBreakdown(
            docID: docID, axis: breakdownAxisEquityMethodInvestments, correctionDocIDs: correctionDocIDs)
    }

    /// 設備投資マトリクス（axis=`capex`）を解決する。
    func resolveCapexBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        await resolveCapexBreakdownImpl(docID: docID, correctionDocIDs: correctionDocIDs)
    }

    /// 有利子負債の内訳（axis=`interest_bearing_debt`）を解決する。
    /// XBRL の DEI EDINET コード（`EDINETCodeDEI`）に対応する master の提出者業種。無ければ nil。
    func edinetIndustry(xbrlDir: URL) async -> String? {
        guard let edinetCode = XBRLUtils.extractTextblockHtml(in: xbrlDir, textblockTag: Xbrl.edinetCodeDEITag)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !edinetCode.isEmpty
        else { return nil }
        return await masterDataManager.industry(forEdinetCode: edinetCode)
    }

    func resolveInterestBearingDebtBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        await resolveInterestBearingDebtBreakdownImpl(
            docID: docID, correctionDocIDs: correctionDocIDs)
    }

    /// 固定資産の種類別（IFRS は連結の注記、日本基準は連結 BS。`FixedAssetsBreakdown`）。
    func resolveFixedAssetsBreakdown(docID: String, correctionDocIDs: [String] = []) async -> BreakdownResolveResult {
        await resolveFixedAssetsBreakdownImpl(docID: docID, correctionDocIDs: correctionDocIDs)
    }
}

/// 内部型 BreakdownSnapshot を公開格納用 BreakdownSnapshotPayload へ写経する。

private func breakdownSnapshotPayload(from s: BreakdownSnapshot) -> BreakdownSnapshotPayload {
    BreakdownSnapshotPayload(
        axis: s.axis, denominator: s.denominator, denominatorTag: s.denominatorTag,
        rows: s.rows.map {
            var row = BreakdownRowPayload(
                labelRaw: $0.labelRaw, label: $0.label ?? $0.labelRaw, amount: $0.amount,
                profit: $0.profit, rowKind: $0.rowKind, description: $0.description,
                categoryGroup: $0.categoryGroup, category: $0.category,
                segmentBasis: $0.segmentBasis, disclosureBasis: $0.disclosureBasis)
            if let profit = $0.profit {
                row.profitCell = BreakdownMetricCellPayload(
                    value: profit, basis: s.sourceKind, source: "profit", decimals: $0.decimals)
            }
            return row
        },
        sourceKind: s.sourceKind, needsReview: s.needsReview, warnings: s.warnings,
        sameAs: s.sameAs, disclosureBasis: s.disclosureBasis, employeesJoin: s.employeesJoin)
}

/// LLM が空行・取り違え表で NR にしたときだけ第二パス対象。xbrl_facts（8316 の距離など）は見ない。
private func shouldReviewLLMNeedsReview(
    _ snapshot: BreakdownSnapshot, source: BusinessBreakdownSource
) -> Bool {
    guard source == .segmentInfoLLM || source == .revenueRecognitionLLM else { return false }
    guard snapshot.needsReview else { return false }
    if !BusinessBreakdownResolver.hasUsableSegmentRows(snapshot) { return true }
    let wrongTable = [
        SegmentInfoPublishGuards.warningGeographyWhileProductExists,
        SegmentInfoPublishGuards.warningPriorPeriodColumn,
        SegmentInfoPublishGuards.warningMetricRowLabels,
        SegmentInfoPublishGuards.warningNumericOrCodeLabels,
    ]
    return snapshot.warnings.contains(where: { wrongTable.contains($0) })
}

extension BltServerContext {
    fileprivate func classifySegmentNotePattern(
        axis: SegmentNotePatternAxis, docID: String, xbrlDir: URL, reportable: ExtractedBreakdown
    ) async -> SegmentNotePatternOutcome {
        let members = SegmentBreakdownResolver.currentSegmentMembers(in: reportable.facts)
        let dedicated = BreakdownExtractor.dedicatedSingleSegmentDisclosureTexts(xbrlDir: xbrlDir)
        let hasDedicated = dedicated.currentYear != nil
            || (members.count <= 1 && dedicated.any != nil)
        let prose: [String]
        if axis == .geography {
            // 製品及びサービス・主要な顧客の見出しの下だけにある文は、地域の省略文として Jev に渡さない。
            let nonGeography = BreakdownExtractor.sentencesOnlyUnderNonGeographyHeadings(
                BreakdownExtractor.segmentNoteHeadedSentences(xbrlDir: xbrlDir))
            prose = BreakdownExtractor.geographyDisclosureSentences(
                from: BreakdownExtractor.segmentNotePatternProse(xbrlDir: xbrlDir)
            ).filter { !nonGeography.contains($0) }
        } else {
            prose = BreakdownExtractor.segmentNotePatternProse(xbrlDir: xbrlDir)
        }
        // 報告セグメント以外の事業を「重要性が乏しい」として省略している書類は、開示された 1 つだけを返す。
        if axis == .segment, members.isEmpty,
            let statement = BreakdownExtractor.otherSegmentsOmittedStatement(
                in: BreakdownExtractor.segmentNoteSentences(xbrlDir: xbrlDir))
        {
            return .deterministic(.singleSegment, evidence: statement)
        }
        // 報告セグメントの member が無く、注記の地の文が単一セグメントと言っていれば Jev を待たない。
        if axis == .segment, members.isEmpty, !hasDedicated,
            let statement = BreakdownExtractor.singleSegmentStatement(
                in: BreakdownExtractor.segmentNoteSentences(xbrlDir: xbrlDir))
        {
            return .deterministic(.singleSegment, evidence: statement)
        }
        // 地域ごとの情報（売上）がセグメント情報への参照だけの書類は、決定論で same_as にする。
        if axis == .geography,
            let statement = BreakdownExtractor.geographySameAsSegmentStatement(
                headed: BreakdownExtractor.segmentNoteHeadedSentences(xbrlDir: xbrlDir))
        {
            return .deterministic(.omittedSameAsSegment, evidence: statement)
        }
        return await SegmentNotePatternClassifier.classify(
            axis: axis,
            signals: SegmentNotePatternSignals(
                reportableMemberCount: members.count,
                hasDedicatedSingleSegmentTag: hasDedicated,
                hasReportableSegmentTable: !reportable.tables.isEmpty
                    && reportable.tables.contains { !BreakdownExtractor.isProductServiceTable($0) },
                hasRelatedInfoTable: false,
                reportableMembersAreGeographic: BreakdownNormalizer.allMembersAreGeography(members),
                prose: prose
            ),
            docID: docID,
            decider: segmentNoteDecider as? any SegmentNotePatternDeciding
        )
    }

    fileprivate func employeeJoinLabels(
        docID: String, xbrlDir: URL, labelsByTag: [String: String]
    ) async -> Set<String> {
        let total = BreakdownFinancialsResolver.financialsCanonicalEmployees(xbrlDir: xbrlDir)
        let cached = await businessSegmentDimensionCache.load(docID: docID, xbrlDir: xbrlDir)
        let memberParents = XBRLUtils.operatingSegmentMemberParents(in: xbrlDir)
        let snapshot = BreakdownNormalizer.normalizeEmployees(
            facts: cached.facts, total: total, axis: breakdownAxisEmployees,
            labelsByTag: labelsByTag.isEmpty ? cached.labelsByTag : labelsByTag,
            memberParents: memberParents)
        return Set(
            (snapshot?.rows ?? []).filter { $0.rowKind == "segment" }
                .compactMap { $0.label ?? $0.labelRaw }
        )
    }

    fileprivate func relatedInfoSameAsResult(
        axis: SegmentNotePatternAxis, docID: String, xbrlDir: URL
    ) async -> BreakdownResolveResult? {
        let reportable = BreakdownExtractor.extractReportableSegmentInfo(xbrlDir: xbrlDir)
        let pattern = await classifySegmentNotePattern(
            axis: axis, docID: docID, xbrlDir: xbrlDir, reportable: reportable)
        guard pattern.classification == .omittedSameAsSegment else { return nil }
        let snapshot = SegmentBreakdownResolver.sameAsSnapshot(axis: axis.wire)
        let hash = breakdownContentHash(extracted: reportable, consolidatedSales: nil)
        return attachingPattern(
            pattern,
            to: .resolved(
                payload: breakdownSnapshotPayload(from: snapshot),
                source: breakdownSourceSameAs, contentHash: hash, audit: nil))
    }
}

private func attachingPattern(
    _ pattern: SegmentNotePatternOutcome, to result: BreakdownResolveResult
) -> BreakdownResolveResult {
    guard let jev = pattern.audit else {
        if pattern.needsReview {
            switch result {
            case .resolved(var payload, let source, let contentHash, let audit):
                payload.needsReview = true
                return .resolved(
                    payload: payload, source: source, contentHash: contentHash, audit: audit)
            default:
                return result
            }
        }
        return result
    }
    switch result {
    case .resolved(var payload, let source, let contentHash, let audit):
        if pattern.needsReview { payload.needsReview = true }
        let merged = (audit ?? .segmentNoteJev(jev)).replacingJev(jev)
        return .resolved(payload: payload, source: source, contentHash: contentHash, audit: merged)
    case .notApplicable(let reason, let audit):
        let merged = (audit ?? .segmentNoteJev(jev)).replacingJev(jev)
        return .notApplicable(reason: reason, audit: merged)
    case .failed:
        return result
    }
}

/// 相談した Jev 判断を結果へ載せる。適用しなかったときは needs_review を立て、決定論の中身は変えない。
private func applyingSegmentNoteDecision(
    _ outcome: SegmentNoteDecisionOutcome, to result: BreakdownResolveResult
) -> BreakdownResolveResult {
    guard let jev = outcome.audit else { return result }
    switch result {
    case .resolved(var payload, let source, let contentHash, let audit):
        if outcome.needsReview { payload.needsReview = true }
        let merged = (audit ?? .segmentNoteJev(jev)).replacingJev(jev)
        return .resolved(payload: payload, source: source, contentHash: contentHash, audit: merged)
    case .notApplicable(let reason, let audit):
        let merged = (audit ?? .segmentNoteJev(jev)).replacingJev(jev)
        return .notApplicable(reason: reason, audit: merged)
    case .failed:
        return result
    }
}

/// 内部型 LLMBreakdownAudit を公開格納用 LLMBreakdownAuditPayload へ写経する。
private func llmBreakdownAuditPayload(from a: LLMBreakdownAudit) -> LLMBreakdownAuditPayload {
    LLMBreakdownAuditPayload(
        sourceTableIndex: a.sourceTableIndex, periodColumn: a.periodColumn, unit: a.unit,
        profitDisclosed: a.profitDisclosed, notes: a.notes, jev: a.jev, columnJev: a.columnJev)
}

/// 生入力（ExtractedBreakdown + 採用前の consolidatedSales）のみのハッシュ。プロンプト/モデル/
/// スキーマは含めない（含めるとプロンプト微修正のたびに正しい行まで再計算対象になる。
/// docs/breakdown.md）。ExtractedBreakdown は Codable ではないため
/// 既存の ExtractedBreakdownPayload 写経を経由する。CryptoKit は Linux（Fly.io 配信）で使えないため、
/// 非暗号学的だが決定的な FNV-1a を使う（目的は変更検知であり耐改ざん性は不要）。
/// business / geography いずれの抽出結果にも使う（軸ごとに入力が異なるためハッシュも分かれる）。
private func breakdownContentHash(
    extracted: ExtractedBreakdown, consolidatedSales: Double?
) -> String {
    // Codable キー名 `segments` は business 既存行の content_hash 互換のため残す
    // （geography 入力でも同フィールドへ載せる。スキップ判定には未使用）。
    struct HashInput: Codable {
        let segments: ExtractedBreakdownPayload
        let consolidatedSales: Double?
    }
    let input = HashInput(
        segments: extractedBreakdownPayload(from: extracted), consolidatedSales: consolidatedSales)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(input) else { return "" }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in data {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(format: "%016llx", hash)
}

/// interest_bearing_debt の content_hash。行（label_raw/source/source_tag/セル値/maturity_class）と
/// 分母の安定文字列を `breakdownContentHash` と同じ FNV-1a で潰す。
/// 格納ペイロード全体の FNV-1a（キー順固定）。行と分母だけで決まる軸に使う。
private func breakdownPayloadContentHash(_ payload: BreakdownSnapshotPayload) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(payload) else { return "" }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in data {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(format: "%016llx", hash)
}

private func ibdBreakdownContentHash(payload: BreakdownSnapshotPayload) -> String {
    struct HashInput: Codable {
        struct Row: Codable {
            let labelRaw: String
            let source: String?
            let opening: Double?
            let closing: Double?
            let maturityClass: String?
            let sourceTag: String?
            let inTotal: Bool?
            let excludedReason: String?
            let pairedRowIndex: Int?
            let categoryGroup: String?
            let category: String?
        }
        let denominator: Double
        let rows: [Row]
    }
    let input = HashInput(
        denominator: payload.denominator,
        rows: payload.rows.map {
            HashInput.Row(
                labelRaw: $0.labelRaw, source: $0.debtSource, opening: $0.opening,
                closing: $0.closing, maturityClass: $0.maturityClass,
                sourceTag: $0.sourceTag, inTotal: $0.inTotal, excludedReason: $0.excludedReason,
                pairedRowIndex: $0.pairedRowIndex,
                categoryGroup: $0.categoryGroup, category: $0.category)
        })
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(input) else { return "" }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in data {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(format: "%016llx", hash)
}

/// 内部型 ExtractedBreakdown を公開格納用 ExtractedBreakdownPayload へ写経する。
private func extractedBreakdownPayload(from r: ExtractedBreakdown) -> ExtractedBreakdownPayload {
    ExtractedBreakdownPayload(
        method: r.method,
        tables: r.tables.map {
            // unitCaption は LLM prompt 専用。hash / 公開 payload の形は変えない。
            BreakdownTablePayload(heading: $0.heading, markdown: $0.markdown, period: $0.period)
        },
        facts: r.facts.map {
            BreakdownFactPayload(
                tag: $0.tag, contextRef: $0.contextRef, dimensions: $0.dimensions,
                value: $0.value, label: $0.label, unitRef: $0.unitRef, decimals: $0.decimals)
        })
}

// MARK: - 書類同期

public extension BltServerContext {
    /// 書類同期用に、指定期間（YYYY-MM-DD）の EDINET 書類を正規化済みレコードで返す。
    /// seed 種別（Api.documentSyncDocTypes）に絞り、外国法人・組合を除き、docID で重複排除する。
    /// 取得失敗日は `failedDates` に含め、高水位を進めない判定に使う。
    func fetchDocumentsForSync(from: String, to: String) async -> DocumentFetchResult {
        guard let start = parseDateString(from), let end = parseDateString(to), start <= end else {
            return DocumentFetchResult(records: [], failedDates: [])
        }
        let byDate = await edinetClient.getDocumentsForDateRange(start: start, end: end)
        let failedDates = byDate.compactMap { date, docs -> String? in
            docs == nil ? date : nil
        }
        let allDocs = byDate.values.compactMap { $0 }.flatMap { $0 }
        let excludedCodes = await masterDataManager.foreignFilerCodes()
        let listedSecByEdinet = await masterDataManager.listedSecCodeByEdinetCode()
        return DocumentFetchResult(
            records: mapEdinetDocumentRecords(
                allDocs, excludedCodes: excludedCodes,
                listedSecCodeByEdinetCode: listedSecByEdinet),
            failedDates: failedDates
        )
    }
}

/// EDINET の動的 JSON（[String: Any]）配列を正規化済みレコードへ写す。
/// seed 種別フィルタ・外国法人・組合除外・docID 重複排除・日付正規化を行う純粋関数
/// （ネットワーク非依存・テスト対象）。`excludedCodes` は
/// `MasterDataManager.foreignFilerCodes()`（4 桁）を渡す。
/// API / キャッシュが `secCode` を欠くときは `listedSecCodeByEdinetCode` で補う。
/// 非空の EDINET `secCode` は上書きしない。
func mapEdinetDocumentRecords(
    _ docs: [[String: Any]], excludedCodes: Set<String> = [],
    listedSecCodeByEdinetCode: [String: String] = [:]
) -> [EdinetDocumentRecord] {
    var seen = Set<String>()
    var records: [EdinetDocumentRecord] = []
    for doc in docs {
        guard let docID = doc["docID"] as? String, !docID.isEmpty else { continue }
        guard let docType = doc["docTypeCode"] as? String,
              Api.documentSyncDocTypes.contains(docType) else { continue }
        // 府令 030（特定有価証券＝投信・信託受益証券等）は読み取り側が使わないので格納しない。
        // 府令が欠けた書類は識別できないため残す（読み取り側の 010 絞り込みで落ちる）。
        if let ordinance = nonEmptyString(doc["ordinanceCode"]),
            !Api.isCompanyDisclosureOrdinance(ordinance)
        {
            continue
        }
        guard seen.insert(docID).inserted else { continue }
        let edinetCode = nonEmptyString(doc["edinetCode"]) ?? ""
        let apiSecCode = nonEmptyString(doc["secCode"])
        let secCode = apiSecCode ?? listedSecCodeByEdinetCode[edinetCode]
        guard shouldStoreEdinetDocumentForSync(secCode: secCode, excludedCodes: excludedCodes)
        else { continue }
        records.append(EdinetDocumentRecord(
            docID: docID,
            edinetCode: edinetCode,
            secCode: secCode,
            filerName: nonEmptyString(doc["filerName"]) ?? "",
            docTypeCode: docType,
            ordinanceCode: nonEmptyString(doc["ordinanceCode"]),
            formCode: nonEmptyString(doc["formCode"]),
            periodStart: normalizeDateFormat(doc["periodStart"] as? String),
            periodEnd: normalizeDateFormat(doc["periodEnd"] as? String),
            submitDateTime: nonEmptyString(doc["submitDateTime"]) ?? "",
            docDescription: nonEmptyString(doc["docDescription"]),
            parentDocID: nonEmptyString(doc["parentDocID"])
        ))
    }
    return records
}

/// 書類同期で `edinet_documents` に載せるか。`excludedCodes` は外国法人・組合の 4 桁コード。
/// secCode が上場形式（5 桁・末尾 0）で除外集合に入るときだけ落とす。識別できない書類は残す。
public func shouldStoreEdinetDocumentForSync(
    secCode: String?, excludedCodes: Set<String>
) -> Bool {
    guard let code = listedTickerCode(fromSecCode: secCode) else { return true }
    return !excludedCodes.contains(code)
}

/// Any? を String? に落とし、空文字・空白のみは nil 扱いにする。
private func nonEmptyString(_ value: Any?) -> String? {
    guard let s = value as? String else { return nil }
    let trimmed = s.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
}

// MARK: - filings 応答の組み立て（ライブ／DB read 共通）

/// 書類同期 DB レコードから filings の配列を組み立てる純粋関数（ネットワーク・DB 非依存・テスト対象）。
/// 提出日時降順 → docID 重複排除 → 直近 maxYears 年度窓 → 最大 50 件。
/// 年度窓は最新書類の期末年を起点に maxYears 年ぶんを残す（ライブ探索の analysisYears に対応）。
///
/// 簡易セマンティクス（ライブ探索との意図的な差分・確定事項）:
/// 各書類の `fy_end` は自身の period_end をそのまま使う（自己完結ビュー）。主要 doc type の
/// 有報(120)・半期報告書(160) は period_end が通期期末のためライブ経路と完全一致する。
/// 一方、旧四半期(140) は period_end が 2Q 末。訂正(130) の `parent_doc_id` は ingest の
/// XBRL 選定用で、filings の `fy_end` は引き続き各行の period_end（空なら空）を返す。
/// ライブ経路の「親 FY 末への正規化」は filings 公開形では再現しない。
func filingsList(from records: [EdinetDocumentRecord], maxYears: Int) -> [[String: Any]] {
    let sorted = records.sorted { $0.submitDateTime > $1.submitDateTime }
    let cutoffYear = sorted.compactMap { extractYearMonth($0.periodEnd ?? "").0 }.max()
        .map { $0 - maxYears + 1 }

    var seen = Set<String>()
    var filings: [[String: Any]] = []
    for rec in sorted {
        guard !rec.docID.isEmpty, seen.insert(rec.docID).inserted else { continue }
        if let cutoff = cutoffYear, let y = extractYearMonth(rec.periodEnd ?? "").0, y < cutoff {
            continue
        }
        filings.append(filingDict(
            docID: rec.docID,
            docType: rec.docTypeCode ?? "",
            rawFyEnd: rec.periodEnd ?? "",
            submitAt: rec.submitDateTime,
            docDescription: rec.docDescription ?? ""))
        if filings.count >= Api.filingsMaxDocuments { break }
    }
    return filings
}

/// filings 応答の 1 件分（公開スキーマ）。ライブ経路と DB read 経路でマッピングを共有しドリフトを防ぐ。
/// fy_end は期末日（YYYY-MM-DD）の先頭 7 文字（YYYY-MM）。`.agents/rules/data-handling.md` で許容された prefix(7)。
func filingDict(
    docID: String, docType: String, rawFyEnd: String, submitAt: String, docDescription: String
) -> [String: Any] {
    let fyEnd = rawFyEnd.count >= 7 ? String(rawFyEnd.prefix(7)) : rawFyEnd
    return [
        "doc_id": docID,
        "doc_type": docType,
        "doc_type_label": docTypeLabel(docType) ?? docDescription,
        "fy_end": fyEnd,
        "submitted_at": submitAt,
    ]
}

/// EDINET 書類種別コード → 表示ラベル。未知コードは nil（呼び出し側が docDescription へフォールバック）。
func docTypeLabel(_ code: String) -> String? {
    switch code {
    case "120": return "有価証券報告書"
    case "130": return "訂正有価証券報告書"
    case "140": return "四半期報告書"
    case "150": return "訂正四半期報告書"
    case "160": return "半期報告書"
    case "170": return "訂正半期報告書"
    default: return nil
    }
}

// MARK: - Helpers

private extension BltServerContext {
    /// 企業検索結果の公開 JSON。
    func companyJSON(_ s: StockSearchResult) -> [String: Any] {
        ["code": s.code, "name": s.name, "sector": s.sector, "market": s.market, "location": s.location]
    }
}
