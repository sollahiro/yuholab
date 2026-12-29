public enum Api {
    static let edinetBaseURL = "https://api.edinet-fsa.go.jp/api/v2"

    /// Chat Completions 互換エンドポイントの既定ベースURL。Overview 生成で使う。
    static let openaiBaseURL = "https://api.openai.com/v1"
    /// Overview 生成（OpenRouter / Chat Completions 互換）。
    static let openrouterBaseURL = "https://openrouter.ai/api/v1"
    /// セグメント注記の Decisions API。Chat Completions の `/api/v1` とは別パス。
    static let openrouterDecisionsURL = "https://openrouter.ai/api/alpha/decisions"
    static let openrouterDecisionsModel = "typesafe/jev-1.16"
    /// 地域別の省略理由の判定（Liquid d1。版は固定する）。
    static let openrouterGeographyOmissionModel = "liquid/d1.3-ultra"

    // 検索キャッシュ TTL（日）
    static let searchEmptyTTLDays = 1
    static let searchHitTTLDays = 30
    /// 過去日の書類一覧は提出済みとしてほぼ不変のため長期キャッシュする。
    /// EDINET が提出当日に `secCode` を欠いたまま返すことがあり、TTL 内は欠落が残る。
    /// 欠落は master の EDINETコード→証券コードで補う（TTL 短縮は全日再取得になる）。
    /// 確定扱いは「その EDINET 日が締まった後（翌日 0:00 JST 以降）に書いた」キャッシュだけ。
    /// 締め前の同日スナップショットは過去日でも期限切れ（`EdinetCacheStore.isSearchCacheExpired`）。
    static let searchPastTTLDays = 3650

    /// 当日分キャッシュの有効期間（時間）。EDINET は当日の書類一覧を営業時間中随時更新するため、
    /// 日単位 TTL（searchHitTTLDays）だと同一日内の複数回 sync 実行（launchd 6時間間隔）で
    /// 再取得されず、後から提出された書類が同日キャッシュに永久に欠落する
    /// （実例: 2026-06-29 提出の有報が欠落）。launchd の実行間隔より短くし、次回実行で必ず再取得させる。
    static let searchTodayTTLHours = 4

    // 年次書類インデックス
    static let documentIndexVersion = "edinet-doc-index-v1"
    static let documentIndexBatchSize = 2
    static let documentIndexMinRangeDays = 30
    static let documentIndexKeepYears = 6

    static let analyzeDefaultYears = 6

    // REST API クエリの省略時デフォルト（BltServerCore から参照するため public）。
    // 値は既存の直書きと同一（挙動不変）。
    public static let filingsMaxYearsDefault = 5
    /// filings の `max_years` 上限。ライブ探索の年次並列取得を無制限にしない。
    public static let filingsMaxYearsMax = 10
    public static let financialsYearsDefault = 5
    /// Feed Update の返却件数省略時。
    public static let feedLimitDefault = 10
    /// Feed Update の返却件数上限。
    public static let feedLimitMax = 100
    /// Feed Update の items 窓（日）省略時。`total.week` とは独立。
    public static let feedUpdateDaysDefault = 90
    /// Feed Update の `days` 上限。
    public static let feedDaysMax = 90
    /// Update の `total.week` 窓（日）。クエリ `days`（items の窓）とは独立。
    public static let feedUpdateWeekDays = 7
    /// Feed Update 応答の公開契約バージョン。形を破壊的に変えたときのみ +1。
    public static let feedSchemaVersion = 2

    /// Feed Update で `limit` 件目が乗る暦日を全件そろえるときの 1 日あたり読み取り上限。
    /// 本番の listed 1 日最大は四半期報告書（140）1,432 件（2023-08-10）、半期報告書（160）693 件（2025-11-14）。
    /// 140 は廃止済みなので通常は届かない安全弁。
    public static let feedUpdateDayScanLimit = 2000
    /// Statement 取り込み（Statement）read の既定年数。`annualReportIngestYears`（6年保持）以下に収める。
    public static let statementYearsDefault = 5

    // 件数上限
    static let companySearchLimit = 50      // searchCompanies の返却上限

    static let filingsMaxDocuments = 50     // server read（filingsList）の filings 上限

    /// REST read パス（Routes.swift）で Neon cold-start（scale-to-zero 後の再接続）を
    /// 吸収するための DB リトライ設定。ingest（`withDbRetry` 既定値、最大10回・待ち合計約4分）より
    /// 短めにし、DB が本当に落ちている場合に同期リクエストを長時間ブロックしないようにする。
    public static let dbReadRetryMaxAttempts = 3
    public static let dbReadRetryMaxBackoffSeconds: Double = 4

    /// ingest（`withDbRetry` の既定値）の再試行。Mac から Neon への接続直後に TLS が壊れる
    /// （BAD_RECORD_MAC）失敗が、12/21〜12/25 の定例で旧既定（5回・待ち合計15秒）を使い切って
    /// 段ごと止めていた。待ちを 1,2,4,8,16,32,60,60,60 秒（合計約4分）に延ばし、家庭回線の数分の乱れを越える。
    /// 失敗は接続直後でクエリ未実行のため、再試行で同じ行を読み直して転送量が増えることはない。
    public static let dbIngestRetryMaxAttempts = 10
    public static let dbIngestRetryMaxBackoffSeconds: Double = 60

    /// `withDbRetry` のエラーログに含めるエラー詳細（`String(reflecting:)`）の最大文字数。
    /// 数値 fact 取り込み/財務取り込みの facts/response は JSONB で巨大なため、ログ行が肥大化しないよう切り詰める。
    public static let dbRetryErrorLogMaxLength = 2000

    /// ingest（数値 fact 取り込み/財務取り込み/有報セクション取り込み）で「DB が不安定」と判断してその場でループを打ち切るまでの
    /// リトライ発生回数の閾値。Neon の scale-to-zero 明けの再接続が不調な状態が続くと、
    /// 1件ずつは（数回リトライの末に）復旧してもトータルでは長時間を浪費するため、
    /// 閾値超で早期中断し、残りは次回スケジュールに委ねる。
    public static let ingestDbUnhealthyRetryThreshold = 10

    /// Postgres 接続プールの設定（Neon 向け）。
    /// `maxConnectionsPerEventLoop` は FluentPostgresDriver 既定と同一。
    /// `connectionPoolTimeout` は既定 10s だと Neon cold start（ap-southeast-1）の
    /// 初回接続待ちに足りず、launchd の sync/ingest 起動直後に
    /// `connectionRequestTimeout` でプロセスが落ちるため延長する。
    public static let dbMaxConnectionsPerEventLoop = 1
    public static let dbConnectionPoolTimeoutSeconds: Int64 = 45

    /// `withDbRetry` の1試行あたりに許容する DB 操作の応答待ち上限（秒）。
    /// Neon 接続が TCP 的に無応答のまま死ぬ（FIN/RST が来ない）と、クエリの await が
    /// 例外を投げずに無期限へ待ち続け、`withDbRetry` のリトライが一切発動しない
    /// （catch に入れないため）。この上限を超えたら強制的にタイムアウト例外を投げ、
    /// 通常のリトライ経路に載せる。
    /// `dbConnectionPoolTimeoutSeconds` より長く保つ（短いとプール待ち中に
    /// `withOperationTimeout` が先に切れ、切り離された要求がプールを占有する）。
    public static let dbOperationTimeoutSeconds: Double = 60

    /// プロセス起動時 `autoMigrate` 用の操作タイムアウト。
    /// 通常の `dbOperationTimeoutSeconds` より長く取り、cold start 直後の migrate を許容する。
    /// いずれも `dbConnectionPoolTimeoutSeconds` より長く保つこと。
    public static let dbBootstrapOperationTimeoutSeconds: Double = 75

    /// XBRL ZIP 展開の安全上限（ZIP 爆弾対策）。信頼ソース（EDINET/R2）前提だが、
    /// キャッシュ汚染・誤格納への防御として展開前に検査する。実測の有報 ZIP は
    /// 非圧縮でも数百 MB に届かないため、1 GiB / 1 万エントリは十分な余裕を持つ上限。
    static let xbrlZipMaxUncompressedBytes: Int64 = 1_073_741_824
    static let xbrlZipMaxEntryCount = 10_000


    static let xbrlMaxBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB

    /// 生 XBRL ZIP の R2 オブジェクトキー接頭辞（Region JP / Source EDINET）。
    /// 完成キーは `{prefix}/{docID}.zip`。公開 URL は付けない（私有 L2）。
    static let xbrlR2KeyPrefix = "jp/edinet/xbrl"

    /// R2 へ置く XBRL パッケージの Content-Type。
    static let xbrlZipContentType = "application/zip"

    /// 外部 HTTP 1 リクエストの開始から完了までの上限（秒）。`URLRequest.timeoutInterval` は
    /// 無通信の時間しか数えず、少しずつ届く接続や keep-alive が続くと待ち続ける
    /// （全体の既定上限は 7 日）。超えたらその要求は失敗し、呼び出し側の通常の失敗扱いになる。
    static let jevRequestDeadlineSeconds: Double = 180
    static let llmRequestDeadlineSeconds: Double = 300
    static let edinetRequestDeadlineSeconds: Double = 300

    /// 生 XBRL ZIP の R2 GET/PUT 待ち上限（秒）。有報パッケージは数十 MB になりうる。
    static let r2XbrlTransferTimeoutSeconds: Double = 180

    /// XBRL ダウンロード＋fact インデックス展開（processDocument）の同時実行数。
    /// メモリピーク抑制のため（issue #34）。
    static let xbrlProcessConcurrency = 2

    // 書類種別
    // 有報セクション取り込み（BltServerCore）が有報のみを対象にするため public。
    public static let docTypeAnnualReport = "120"
    public static let docTypeAmendment = "130"    // 訂正有価証券報告書
    public static let docTypeQuarterlyReport = "140"
    static let docTypeAmendedQuarterlyReport = "150"
    public static let docTypeHalfYearReport = "160"
    static let docTypeAmendedHalfYearReport = "170"

    /// 企業内容等の開示に関する内閣府令。会社の有報・訂正有報はこれ。
    /// `030`（特定有価証券の開示に関する内閣府令）は投資信託・信託受益証券等で、
    /// docType 120 でも会社財務の latest / yearRank には使わない。
    public static let ordinanceCompanyDisclosure = "010"

    /// 会社開示府令の書類か（ordinance 欠落は false。テストシードは明示すること）。
    public static func isCompanyDisclosureOrdinance(_ ordinanceCode: String?) -> Bool {
        ordinanceCode == ordinanceCompanyDisclosure
    }

    /// financials レスポンスの公開契約バージョン。blueTickerVersion とは独立。
    /// レスポンス形を破壊的に変更したときのみ +1 する。
    /// v3（2026-10-26）: 金額を百万円から基本単位（円・ドル）の整数へ、`unit` を `units` マップへ、
    /// `years[].currency` を追加、CCC 要因を `ccc_dso_effect` / `ccc_dio_effect` / `ccc_dpo_effect` へ改名。
    /// v4（2026-10-27）: `roe` の分母を期末の純資産合計から期末の親会社持分（非支配持分・新株予約権を除く）へ、
    /// `financial_leverage` を総資産 ÷ 親会社持分へ（`roe` = `net_margin` × `asset_turnover` × `financial_leverage`）。
    /// v5（2026-10-28）: waterfall から ROE・ROIC の前年差の要因分解（`roe_delta` / `roe_*_effect` /
    /// `roic_delta` / `roic_*_effect`）を外した。ROE のデュポン3要素（`net_margin` / `asset_turnover` /
    /// `financial_leverage`）は残す。
    /// v6（2026-12-13）: `capex` を設備投資等の概要の総額から CF 本表の固定資産の取得による支出へ替え、
    /// `depreciation`（CF 本表の減価償却費）を足した。
    /// v7（2026-12-15）: `eps` / `bps` を廃止した（1株当たりの値は `shares` の `history` が正本）。
    /// v8（2026-12-21）: `cfc` と waterfall の財務CF内訳4項目を廃止し、`buyback` を `buyback_ss`、`cf_treasury_stock` を `buyback_cf` に改名した。
    static let financialsSchemaVersion = 8

    /// 書類同期で DB へ取り込む書類種別（日次書類の全件 → DB。seed 種別に絞る）。
    /// 有報・半期・四半期＋訂正有報のみ。訂正四半期(150)・訂正半期(170) は意図的に含めない
    /// （有報中心の財務計算に対し、訂正は訂正有報(130)のみ採用する設計）。
    /// filings 表示用の上位集合とは別セット → `filingsDisplayDocTypes`。
    static let documentSyncDocTypes: Set<String> = [
        docTypeAnnualReport,
        docTypeAmendment,
        docTypeQuarterlyReport,
        docTypeHalfYearReport,
    ]

    /// Feed が受け付ける書類種別。sync 済み集合と一致（DB に無い種別は返らない）。
    public static var feedAllowedDocTypes: Set<String> { documentSyncDocTypes }
    /// Feed の `doc_type` 省略時。有報と半期報告書（訂正・四半期は含めない）。
    public static let feedDefaultDocTypes = [docTypeAnnualReport, docTypeHalfYearReport]

    /// 財務取り込み（通期 company_financials）の high-water 鮮度判定が対象とする書類種別。
    /// `EdinetDiscovery.buildDocumentIndexForCode` が実際に消費する種別（会社有報＋訂正有報、
    /// 府令010）とだけ揃える。これ以外の新規提出（四半期・半期・信託受益証券の 120 等）では
    /// 通期の再計算をトリガーしない。BltServerCore（FinancialsIngest）から参照するため public。
    /// 半期報告書(160)の上期は通期を組み直さず、financials-h1 取り込みが書類ごとに足す。
    public static let financialsFreshnessDocTypes: Set<String> = [
        docTypeAnnualReport,
        docTypeAmendment,
    ]

    /// financials の上期（H1）を付ける通期の年度数（業績カードは5年度＋最新の上期）。
    static let firstHalfFullYears = 5

    /// filings 表示（CLI `filings`）で採用する書類種別。探索済み書類に対する表示フィルタで、
    /// 訂正を含む全 6 種の上位集合（書類同期 sync 用より広い。上の別セットと区別）。
    static let filingsDisplayDocTypes: Set<String> = [
        docTypeAnnualReport,
        docTypeAmendment,
        docTypeQuarterlyReport,
        docTypeAmendedQuarterlyReport,
        docTypeHalfYearReport,
        docTypeAmendedHalfYearReport,
    ]

    // キャッシュロック
    static let cacheLockPollSeconds: Double = 0.2
    static let cacheLockNoticeSeconds: Double = 1.0
    static let cacheLockStaleSeconds: Double = 10 * 60
    static let cacheLockTimeoutSeconds: Double = 3 * 60

    /// EDINET マスタデータ（コードリスト CSV）の Neon 定期ポーリング間隔（秒）。
    /// デプロイ不要で手動アップロードを反映するための鮮度チェックの最小間隔。タイマーではなく、起動時と
    /// 間隔経過後の最初のリクエストで確認する（アクセスが無い間は Neon を起こさない）。
    /// BltServerCore（起動中サーバーのポーリングループ）から参照するため public。
    public static let masterDataPollIntervalSeconds: UInt64 = 1800
}
