// REST `/v1/skills` の能力カタログ。
// エージェント向けの「いつ使うか / どう呼ぶか」説明の正本。

import Foundation

// MARK: - 契約型

/// REST skills 応答の `schema_version`。形を破壊的に変えたときのみ +1。
/// v9（2026-10-26）: 金額を基本単位（円・ドル）へ統一し、financials / waterfall に `units` / `currency` を載せた。
/// v21（2026-12-01）: breakdown の axis `fixed_assets` を廃止した（breaking。常に 404）。
/// v20（2026-11-22）: get-filing-content（`GET /filing-content`）を廃止した（breaking。404）。
/// v19（2026-11-17）: breakdown の axis `product_service` を廃止した（breaking。常に 404）。
/// v18（2026-11-16）: relations は関連会社・その他の関係会社を返さない（親会社・子会社・顧客・出資先・大株主だけ。
/// `type=group` は parent / subsidiary、`type=affiliate` は空）。
/// v17（2026-11-15）: filing-content のセクション segments / geography / revenue_recognition / major_facilities /
/// research_and_development を廃止した（breaking。指定しても返らない）。
/// v10（2026-11-08）: 内蔵 MCP の廃止に合わせ、各 skill の `mcp_tool` と `get-feed-trend` を外した。
/// v11（2026-11-09）: breakdown の axis `research_and_development` を廃止した（breaking。常に 404）。
/// v12（2026-11-09）: breakdown の axis `equity_method_investments` を廃止し、segment 行のセルへ統合した。
/// v13（2026-11-09）: breakdown の axis 省略時の既定を segment にした。
/// v14（2026-11-09）: breakdown の axis `property_plant_equipment` / `goodwill_and_intangibles` を廃止し、
/// 日本基準へ広げた `fixed_assets` に統合した。
/// v15（2026-11-12）: breakdown の axis `capex` を廃止し `segment`（segment-v3）へ統合。
/// セルは {value,basis,source,decimals?}。丸め幅の差額は差額行に出さない。
/// `GET /waterfall/segment` を追加。
/// v16（2026-11-12）: 報告セグメント年次は `GET /waterfall/segment` 1 本。つなぎは years[] に載せ、
/// `/waterfall/segment/transitions` は置かない。years（既定 5）と fiscal_year（単年）。
/// v22（2026-12-07）: shares の応答を `history`（直近5期）だけにし、`items` を廃止した。
/// v23（2026-12-08）: relations は親会社・子会社・政策保有株式（出資先・被保有）を廃止した（breaking。
/// `type=group` / `parent` / `subsidiary` / `investee` / `investee_of` は 400、応答の `voting_ratio*` / `investee` を削除）。
/// v24（2026-12-08）: relations の `major_shareholder` に `category`（株主の区分。追加のみ）を足した。
/// v25（2026-12-08）: segment の行セル `segment_assets` / `equity_method_investments` と payload の分母を廃止し、
/// `GET /waterfall/segment` の `metric=segment_assets` を 400 にした（breaking。外部売上・利益・設備投資の 3 本に絞る）。
/// v26（2026-12-08）: relations は取引先（顧客・仕入先）を廃止した（breaking。`type=customer` / `supplier` は無視し、
/// これだけを指定すると 404。応答の `amount_yen` / `segment_label` は常に null）。
/// v27（2026-12-10）: relations の `major_shareholder_of`（大株主になっている先＝逆引き）を廃止した（breaking。
/// `type=major_shareholder_of` は無視し、これだけを指定すると 404。応答の `evidence.from_code` は常に `code` と同じ）。
/// v28（2026-12-13）: segment の行セル `capital_expenditures` / `noncurrent_asset_additions` と overview ブロックを廃止し、
/// `GET /waterfall/segment` の `metric=capital_expenditures` / `noncurrent_asset_additions` を 400 にした
/// （breaking。設備投資は financials の capital_expenditures（キャッシュ・フロー計算書の支出）だけにする）。
/// v29（2026-12-14）: feed/updates の `doc_type` 省略時を 120 から 120,160（有報と半期報告書）にした（既定の意味変更で breaking。
/// 有報だけが要るときは `doc_type=120` を付ける。応答の形と `feed` の `schema_version` は変えない）。
/// v38（2026-12-21）: financials / waterfall の `years[]` から `cfc` / `cf_debt_change` / `cf_dividends_parent` / `cf_buyback` /
/// `cf_other_financing` を廃止し、`buyback` を `buyback_ss`（株主資本等変動計算書だけ）、`cf_treasury_stock` を `buyback_cf`（CF 本表）に改名した（breaking）。
/// 2026-12-26: 報告セグメントの年次推移 `GET /waterfall/segment`（`get-segment-waterfall`）を、年のつなぎ表なしで復活した（追加のみ。
/// `apiSkillsSchemaVersion` は据え置き）。同じ `segment_key` を年をまたいで `series[]` にまとめる。
/// v40（2026-12-27）: `GET /waterfall/segment` の形を変えた（breaking）。`series[].points[]` のセルを円の数値（開示なしは null）にし、
/// points の `doc_id` を外し、`years[].rows` は `detail=full` のときだけ返す。
/// v39（2026-12-21）: breakdown の axis `employees`（従業員数のセグメント別内訳）を廃止した（breaking。常に 404）。segment 行の `employees_join` は新規には付かない。従業員数の合計は financials の `employees`。
/// v36（2026-12-20）: 報告セグメント年次 `GET /waterfall/segment`（`get-segment-waterfall`）を廃止した（breaking。404）。
/// 最新年度の内訳は `get-breakdown?axis=segment`、過去年度は `doc_id` で引く。
/// v35（2026-12-16）: financials の `years[]` に `lease_repayment`（財務CFのリース返済額）と `lease_repayment_basis`（その取り方）を足した（追加のみ）。
/// v34（2026-12-15）: relations（大株主。`GET /v1/companies/{code}/relations`）を廃止した（breaking。常に 404。`get-relations` を外した）。
/// v30（2026-12-15）: breakdown の axis `goodwill` を廃止した（breaking。常に 404）。
/// v31（2026-12-15）: financials / waterfall の `years[]` から `eps` / `bps` を廃止した（breaking）。
/// v33（2026-12-15）: financials の `years[]` に `esr`（保険会社の連結規制ESR、％。手入力。追加のみ）を足した。
/// v41（2026-12-30）: financials の `years[]` に銀行の `loans` / `deposits`（貸出金・預金と譲渡性預金）を足した（追加のみ）。
/// v32（2026-12-15）: financials の `years[]` に `equity_ratio` / `cet1_ratio` / `domestic_capital_ratio` を足した（追加のみ）。
/// v42（2027-01-01）: 銀行・証券・保険の financials / waterfall の `interest_bearing_debt` と `nopat` を null にした
/// （キーは残す。breakdown 軸は変えない）。
public let apiSkillsSchemaVersion = 42

