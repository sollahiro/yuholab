// 財務諸表注記取り込み: 財務諸表注記（Statement Notes）の格納用 Codable 契約。
// docs/statement.md · plan（財務諸表注記取り込み実装計画）参照。
//
// company_breakdowns（内訳取り込み）と同型の設計: note_type ごとに1行（"\(docID)#\(noteType)" 合成キー）、
// 決定論経路は cache_version 世代でゲート、LLM 経由は needs_review + content_hash でのみ再計算する。
// company_statements（Statement取り込み 本体）とは別テーブル（バージョニング独立。
// 提供面は docs/statement.md）。
//
// 現状の公開 note_type は決定論経路（xbrl_facts）のみ。LLM経由は未使用。
//
// Foundation のみ依存（NIO/Vapor 非依存）。

import Foundation

/// company_statement_notes.note_type の公開定数（BltServerCore / REST / MCP / ingest で共用）。
/// v1 時点は全 note_type が決定論経路（xbrl_facts）。
public let statementNoteTypePerShareInformation = "per_share_information"
public let statementNoteTypeIssuedSharesAndCapital = "issued_shares_and_capital"
/// 借入金等明細。公開面からは廃止（`retiredStatementNoteTypes`）。
/// パーサ `BorrowingsSchedule` は IBD 軸が使う。
public let statementNoteTypeBorrowingsSchedule = "borrowings_schedule"
/// 有形固定資産・のれん及び無形資産の種類別明細。公開面からは廃止（`retiredStatementNoteTypes`）。
/// 後継の breakdown 軸 `fixed_assets` も廃止した。
public let statementNoteTypePropertyPlantEquipmentSchedule = "property_plant_equipment_schedule"
public let statementNoteTypeGoodwillAndIntangibles = "goodwill_and_intangibles"
/// リース負債（連結）。IFRS リース注記 TextBlock（`IFRSLease`）から決定論で抽出する。
/// 公開面からは廃止（`retiredStatementNoteTypes`）。パーサと IBD ゲートは残す。
/// 使用権資産の増減表は対象外。
public let statementNoteTypeLeaseLiabilities = "lease_liabilities"
/// 販売費及び一般管理費の主要な費目内訳（連結損益計算書関係注記）。決定論（構造化 `*SGA` /
/// IFRS 販管費注記タグ）。発生支出の `research_and_development` breakdown とは別物。
/// US-GAAP は `us_gaap_unsupported`。銀行など連結に費目タグが無い場合は `not_found`
/// （個別注記のみの開示は拾わない）。
/// **未公開・未配線**: `allStatementNoteTypes` / ingest / job-03 / ApiSkills に載せない。
/// resolver・cache_version・smoke/golden は実装済み。公開時に一覧へ戻す（進捗はオーナー管理のトラッカー Sheet。`docs/process/tracker-placement.md`）。
public let statementNoteTypeSgaExpenseBreakdown = "sga_expense_breakdown"

/// ingest / `--note-types` バリデーション用の公開 note_type 一覧（ingest の走査順）。
/// `sga_expense_breakdown` は未公開のため含めない。
/// `borrowings_schedule` / `lease_liabilities` / `property_plant_equipment_schedule` /
/// `goodwill_and_intangibles` は公開面から廃止（`retiredStatementNoteTypes`）。
public let allStatementNoteTypes: [String] = [
    statementNoteTypePerShareInformation,
    statementNoteTypeIssuedSharesAndCapital,
]

/// 旧公開 note_type。REST / MCP / skills は 404（`.absent`、retired breakdown 軸と同型）。
/// `--note-types` / ingest は未知。パーサ（`BorrowingsSchedule` / `IFRSLease`）と
/// `StatementNotesResolver.resolveLeaseLiabilities` の IBD ゲートは残す。
/// 有形固定資産・のれん及び無形資産の種類別は公開しない（引き継いだ breakdown 軸 `fixed_assets` も廃止した）。
public let retiredStatementNoteTypes = [
    statementNoteTypeBorrowingsSchedule,
    statementNoteTypeLeaseLiabilities,
    statementNoteTypePropertyPlantEquipmentSchedule,
    statementNoteTypeGoodwillAndIntangibles,
]