/// パラメータの置き場所（REST パス変数 / クエリ）。
public enum ApiSkillParameterLocation: String, Sendable {
    case path
    case query
}

/// JSON Schema 相当の簡易型。
public enum ApiSkillParameterType: String, Sendable {
    case string
    case integer
    case stringArray = "array"
}

/// 省略時デフォルト（REST 説明用）。
public enum ApiSkillParameterDefault: Sendable, Equatable {
    case int(Int)
    case string(String)
}

/// 1 パラメータの説明。
/// `type` / `required` / `name` は REST（`GET /v1/skills`）の契約。
public struct ApiSkillParameter: Sendable {
    /// REST 上の名前（パス変数・クエリキー）。
    public let name: String
    public let location: ApiSkillParameterLocation
    /// REST ワイヤ上の型。
    public let type: ApiSkillParameterType
    public let description: String
    /// REST 上で必須か（サーバーが省略を受け入れるなら false）。
    public let required: Bool
    public let defaultValue: ApiSkillParameterDefault?

    public init(
        name: String,
        location: ApiSkillParameterLocation,
        type: ApiSkillParameterType,
        description: String,
        required: Bool,
        defaultValue: ApiSkillParameterDefault? = nil
    ) {
        self.name = name
        self.location = location
        self.type = type
        self.description = description
        self.required = required
        self.defaultValue = defaultValue
    }
}

/// 1 能力（REST エンドポイント相当）のスキル説明。
/// Agent Skills の name/description/instructions に相当する情報を持つ。
public struct ApiSkill: Sendable {
    /// 安定 ID（`GET /v1/skills/{id}` のキー。kebab-case）。
    public let id: String
    /// 短い表示名。
    public let name: String
    /// いつ使うか（エージェントが選択するための要約）。
    public let description: String
    /// HTTP メソッド。
    public let method: String
    /// REST パス（`{code}` 等のプレースホルダ付き）。
    public let path: String
    /// REST 能力カタログの機能枠（`docs/architecture.md`）。
    public let feature: String
    public let parameters: [ApiSkillParameter]
    /// 使い方の詳細（エラー意味・関連エンドポイント・単位など）。
    public let instructions: String
}

// MARK: - カタログ