/// 既知の note_type かどうか（`allStatementNoteTypes` と一致）。
public func isKnownStatementNoteType(_ noteType: String) -> Bool {
    allStatementNoteTypes.contains(noteType)
}

/// note_type ごとの現行 cache_version（決定論経路のみが対象。`isVersionGatedStatementNoteType` 参照）。
/// blueTickerVersion とは独立し、当該 note_type の抽出ロジック変更時のみバンプする
/// （`.agents/rules/versioning.md` の cache_version 運用と同型）。
/// v2: EPS 抽出。v3（2026-08-19）: IFRS の `JPYPerShares` BPS を日本基準
/// `NetAssetsPerShare` より優先（IFRS 移行年度の比較表残存、スズキ S100W4MT）。
public let perShareInformationNoteCacheVersion = "notes-eps-v3"
public let issuedSharesAndCapitalNoteCacheVersion = "notes-issued-shares-and-capital-v1"
/// v2（2026-08-05）: 抽出ロジック・payload構造を大幅改修（IFRS/J-GAAP多数のフォールバック経路追加、
/// J-GAAP附属明細表のスケール判定・インデント処理バグ修正、日経225全224銘柄の実データレビュー完了）。
/// v3（2026-08-12）: US-GAAP 連結を巨大注記 HTML（注記9の社債・借入金／長期債務表）から抽出。
public let borrowingsScheduleNoteCacheVersion = "notes-borrowings-schedule-v3"
/// v2（2026-08-16）: `available_via_statement` を会計基準一括ではなく BS 区分タグ当期値あり判定に変更
/// （`lease_liabilities` と同型。区分タグ無し J-GAAP は `not_found`）。
public let propertyPlantEquipmentScheduleNoteCacheVersion = "notes-ppe-schedule-v2"
public let goodwillAndIntangiblesNoteCacheVersion = "notes-goodwill-v1"
/// v2（2026-08-12）: スズキ・クボタ型 TextBlock の満期バケット（割引前契約CF）を表単位で追加。
/// v3（2026-08-12）: BS 構造化タグ経路を廃止（`statement` と同一値のため `available_via_statement`）。
/// v4（2026-08-12）: クボタ型「割引前のリース負債総額」/ スズキ型「契約上のキャッシュ・フロー」を追加。
/// v5（2026-08-12）: クボタ型「控除：利息相当額」を追加。
/// v6（2026-08-16）: 借入金等明細表にリース債務があるとき `available_via_notes`。US-GAAP は
/// `us_gaap_unsupported`（statement の構造化タグ判定不可のため一括 `available_via_statement` を廃止）。
/// v7（2026-08-16）: `available_via_notes` を HTML「リース」部分一致から区分行ラベル
/// （`BorrowingsSchedule.hasLeaseDebtRowLabel`）判定へ変更。
public let leaseLiabilitiesNoteCacheVersion = "notes-lease-liabilities-v7"
/// v1（2026-08-27）: 連結の販管費費目（`*SGA` / IFRS 販管・一般管理費注記タグ）。
/// 発生支出タグは除外。US-GAAP 非対応。
/// v2（2026-08-27）: 日本語ラベル（タクソノミ優先、無ければ注記 HTML 行ラベル）。
/// v3（2026-08-27）: セグメント情報の `AmortizationOfGoodwillSGA`（のれんの償却額）を除外。
public let sgaExpenseBreakdownNoteCacheVersion = "notes-sga-expense-breakdown-v3"

/// note_type に対応する現行 cache_version 文字列。未知の note_type は空文字（安全側で非 servable 扱い）。
public func statementNoteCacheVersion(forType noteType: String) -> String {
    switch noteType {
    case statementNoteTypePerShareInformation: return perShareInformationNoteCacheVersion
    case statementNoteTypeIssuedSharesAndCapital: return issuedSharesAndCapitalNoteCacheVersion
    case statementNoteTypeBorrowingsSchedule: return borrowingsScheduleNoteCacheVersion
    case statementNoteTypePropertyPlantEquipmentSchedule: return propertyPlantEquipmentScheduleNoteCacheVersion
    case statementNoteTypeGoodwillAndIntangibles: return goodwillAndIntangiblesNoteCacheVersion
    case statementNoteTypeLeaseLiabilities: return leaseLiabilitiesNoteCacheVersion
    case statementNoteTypeSgaExpenseBreakdown: return sgaExpenseBreakdownNoteCacheVersion
    default: return ""
    }
}