/// 公開能力の完全一覧（順序はクライアント向けの推奨探索順）。
public func apiSkillsCatalog() -> [ApiSkill] {
    [
        ApiSkill(
            id: "search-companies",
            name: "企業検索",
            description: "銘柄コードまたは名称で企業を検索します。",
            method: "GET",
            path: "/v1/companies",
            feature: "discovery",
            parameters: [
                ApiSkillParameter(
                    name: "q",
                    location: .query,
                    type: .string,
                    description: "検索クエリ（銘柄コード、企業名、読み、英字名、または事業の言葉）",
                    // REST は省略時空文字で受け付ける（400 にはしない）。
                    required: false
                ),
            ],
            instructions: """
                銘柄コードが未知のときに最初に使う。ヒットした `code` を以降の financials / filings 等に渡す。
                REST の `q` 省略は空検索になる（必須ではない）。実質的な検索には `q` を付ける。
                社名はひらがな・カタカナ・英字の表記が違っても、主な略称・通称（例: ユニクロ）でも当たる。事業の言葉（例: 半導体 検査装置）は
                会社説明に全語を含む会社を、社名の一致の後ろに並べる。
                例: GET /v1/companies?q=トヨタ
                """
        ),
        ApiSkill(
            id: "get-overview",
            name: "会社説明",
            description: "銘柄の短い会社説明を返します（有報「事業の内容」由来。最大90字。格納済みのみ）。",
            method: "GET",
            path: "/v1/companies/{code}/overview",
            feature: "overview",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 7203）",
                    required: true
                ),
            ],
            instructions: """
                概要カード上部用の短い会社説明。数値・買い推奨は含まない。
                格納済みデータのみ。未算出・対象外は 404、DB 非接続は 503。ライブ生成へはフォールバックしない。
                例: GET /v1/companies/7203/overview
                """
        ),
        ApiSkill(
            id: "get-filings",
            name: "提出書類一覧",
            description: "銘柄コードに紐づく EDINET 書類一覧を取得します。",
            method: "GET",
            path: "/v1/companies/{code}/filings",
            feature: "filing",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 6103）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "max_years",
                    location: .query,
                    type: .integer,
                    description: "取得年数",
                    required: false,
                    defaultValue: .int(Api.filingsMaxYearsDefault)
                ),
            ],
            instructions: """
                有報・半期などの doc_id を知るときに使う。breakdown などの doc_id 指定の前段。
                DB 同期済みの書類のみ返す（未同期銘柄は 404。ライブ EDINET 探索はしない）。
                例: GET /v1/companies/6103/filings?max_years=5
                """
        ),
        ApiSkill(
            id: "get-financials",
            name: "通期財務サマリー",
            description: """
                銘柄コードの財務サマリーを年度別に返します（格納済みデータのみ。未集計の場合は空を返します）。
                損益・CF・バランスシート・収益性指標（水準値）を含みます。直近\(Api.financialsYearsDefault)年分を返します。
                前年差・要因分解（増減分析）は get-waterfall を使ってください。
                単位は応答の units（キー → 単位コード）が正です。currency_amount は通貨の基本単位（円・ドル）の整数で、
                通貨は years[].currency（ISO 4217。外貨建て開示の会社は USD など）。percent は %（1 = 1%）、
                percentage_points は % ポイント、times は倍、days は日、currency_per_share は1株当たり、shares は株、persons は人です。
                トップの currency は全年度が同じ通貨のときだけ値があり、混在すると null です。
                銀行業・証券・保険は interest_bearing_debt / net_cash / net_de / nopat / nopat_margin /
                invested_capital_turnover が null です（一部の例外銘柄を除く）。有利子負債の内訳は
                get-breakdown の axis=interest_bearing_debt で返します。
                銀行業の roic は ROIC ではなく RORA（親会社株主に帰属する当期純利益 ÷ 期末リスク・アセット、%）です。
                リスク・アセットを有報から読めない年は null です。
                営業利益行の無い銀行業は operating_profit が業務純益（業務粗利益 − 営業経費、op_label「業務純益」）、
                sga が営業経費（sga_label「営業経費」）です。営業経費が無い場合は operating_profit / sga とも null です。
                sga_label は販管費行が「販売費及び一般管理費」以外のときだけ入ります（例: 供給販売費及び一般管理費、一般管理費）。
                販管費を開示しない会社の sga は null です（売上総利益 − 営業利益の差額では埋めません）。
                既知タグが無いときは損益計算書の既存1行だけを販管費候補にします（合算や差額では埋めません）。
                capex（設備投資）はキャッシュ・フロー計算書の固定資産の取得による支出です（有形・無形固定資産、
                投資不動産、営業CFの賃貸・レンタル資産の取得。支出を正。長期前払費用・使用権資産・投資CFのリース資産は含めません）。
                depreciation（減価償却費）はキャッシュ・フロー計算書の営業CFの減価償却費です（無形固定資産・ソフトウェア等の
                償却を別行で開示する会社は足します。のれん償却は含めません。IFRS は使用権資産の減価償却を含みます）。
                lease_repayment（リース返済額）は財務キャッシュ・フロー計算書のリース債務・リース負債の返済による支出です
                （会計基準を問わず、本表に行があれば入ります。支出を正。借入・社債・利息の支払は含めません）。
                lease_repayment_basis はその取り方で、standard_tag は標準タグの行、label は会社拡張の行のラベルから拾ったものです。
                本表に行がない会社は両方 null です（フリーCFを 営業CF − 設備投資 − リース返済 と計算するときは 0 として扱います）。
                equity_ratio（自己資本比率、%）は有報の「主要な経営指標等の推移」の当期の開示値をそのまま返します
                （計算し直しません。日本基準は（純資産 − 新株予約権 − 非支配株主持分）÷ 総資産、IFRS は親会社所有者帰属持分比率。
                連結の値を優先し、連結を作らない会社は提出会社の値）。銀行業の equity_ratio は純資産ベース（規制上の比率ではありません）。
                銀行業の規制上の比率は cet1_ratio（連結普通株式等 Tier1 比率、国際統一基準の銀行だけ）と
                domestic_capital_ratio（連結自己資本比率、国内基準の銀行だけ）に分け、銀行ごとにどちらか一方だけ値が入り、
                もう一方と銀行以外は null です。有報の MD&A の自己資本比率の表から読み、検算に合わなければ null です。
                loans（貸出金）と deposits（預金と譲渡性預金の合計。ゆうちょ銀行は貯金）は銀行業だけの期末残高（円）です。
                貸借対照表の値で、預貸率は loans ÷ deposits です。銀行以外と読めない年は null です。
                esr（％）は上場の保険会社10社の連結・規制ベースのソルベンシー・マージン比率（経済価値ベース、2026年3月期から）です。
                各社の開示資料（ディスクロージャー誌・統合報告書・IR資料）から手入力した確定値で、期末日（fy_end）の年に載ります。
                社内定義のESRや子会社の単体値ではありません。値がない年と保険会社以外は null です。
                """,
            method: "GET",
            path: "/v1/companies/{code}/financials",
            feature: "summary",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 6103）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "years",
                    location: .query,
                    type: .integer,
                    description: "取得年数",
                    required: false,
                    defaultValue: .int(Api.financialsYearsDefault)
                ),
                ApiSkillParameter(
                    name: "fields",
                    location: .query,
                    type: .string,
                    description: "years[] の応答キーを絞るカンマ区切り（例: sales,operating_profit,net_profit）",
                    required: false
                ),
            ],
            instructions: """
                Summary（水準値）。増減分解が必要なら get-waterfall。
                格納済みデータのみ。未集計は 404、DB 非接続は 503。ライブ計算へはフォールバックしない。
                単位は units、通貨は years[].currency（fields で絞っても currency は常に返る）。
                fields は値を変えずキーを絞るだけ。fy_end / financial_period / doc_id は常に返る。
                不明キーを含むと 400。
                例: GET /v1/companies/6103/financials?years=5&fields=sales,operating_profit
                """
        ),
        ApiSkill(
            id: "get-waterfall",
            name: "通期増減分析",
            description: """
                銘柄コードの増減分析（前年差分解）を年度別に返します（格納済みデータのみ。未集計の場合は空を返します）。
                get-financials と同じ水準値に加え、事業利益ウォーターフォール（売上差/粗利率差/販管費差影響）、
                ROE のデュポン3要素（net_margin / asset_turnover / financial_leverage。積が roe。いずれも期末）、ネットキャッシュ前年差（現金差/負債差影響）、
                運転資本・CCC前年差（売掛金/棚卸資産/買掛金差影響、ccc_dso_effect / ccc_dio_effect / ccc_dpo_effect）、
                現金増減の内訳（cff = 財務CF、cf_fx_effect = 換算差額、cf_other_cash_change = 3区分と換算差額の外の動き、cf_cash_change = 現金増減。
                符号は CF のまま（収入が正、支出が負）で、cfo + cfi + cff + cf_fx_effect + cf_other_cash_change = cf_cash_change）を含みます。直近\(Api.financialsYearsDefault)年分を返します。
                単位は応答の units（キー → 単位コード）が正です。currency_amount は通貨の基本単位（円・ドル）の整数で、
                通貨は years[].currency（ISO 4217。外貨建て開示の会社は USD など）。percent は %（1 = 1%）、
                percentage_points は % ポイント、times は倍、days は日、currency_per_share は1株当たり、shares は株、persons は人です。
                トップの currency は全年度が同じ通貨のときだけ値があり、混在すると null です。
                要因（*_impact / *_effect）は和が親の前年差に一致する向きの符号です（買掛金・DPO・有利子負債は前期 − 当期）。
                銀行業・証券・保険は interest_bearing_debt / net_cash / net_de / nopat / nopat_margin / invested_capital_turnover と、
                ネットキャッシュ前年差（net_cash_change / debt_change_impact）が null です。
                roic は証券・保険で null、銀行業では RORA です。
                ROE・ROIC の前年差の要因分解は持ちません。
                銀行業の事業利益は業務純益（= operating_profit）で、同じ3項目に 経常収益差 / 業務粗利益率（業務粗利益 ÷ 経常収益）差 /
                営業経費差 が入り、和が前年差に一致します。両期の経常収益・業務粗利益・営業経費が揃わない年は前年差が null です。
                """,
            method: "GET",
            path: "/v1/companies/{code}/waterfall",
            feature: "waterfall",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 6103）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "years",
                    location: .query,
                    type: .integer,
                    description: "取得年数",
                    required: false,
                    defaultValue: .int(Api.financialsYearsDefault)
                ),
            ],
            instructions: """
                Waterfall（Summary + 前年差・要因分解）。水準値だけなら get-financials で足りる。
                格納済みデータのみ。未集計は 404、DB 非接続は 503。
                例: GET /v1/companies/6103/waterfall?years=5
                """
        ),
        ApiSkill(
            id: "get-breakdown",
            name: "報告セグメント・地域別売上内訳",
            description: """
                有価証券報告書から報告セグメント別（segment）、地域別売上高、従業員数、
                有利子負債（interest_bearing_debt）を取得します（格納済みデータのみ）。
                対象は取り込み済みの上場企業です。doc_id を省略すると最新の有価証券報告書を使用します。
                axis は segment（既定）/ geography /
                interest_bearing_debt に対応。旧 axis=employees は廃止（404）。旧 axis=goodwill は廃止（404）。旧 axis=product_service は廃止（404）。axis=fixed_assets も廃止（404）。
                segment はセグメント情報の報告セグメント表（segment-v3）。行に segment_key・prefix・
                segment_basis（business / geographic）が付きます。
                axis=geography と、segment_basis=geographic の行には、地理タグ geo（kind / keys / parent / base / except /
                reason）が付くことがあります。ラベルは開示どおりで、geo は地図や年度間の比較のための裏側の情報です。無い行はキーごと省きます。
                行のセルは開示があるキーだけ出します: external_sales / profit / prior_year_external_sales。
                prior_year_external_sales は、この書類の前期列にある、この書類の区分での前期の外部売上です
                （再編後の区分で読むので、前期の書類が出した値とは違うことがあります）。前期列を読めた書類の行だけに付きます。
                セグメント別の設備投資・固定資産増加額、セグメント資産、持分法投資残高は持ちません。
                各セルは {value, basis, source, decimals?}。value は XBRL の tagged 円そのもので丸めません。
                行の amount / profit / flow は出しません。旧 axis=capex と flow / flow_metric は廃止（404）。
                セグメント+調整と連結のずれが丸め幅（0.5×10^(-decimals)×加算行数）以内なら差額行は出さず
                rounding_gaps に生値だけ残します。幅を超えたずれだけ row_kind=difference です。
                sales_basis は external / external_including_other_revenue / intersegment_inclusive / bank / insurance。
                bank は銀行の業務粗利益（経常収益ではない）を external_sales のセルに載せた書類で、報告セグメントの行が揃い、行の和が連結の業務粗利益に一致するときだけ出します。
                external_including_other_revenue は、外部顧客への売上高にその他の収益（顧客との契約以外の源泉）を
                足した計を external_sales に載せた書類です（計の連結値が連結売上高に一致するときだけ）。
                segment_structure は single / multiple（判定できないときは出しません）。単一セグメントの会社は
                事業名の 1 行、事業名が取れないときは連結合計又は会社合計（row_kind=EntityTotal）の行だけを返します。
                設備投資等の概要は overview ブロック（セグメント行とは別）。
                過去の年度は doc_id を指定して引く（年次推移のエンドポイントは廃止）。
                開示があるセルだけ、payload にそのセルの分母（denominator / denominator_tag）が付き、行の値が無いところはキーごと省略。
                旧 axis=equity_method_investments / segment_assets は廃止（404）。
                90%省略の1行は disclosure_basis=dominant_90pct。報告セグメント以外の事業を重要性が乏しいとして
                省略している書類は disclosure_basis=other_segments_omitted（開示された 1 つだけを返します）。関連情報の省略は same_as=segment（値は複製しません）。
                数値タグとセグメント fact から解決します。合計のみの開示は分母だけの行になります。
                interest_bearing_debt は社債・借入金とリース負債を1表にした有利子負債です。
                行は名前付きセル opening（期首残高）/ closing（期末残高）、
                source（balance_sheet / borrowings_schedule / lease_note / financials_bank_components）、maturity_class（current / non_current / null。
                BS 科目・注記の流動/非流動・明細表の区分名や区分見出しから取るだけで計算しません。
                区分の分からないリース行の label は開示どおりで「（流動）/（非流動）」を付けません）、
                source_tag（値を読んだ XBRL 要素のローカル名。BS 行は科目の要素名（例 BorrowingsCLIFRS）、
                明細表・注記の行は読んだ表の TextBlock 要素名（例 AnnexedConsolidatedDetailedScheduleOfBorrowingsTextBlock）。
                名前空間・URI は付きません。会社拡張要素は提出どおりの名前で会社間で比較できません。合計行は null）。
                証券業の営業上の借入（信用取引借入金・有価証券担保借入金・現先取引借入金）は合計に入れず、
                in_total=false・excluded_reason=scope_differs の行として残します。
                各行の in_total が true の行だけが合計に入ります（合計行の closing = in_total 行の closing の和）。
                全行を足さないでください。BS と明細表の両方の値を行として残し、数えない方は in_total=false です。
                in_total=false の行の excluded_reason は duplicate_of_balance_sheet / scope_differs /
                non_interest_bearing / other_table のいずれかで、in_total=true の行は null です。
                paired_row_index はその除外行が対応する数える行の rows 配列の添字（0 始まり、決まらなければ null）です。
                BS 科目が明細表の複数行を含む（入れ子）ときは BS 科目を数え、明細表の行はその内訳として
                category_group（親の BS 科目名）/ category（内訳名）を持ちます。親行は category_group が自分の名前、category が null です。
                流動と非流動の親が同じ名前だと category_group での集計は両方の内訳をまとめるので、正確な親は paired_row_index で引いてください。
                連結がある会社は連結だけ、無い会社は単体だけです。
                denominator は同じ財務諸表の BS 有利子負債（リース含む、コードが分類した科目だけ）です。
                BS にリース科目が無く注記または明細表のリースを分母に足すときは warnings に
                interest_bearing_debt_lease_denominator_from_notes が付きます（404 にはしません）。
                要確認（needs_review）の行は出しません。行があるのに needs_review で出さないときは
                404 reason unknown（メッセージは「公開していません」。未算出の reason 無し 404 とは別）です。
                金額（amount / denominator / 各セル）は基本単位で、応答の unit（currency_amount）と
                currency（ISO 4217）が単位です。
                IFRS の区分に合計科目が無いときは区分合計が最上位の行の和で、denominator_tag は要素名を + でつなぎます。
                旧 axis=property_plant_equipment / goodwill_and_intangibles は廃止（404）。
                旧 axis=capex は廃止（404）。設備投資は get-financials の capital_expenditures
                （キャッシュ・フロー計算書の支出）だけで、セグメント別は持ちません。
                geography の行は、地域ごとの情報に資産の表があり当期・単位・向きが確定できる書類だけ、セル assets
                （地域の有形固定資産／非流動資産、円。行に値が無いところは null）を持ちます。payload の assets は分母
                （denominator / denominator_tag。table_total は表の合計、row_sum は地域の和）、assets_metric は
                property_plant_equipment（有形固定資産）/ noncurrent_assets（IFRS の非流動資産）です。開示が無ければキーを出しません。
                内訳が取得できない場合は 404 とともに reason が返ることがあります（reason 無しの 404 は単に未取り込み）。
                公開 reason は domestic_dominant_90pct / no_overseas_sales / region_not_disclosed / no_country_over_10pct / domestic_immaterial_overseas / not_found / unknown のみ。
                axis=geography: domestic_dominant_90pct（本邦の外部顧客への売上高が連結売上高の90%超のため省略。国内中心）、
                no_overseas_sales（本邦以外の外部顧客への売上高が無い。国内のみ）、
                region_not_disclosed（顧客の地域別に売上・収益を把握することが困難なため記載していない。銀行など）、
                no_country_over_10pct（売上高の一国に係る金額が連結売上高の10%を超える国がないため記載を省略。国内の割合は述べない）、
                domestic_immaterial_overseas（本邦以外の顧客・所在資産に重要性が乏しいため記載を省略。割合は述べない。日本は100%以下）、
                not_found（地域別情報の開示が無く、上の省略文も無い）、unknown（抽出失敗・要再調査）。
                決定論軸: not_found（セグメント別内訳が非開示）。
                axis=interest_bearing_debt: not_found（有利子負債の開示が無い）、
                unknown（行はあるが公開していない。未算出ではない）。銀行は financials_bank_components 行。
                """,
            method: "GET",
            path: "/v1/companies/{code}/breakdown",
            feature: "breakdown",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 6758）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "doc_id",
                    location: .query,
                    type: .string,
                    description: "書類ID（省略時は最新の有価証券報告書）",
                    required: false
                ),
                ApiSkillParameter(
                    name: "axis",
                    location: .query,
                    type: .string,
                    description: "内訳の軸（segment / geography / interest_bearing_debt。省略時 segment）",
                    required: false,
                    defaultValue: .string(breakdownAxisSegment)
                ),
            ],
            instructions: """
                Breakdown（報告セグメント/地域別売上、有利子負債の構造化）。
                旧 axis=employees は廃止（404）。従業員数の合計は financials の employees。
                格納済みデータのみ。未算出は 404、DB 非接続は 503。
                例: GET /v1/companies/6758/breakdown?axis=segment
                例: GET /v1/companies/6758/breakdown?axis=geography
                """
        ),
        ApiSkill(
            id: "get-segment-waterfall",
            name: "報告セグメントの年次推移",
            description: """
                報告セグメント（segment 軸）の複数年を新しい順に返します（既定 5 年）。
                series[] が事業ごとの並びで、points[] は年ごとの external_sales（外部売上）・
                prior_year_external_sales（その年の書類の前期列の値）・profit（利益）を円の数値で持ちます。
                開示がない値は 0 ではなく null です。年ごとの書類番号（doc_id）は years[] に 1 回だけ載せます。
                prior_year_external_sales はその書類の区分で読み直した値なので、前年の書類が出した値と違うこと
                （組み替え）があります。年のつなぎはしないので、再編・改名で segment_key が変わると別の系列になり、
                null は事業の終了や急成長を意味するとは限りません。
                detail=full を付けると、years[] に各年の行（get-breakdown?axis=segment と同じ形。出所のタグなどを含む）も返します。
                """,
            method: "GET",
            path: "/v1/companies/{code}/waterfall/segment",
            feature: "breakdown",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 6758）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "years",
                    location: .query,
                    type: .integer,
                    description: "取得年数",
                    required: false,
                    defaultValue: .int(Api.financialsYearsDefault)
                ),
                ApiSkillParameter(
                    name: "fiscal_year",
                    location: .query,
                    type: .string,
                    description: "単年（YYYY または fy_end。付けると years より優先。未取り込みなら 404）",
                    required: false
                ),
                ApiSkillParameter(
                    name: "detail",
                    location: .query,
                    type: .string,
                    description: "full を指定すると各年の行と出所も返す（省略時は返さない）",
                    required: false
                ),
            ],
            instructions: """
                単年の表は get-breakdown?axis=segment。格納済みデータのみ。未算出は 404、DB 非接続は 503。
                years の範囲は最新の年から数えた会計年度です。needs_review の書類など公開できない年は years[] に入りません。
                例: GET /v1/companies/6758/waterfall/segment
                例: GET /v1/companies/6758/waterfall/segment?fiscal_year=2026
                """
        ),
        ApiSkill(
            id: "get-geography-waterfall",
            name: "地域別売上の年次推移",
            description: """
                地域別売上（関連情報「地域ごとの情報」）の複数年を新しい順に返します（既定 5 年）。
                各年の regions[] は開示のラベル（label）と正規化した region コード（japan / north_america /
                united_states / americas / latin_america / europe / asia / china / oceania / middle_east / africa /
                overseas / other。複合ラベルは asia+oceania のように + でつなぐ。辞書に無いラベルは null）と値（円）。
                地域の切り方が年で変わる会社のために、年ごとに comparable_group（同じ値の年どうしは比べられる）と
                comparable_regions[]（その塊の共通の区分に寄せた region・members・値）を付けます。
                塊をまたぐ年は line_cut（その年と前年の間で線を切る）が true。うち内数・調整行は含めません。
                地域の行が無い年（省略・same_as）は応答に出さず、サーバ側で補完しません。値は円そのもので丸めません。
                """,
            method: "GET",
            path: "/v1/companies/{code}/waterfall/geography",
            feature: "breakdown",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 7203）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "years",
                    location: .query,
                    type: .integer,
                    description: "取得年数",
                    required: false,
                    defaultValue: .int(Api.financialsYearsDefault)
                ),
                ApiSkillParameter(
                    name: "fiscal_year",
                    location: .query,
                    type: .string,
                    description: "単年（YYYY または fy_end。付けると years より優先。未取り込みなら 404）",
                    required: false
                ),
            ],
            instructions: """
                単年の表は get-breakdown?axis=geography。格納済みデータのみ。未算出は 404、DB 非接続は 503。
                直近の有報の状態は 200 の latest_status（ok / 省略の理由 / same_as_segment＝セグメント情報に同じとして省略 / unavailable）と、404 の reason で返す。
                years の範囲は最新の年から数えた会計年度です。範囲内で地域別が無い年は years[] に入れず、
                missing_years[]（fy_end / fiscal_year / doc_id / sales＝連結売上高）に出します。
                例: GET /v1/companies/7203/waterfall/geography
                例: GET /v1/companies/7203/waterfall/geography?fiscal_year=2026
                """
        ),
        ApiSkill(
            id: "get-statement",
            name: "財務諸表（BS/PL/CF/SS）完全正規化",
            description: """
                有価証券報告書から貸借対照表・損益計算書・キャッシュ・フロー計算書・持分変動計算書
                （株主資本等変動計算書）を、企業間の科目統一を試みずそのまま構造化して返します
                （格納済みデータのみ）。Summary/Waterfall の絞り込んだ ~20指標とは異なり、開示された
                全項目（企業拡張タグ含む）を返します。持分変動計算書は合計列のみ（資本構成員別の
                行列展開はしない）。対象は上場企業（日経225は ingest の処理順の優先のみ）。doc_id を省略すると最新の
                有価証券報告書を使用します。EPS・BPS・発行済株式数は別ツール get-shares の対象。
                値は基本単位（円・ドル）で、年度の currency（ISO 4217）が通貨です。行の unit は
                currency_amount / currency_per_share / shares（読めない単位は null）です。
                """,
            method: "GET",
            path: "/v1/companies/{code}/statement",
            feature: "statement",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 7203）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "doc_id",
                    location: .query,
                    type: .string,
                    description: "書類ID（省略時は直近 years 件の有価証券報告書）",
                    required: false
                ),
                ApiSkillParameter(
                    name: "years",
                    location: .query,
                    type: .integer,
                    description: "取得年数",
                    required: false,
                    defaultValue: .int(Api.statementYearsDefault)
                ),
            ],
            instructions: """
                Statement（BS/PL/CF/SS の全項目正規化）。絞り込んだ主要指標だけなら get-financials。
                対象は上場企業（日経225は ingest の処理順の優先のみ）。格納済みデータのみ。未抽出は 404、DB 非接続は 503。
                表示順（order）は有価証券報告書の presentation linkbase 通り（取得できないタグはタグ名
                アルファベット順へフォールバック）。BS/CF の各行には区分（section: assets/liabilities/
                net_assets、operating/investing/financing）が付く場合がある（複数区分にまたがる合計行は
                null）。PL/SS の行には section を付けない。SS（changes_in_equity）は合計列のみ。
                各行の is_total は計算リンクベース由来で、true の場合 components（構成タグと weight。
                +1=加算、-1=控除）から二重計上せず合計を検算・再構成できる（複数区分にまたがる
                グランドトータル行も components は取得できる）。US-GAAP 連結は HTML 経路のため
                is_total はラベル規則、components はキヤノン型（合計直後の内訳が親と一致）のみ。
                例: GET /v1/companies/7203/statement?years=3
                """
        ),
        ApiSkill(
            id: "get-shares",
            name: "株式",
            description: """
                有価証券報告書の主要な経営指標等の推移から、直近5期の EPS（1株当たり当期純利益）・希薄化後 EPS・
                BPS（1株当たり純資産）・発行済株式総数を取得します（格納済みデータのみ）。
                対象は上場企業。doc_id を省略すると最新の有価証券報告書を使用します。
                応答は {code, doc_id, currency, history[]}。1株当たり金額の通貨は currency（ISO 4217）です。
                history は最新年度が先頭で、years_ago（0〜4）・eps・diluted_eps・bps・issued_shares を持ちます
                （開示の無い値は null。潜在株式が無い会社の diluted_eps など）。
                EPS・希薄化後 EPS・BPS は連結、issued_shares は提出会社の推移表の値です（千株単位のため最新年度以外は
                千株未満が丸められる。最新年度は【株式の総数等】の正確な値）。
                continuing_eps / discontinued_eps / continuing_diluted_eps / discontinued_diluted_eps は IFRS で
                継続事業・非継続事業別の EPS を損益計算書に開示している会社だけにあり、損益計算書にある当期・前期
                （years_ago 0・1）の2期分だけです。
                値は取得した有報の推移表の値で、株式分割・併合の遡及修正は、その後に提出された有報から反映されます。
                推移表を取り込む前の書類は、最新年度（years_ago 0）の1件だけです。
                取得できない場合はエラー応答とともに reason が返ることがあります
                （reason 無しは単に未取り込み。404）。
                not_found（当該書類に開示・XBRLタグが見つからない＝正当な欠測）。
                """,
            method: "GET",
            path: "/v1/companies/{code}/shares",
            feature: "shares",
            parameters: [
                ApiSkillParameter(
                    name: "code",
                    location: .path,
                    type: .string,
                    description: "銘柄コード（例: 7203）",
                    required: true
                ),
                ApiSkillParameter(
                    name: "doc_id",
                    location: .query,
                    type: .string,
                    description: "書類ID（省略時は最新の有価証券報告書）",
                    required: false
                ),
            ],
            instructions: """
                Shares（EPS・希薄化後 EPS・BPS・発行済株式総数、有報の記載そのまま）。格納済みデータのみ。
                未算出は 404（reason 無し）、非開示は 404 + reason（not_found）、
                DB 非接続は 503。
                例: GET /v1/companies/7203/shares
                """
        ),
        ApiSkill(
            id: "get-feed-updates",
            name: "開示更新フィード",
            description: """
                直近に提出された上場企業の有報・半期報告書などの書類を、提出日時の新しい順で返します（既定は直近90日・最大10件）。
                件数は当日（total.day）と直近1週間（total.week）。銘柄横断の更新情報です。
                1 社の書類一覧は get-filings を使ってください。
                """,
            method: "GET",
            path: "/v1/feed/updates",
            feature: "feed",
            parameters: [
                ApiSkillParameter(
                    name: "limit",
                    location: .query,
                    type: .integer,
                    description: "返却件数（最大 \(Api.feedLimitMax)）",
                    required: false,
                    defaultValue: .int(Api.feedLimitDefault)
                ),
                ApiSkillParameter(
                    name: "days",
                    location: .query,
                    type: .integer,
                    description: "items の窓（日。最大 \(Api.feedDaysMax)。省略時 \(Api.feedUpdateDaysDefault)。total.week は常に直近7日）",
                    required: false,
                    defaultValue: .int(Api.feedUpdateDaysDefault)
                ),
                ApiSkillParameter(
                    name: "doc_type",
                    location: .query,
                    type: .string,
                    description: "書類種別（カンマ区切り。120 有報 / 130 訂正有報 / 140 四半期 / 160 半期。省略時 120,160）",
                    required: false,
                    defaultValue: .string(Api.feedDefaultDocTypes.joined(separator: ","))
                ),
            ],
            instructions: """
                Feed Update。sync 済み `edinet_documents` の上場提出（証券コード末尾 0。00000 は除く）のみ。
                items はクエリ days 窓を新しい暦日から limit 件埋める（既定 90 日・10 件）。同日が残り枠を超えるとその日から安定サンプリングする。
                `date` は集計した UTC 暦日。`total.day` はその日、`total.week` は直近7日の上場提出件数（limit で切る前。days とは独立）。
                空でも 200（items=[]）。DB 非接続は 503。ライブ EDINET へはフォールバックしない。
                RSS は静的フィード（https://feed.yuholab.com/blue-ticker/edinet-filings.xml。日次 19:15 JST・ヘッドラインと会社アイコン URL のみ・有報 120 と半期 160。直近7日分と最新10件）。REST が契約の正。
                例: GET /v1/feed/updates?days=90&limit=10
                例: GET /v1/feed/updates?doc_type=120（有報だけ）
                """
        ),
    ]
}