/// note_type ごとの read 床（`statementMinServableVersion` と同型、noteType 別に明示指定）。
/// v1 導入時点はすべて 1。
public func statementNoteMinServableVersion(forType noteType: String) -> Int { 1 }

/// `notes-xxx-vN` から世代番号 N を取り出す。プレフィックスは `statementNoteCacheVersion` の
/// 現行値と一致させる必要はなく、末尾の `-vN` だけを見る（note_type ごとに接頭辞が異なるため）。
/// パース不能なら nil（非 servable 扱い）。
public func statementNoteCacheVersionNumber(_ version: String) -> Int? {
    guard let dashVIndex = version.range(of: "-v", options: .backwards)?.upperBound else { return nil }
    let suffix = version[dashVIndex...]
    guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber), let n = Int(suffix) else { return nil }
    return n
}

/// 解決経路。決定論（"xbrl_facts"）は cache_version 世代でゲートする。LLM 経由（"llm"）と
/// 対象外（"not_applicable"）は content_hash + needs_review でのみ扱う
/// （`isVersionGatedStatementNoteType` 参照、company_breakdowns と同型）。
public let statementNoteSourceXbrlFacts = "xbrl_facts"
public let statementNoteSourceLLM = "llm"
public let statementNoteSourceNotApplicable = "not_applicable"

/// `.notApplicable` の理由（決定論経路で開示自体が無かった/タグが見つからなかった）。
public let statementNoteNotApplicableNotFound = "not_found"

/// `.notApplicable` の理由（本note_typeの対象外だが、同等の値は `statement`（Statement本体のBS）から
/// 取得できる）。`lease_liabilities`（IBD の内部ゲート）は BS 構造化タグに当期値があるとき
/// この reason を返す。公開中の note_type はこの reason を出さない。
public let statementNoteNotApplicableAvailableViaStatement = "available_via_statement"

/// `.notApplicable` の理由（本note_typeの対象外だが、同等の値は他の statement note から取得できる）。
/// 公開面に残る note_type は他 notes へ誘導しない（旧 `lease_liabilities` → `borrowings_schedule`
/// は両方とも `retiredStatementNoteTypes` のため `not_found` に倒した）。
public let statementNoteNotApplicableAvailableViaNotes = "available_via_notes"

/// REST/MCP 404 の `reason` として返しうる statement-notes の既知コード一覧（公開契約）。
/// `us_gaap_unsupported` は Statement 本体と共用（`statementNotApplicableUSGAAP`）。
/// 追加・改名したら ApiSkills の description / instructions と本配列を同時更新する。
public let allStatementNoteNotApplicableReasons: [String] = [
    statementNoteNotApplicableNotFound,
    statementNoteNotApplicableAvailableViaStatement,
    statementNoteNotApplicableAvailableViaNotes,
    statementNotApplicableUSGAAP,
]

/// `shares`（REST/MCP）の 404 で返しうる `reason`（公開契約）。公開中の2注記が出す理由だけ。
/// 追加・改名したら ApiSkills の get-shares と本配列を同時更新する。
public let allSharesNotApplicableReasons: [String] = [
    statementNoteNotApplicableNotFound,
]

/// 旧版の推移の表パーサが付けた警告（表の円単位が決まらず要確認）。表パーサは廃止したが、
/// この警告だけで要確認になっている格納行は残る。期末発行済株式数（タグ）には関係しないので、
/// `shares` はこの警告だけの行を使う（`isServableIssuedSharesForShares`）。
public let legacyIssuedSharesUnitUnresolvedWarning = "issued_shares_unit_unresolved"

/// `shares` の公開契約の1行。`key` は `eps` / `diluted_eps` / `bps` / `issued_shares`。
/// `label` は有報の表示名、`unit` は格納値 `yen_per_share` / `shares`（応答では単位コード
/// `currency_per_share` / `shares`。通貨は `SharesResponse.currency`）。
public struct SharesItem: Codable, Sendable, Equatable {
    public var key: String
    public var label: String?
    public var value: Double
    public var unit: String?