/// ID で 1 件取得。未知 ID は nil。
public func apiSkill(id: String) -> ApiSkill? {
    apiSkillsCatalog().first { $0.id == id }
}

// MARK: - JSON 投影（REST）

/// `GET /v1/skills` 一覧応答。
public func apiSkillsListJSON() -> [String: Any] {
    [
        "schema_version": apiSkillsSchemaVersion,
        "overview": """
            有報LAB API（REST）の能力カタログ。各 skill は「いつ使うか／どう呼ぶか」の案内。\
            詳細は GET /v1/skills/{id}。格納系は未集計 404・DB 非接続 503。
            """,
        "skills": apiSkillsCatalog().map { apiSkillSummaryJSON($0) },
    ]
}

/// `GET /v1/skills/{id}` 詳細応答。
public func apiSkillDetailJSON(_ skill: ApiSkill) -> [String: Any] {
    var json = apiSkillSummaryJSON(skill)
    json["schema_version"] = apiSkillsSchemaVersion
    json["parameters"] = skill.parameters.map { apiSkillParameterJSON($0) }
    json["instructions"] = skill.instructions
    return json
}

private func apiSkillSummaryJSON(_ skill: ApiSkill) -> [String: Any] {
    var json: [String: Any] = [
        "id": skill.id,
        "name": skill.name,
        "description": skill.description,
        "method": skill.method,
        "path": skill.path,
        "feature": skill.feature,
    ]
    return json
}

private func apiSkillParameterJSON(_ parameter: ApiSkillParameter) -> [String: Any] {
    var json: [String: Any] = [
        "name": parameter.name,
        "in": parameter.location.rawValue,
        "type": parameter.type.rawValue,
        "description": parameter.description,
        "required": parameter.required,
    ]
    switch parameter.defaultValue {
    case .int(let value):
        json["default"] = value
    case .string(let value):
        json["default"] = value
    case nil:
        break
    }
    return json
}