    public init(key: String, label: String?, value: Double, unit: String?) {
        self.key = key
        self.label = label
        self.value = value
        self.unit = unit
    }

    public func jsonObject() -> [String: Any] {
        [
            "key": key,
            "label": label as Any? ?? NSNull(),
            "value": value,
            "unit": AmountUnit.code(unitRef: unit)?.rawValue as Any? ?? NSNull(),
        ]
    }
}

/// `shares` API の公開レスポンス（{code, doc_id, items}）。値は財務諸表注記取り込みの2注記
/// （`per_share_information` / `issued_shares_and_capital` の期末発行済株式数）を1書類に揃えたもの。
public struct SharesResponse: Codable, Sendable, Equatable {
    public var code: String
    public var docId: String
    /// 1株当たり金額の通貨（ISO 4217）。同じ書類の損益計算書の通貨。
    public var currency: String
    public var items: [SharesItem]
    /// 直近5期の推移（最新年度が先頭）。推移表を取り込んでいない書類は空配列。
    public var history: [PerShareHistoryPoint]

    private enum CodingKeys: String, CodingKey {
        case code
        case docId = "doc_id"
        case currency
        case items
        case history
    }

    public init(
        code: String, docId: String, currency: String = AmountUnit.jpy, items: [SharesItem],
        history: [PerShareHistoryPoint] = []
    ) {
        self.code = code
        self.docId = docId
        self.currency = currency
        self.items = items
        self.history = history
    }

    public func jsonObject() -> [String: Any] {
        [
            "code": code, "doc_id": docId, "currency": currency, "items": items.map { $0.jsonObject() },
            "history": history.map { $0.jsonObject() },
        ]
    }
}

/// 404 `reason` が公開契約の既知コードか（クライアント／カタログ突合用）。
public func isKnownStatementNoteNotApplicableReason(_ reason: String) -> Bool {
    allStatementNoteNotApplicableReasons.contains(reason)
}

/// xbrl_facts と同じく決定的ロジックで解決され、cache_version 世代で再計算・read 可否を
/// 判定すべき source かどうか。LLM 経由はここに含めない。
public func isVersionGatedStatementNoteSource(_ source: String) -> Bool {
    source == statementNoteSourceXbrlFacts || source == statementNoteSourceNotApplicable
}

/// 格納行が read 可能か。xbrl_facts / not_applicable（決定的）は cache_version が当該 note_type の
/// 床以上のときのみ。LLM 経由は存在すれば常に read 可能（据え置き運用、company_breakdowns と同型）。
public func isServableStatementNote(source: String, cacheVersion: String, noteType: String) -> Bool {
    guard isVersionGatedStatementNoteSource(source) else { return true }
    guard let n = statementNoteCacheVersionNumber(cacheVersion) else { return false }
    return n >= statementNoteMinServableVersion(forType: noteType)
}

/// 公開 REST / MCP が当該注記を出してよいか。訂正 overlay 回帰の `needs_review` は隠す。
public func isPubliclyServableStatementNote(needsReview: Bool, warnings: [String] = []) -> Bool {
    if needsReview { return false }
    if hasOverlayRegressionWarning(warnings) { return false }
    return true
}

/// 財務諸表注記取り込み ingest（書類1件・note_type1つ分）の計算結果。`BreakdownResolveResult`（内訳取り込み）と同型の
/// 3値パターン（`.agents/rules/data-handling.md`）。
public enum StatementNoteResolveResult: Sendable {
    case resolved(payload: StatementNotePayload, source: String, contentHash: String)
    case notApplicable(reason: String)
    case failed
}

/// company_statement_notes.payload の中身。note_type によって使うフィールドが変わる緩めの構造:
/// - スカラー値の note は `value`/`unit` を使う
/// - 表形式の note（EPS/BPS等・PPE明細・のれん明細）は `items` を使う
///   （`StatementLineItem` を再利用し、Statement 本体と表現を揃える）
/// - 設備投資概要は `capexSegments`、発行済株式総数は `issuedSharesAsOf`（期末の離散タグ）。
///   表パーサ廃止前の行が持つ `issued_shares_events` キーは読まない
/// - 借入金等明細表は `borrowingsComponents`（当期首/当期末残高・平均利率、2026-08-02再設計。
///   単一値の `items` では平均利率を表現できないため専用型に切り出した）
///
/// REST `note` JSON の `securities` / `policy_holding_summary` / `dividend_events` は
/// 廃止した note_type のキー。残す注記でも常に null で出す（キー削除は breaking）。
public struct StatementNotePayload: Codable, Sendable {
    public var value: Double?
    public var unit: String?
    public var items: [StatementLineItem]?
    public var capexSegments: [CapexSegmentPayload]?
    /// 期末スナップショット（離散XBRLタグ）。`issued_shares_and_capital` note_type 専用。
    public var issuedSharesAsOf: IssuedSharesAsOfPayload?
    public var borrowingsComponents: [BorrowingsComponentPayload]?
    /// 主要な経営指標等の推移（直近5期の EPS・潜在株式調整後EPS・発行済株式総数）。`per_share_information` 専用。
    public var perShareHistory: [PerShareHistoryPoint]?
    public var needsReview: Bool
    public var warnings: [String]

    public init(
        value: Double? = nil, unit: String? = nil, items: [StatementLineItem]? = nil,
        capexSegments: [CapexSegmentPayload]? = nil,
        issuedSharesAsOf: IssuedSharesAsOfPayload? = nil,
        borrowingsComponents: [BorrowingsComponentPayload]? = nil,
        perShareHistory: [PerShareHistoryPoint]? = nil,
        needsReview: Bool = false, warnings: [String] = []
    ) {
        self.value = value
        self.unit = unit
        self.items = items
        self.capexSegments = capexSegments
        self.issuedSharesAsOf = issuedSharesAsOf
        self.borrowingsComponents = borrowingsComponents
        self.perShareHistory = perShareHistory
        self.needsReview = needsReview
        self.warnings = warnings
    }

    /// REST/MCP 応答用 JSON オブジェクト。
    public func jsonObject() -> [String: Any] {
        [
            "value": value as Any? ?? NSNull(),
            "unit": unit as Any? ?? NSNull(),
            "items": items.map { $0.map { $0.jsonObject() } } as Any? ?? NSNull(),
            "securities": NSNull(),
            "policy_holding_summary": NSNull(),
            "dividend_events": NSNull(),
            "capex_segments": capexSegments.map { $0.map { $0.jsonObject() } } as Any? ?? NSNull(),
            "borrowings_components": borrowingsComponents.map { $0.map { $0.jsonObject() } } as Any? ?? NSNull(),
            "as_of_period_end": issuedSharesAsOf?.jsonObject() as Any? ?? NSNull(),
            "per_share_history": perShareHistory.map { $0.map { $0.jsonObject() } } as Any? ?? NSNull(),
            "needs_review": needsReview,
            "warnings": warnings,
        ]
    }
}

/// 借入金等明細表1区分分（`borrowings_schedule` note_type 専用）。
/// `averageInterestRatePercent` は明細表「平均利率（％）」列の生数値（例: 0.80 は年0.80%）。
/// 開示されない行（一部のリース債務・合計行等）は「－」表記のため nil。
public struct BorrowingsComponentPayload: Codable, Sendable {
    public var label: String
    public var priorBalance: Double?
    public var currentBalance: Double?
    public var averageInterestRatePercent: Double?
    public var isTotal: Bool

    public init(
        label: String, priorBalance: Double?, currentBalance: Double?,
        averageInterestRatePercent: Double?, isTotal: Bool = false
    ) {
        self.label = label
        self.priorBalance = priorBalance
        self.currentBalance = currentBalance
        self.averageInterestRatePercent = averageInterestRatePercent
        self.isTotal = isTotal
    }

    public func jsonObject() -> [String: Any] {
        [
            "label": label,
            "prior_balance": priorBalance as Any? ?? NSNull(),
            "current_balance": currentBalance as Any? ?? NSNull(),
            "average_interest_rate_percent": averageInterestRatePercent as Any? ?? NSNull(),
            "is_total": isTotal,
        ]
    }
}

/// 設備投資1セグメント分（`capital_expenditures_overview` note_type 専用）。単一セグメント企業
/// （報告セグメントが1つで内訳表を持たない）は `segmentName: nil` の1行のみを返す。前年度比（％）・
/// 主な内容・目的はXBRLタグとして構造化されておらず注記のHTML表にのみ存在するため、
/// `resolveCapitalExpendituresOverview` が表をパースして埋める（複数セグメント企業のみ）。
public struct CapexSegmentPayload: Codable, Sendable {
    public var segmentName: String?
    public var investmentAmount: Double?
    public var yoyPercent: Double?
    public var description: String?
    public var isTotal: Bool

    public init(
        segmentName: String?, investmentAmount: Double?, yoyPercent: Double?, description: String?,
        isTotal: Bool = false
    ) {
        self.segmentName = segmentName
        self.investmentAmount = investmentAmount
        self.yoyPercent = yoyPercent
        self.description = description
        self.isTotal = isTotal
    }

    public func jsonObject() -> [String: Any] {
        [
            "segment_name": segmentName as Any? ?? NSNull(),
            "investment_amount": investmentAmount as Any? ?? NSNull(),
            "yoy_percent": yoyPercent as Any? ?? NSNull(),
            "description": description as Any? ?? NSNull(),
            "is_total": isTotal,
        ]
    }
}

/// 主要な経営指標等の推移（直近5期）の1期分。`yearsAgo` は最新年度（0）からの遡り年数（0〜4）。
/// 値は最新の有報の推移表（XBRL の `PriorNYear*` 文脈）で、株式分割・併合の遡及修正が入っていればその後の値。
/// 発行済株式総数は推移表が千株単位のため、最新年度以外は千株未満が丸められる。
public struct PerShareHistoryPoint: Codable, Sendable, Equatable {
    public var yearsAgo: Int
    public var eps: Double?
    public var dilutedEps: Double?
    public var bps: Double?
    public var issuedShares: Double?
    /// IFRS の継続・非継続事業別 EPS。損益計算書の本表タグ（当期と前期の2期分のみ）から取るので、
    /// `yearsAgo` が 0・1 の行にだけ入る（推移表のタグ ではない）。
    public var continuingEps: Double?
    public var discontinuedEps: Double?
    public var continuingDilutedEps: Double?
    public var discontinuedDilutedEps: Double?

    public init(
        yearsAgo: Int, eps: Double?, dilutedEps: Double?, bps: Double? = nil, issuedShares: Double?,
        continuingEps: Double? = nil, discontinuedEps: Double? = nil,
        continuingDilutedEps: Double? = nil, discontinuedDilutedEps: Double? = nil
    ) {
        self.yearsAgo = yearsAgo
        self.eps = eps
        self.dilutedEps = dilutedEps
        self.bps = bps
        self.issuedShares = issuedShares
        self.continuingEps = continuingEps
        self.discontinuedEps = discontinuedEps
        self.continuingDilutedEps = continuingDilutedEps
        self.discontinuedDilutedEps = discontinuedDilutedEps
    }

    public func jsonObject() -> [String: Any] {
        [
            "years_ago": yearsAgo,
            "eps": eps as Any? ?? NSNull(),
            "continuing_eps": continuingEps as Any? ?? NSNull(),
            "discontinued_eps": discontinuedEps as Any? ?? NSNull(),
            "diluted_eps": dilutedEps as Any? ?? NSNull(),
            "continuing_diluted_eps": continuingDilutedEps as Any? ?? NSNull(),
            "discontinued_diluted_eps": discontinuedDilutedEps as Any? ?? NSNull(),
            "bps": bps as Any? ?? NSNull(),
            "issued_shares": issuedShares as Any? ?? NSNull(),
        ]
    }
}

/// 期末の発行済株式総数（`issued_shares_and_capital` note_type 専用。`PerShareExtractor` と同じタグ解決の生株）。
/// 表パーサ廃止前の行は資本金・資本準備金のキーも持つが、読まない（Codable は未知キーを無視する）。
public struct IssuedSharesAsOfPayload: Codable, Sendable {
    public var issuedShares: Double?

    public init(issuedShares: Double?) {
        self.issuedShares = issuedShares
    }

    public func jsonObject() -> [String: Any] {
        ["issued_shares": issuedShares as Any? ?? NSNull()]
    }
}

