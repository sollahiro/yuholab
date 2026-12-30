# REST API 互換ポリシー（段階 A）

自社向け REST 本線化（段階 A）の契約ルール。いまはゆるく運用する。

構想全体は `docs/public-api.md`（段階 B）。段階 A の契約は本ファイルと `api-auth.md` / `architecture.md`。内部の Neon `cache_version` / read 床は本ポリシーの対象外（`.agents/rules/versioning.md`）。

## 原則

1. **普段は追加中心** — 既存クライアントが知らなくてよいフィールド・エンドポイントの追加は互換
2. **たまってから明示付きで再編** — 削除・改名・型変更・意味変更はまとめて行い、breaking として版を上げる
3. **契約の正は REST** — 互換判断も REST 応答を基準にする

## 互換対象（段階 A）

| 対象 | 段階 A の扱い |
|---|---|
| 成功レスポンス JSON のフィールド（形・型・意味） | **厳格な互換対象** |
| URL パスの大きな再編 | breaking 時のみ `/v2` 等（下記） |
| クエリ名、HTTP ステータスの意味、エラーボディ形 | **努力目標**（意図なく壊さない。厳格対象外） |

## 互換 / breaking の判定

| 変更 | 分類 | 対応 |
|---|---|---|
| フィールド・エンドポイントの追加 | 互換 | `schema_version` 据え置き可。changelog に一言 |
| フィールドの削除・改名 | breaking | 該当契約の `schema_version` を上げる |
| 型の変更（例: number → string） | breaking | 同上 |
| 意味の変更（例: 千円→円、定義変更） | breaking | 同上（形が同じでも breaking） |
| 値の追加（enum 的な文字列の新値） | 原則互換 | 未知値を落とさず無視できるクライアントを推奨 |
| ルートの統廃合・リソース切り直し | breaking（大きい） | URL メジャー（`/v2`）を検討 |

## バージョンの出し方

### 応答 `schema_version`（主）

- 契約ごと（financials 等）に独立採番する整数
- **フィールド単位の breaking** では、影響する契約の `schema_version` だけを上げる
- URL は `/v1` のままでよい
- 現行値の定義箇所例: `Api.financialsSchemaVersion`（`Sources/BlueTicker/Constants/Api.swift`）

### URL メジャー（例外）

- パス構造の再編など、`schema_version` だけではクライアント切替が分かりにくいときに使う
- 普段のフィールド再編では使わない

### 移行の望ましい形（必須ではない）

breaking 再編時は可能な範囲で:

1. 新旧キーをしばらく併存（この間は互換として扱えることが多い）
2. changelog で旧キー廃止予定を書く
3. 旧キー削除時に `schema_version` を上げる

段階 A では固定の「N 日 / N リリース併存」は定めない。

## 対象外・混同しないもの

| もの | 理由 |
|---|---|
| Neon `cache_version`（`fin-vN` 等）・min servable 床 | ingest / 配信世代の内部制御。公開契約に漏らさない |
| `blueTickerVersion`（配布物バージョン） | CLI / キャッシュ用。REST `schema_version` とは独立 |
| 旧 `edinet_xbrl_facts`（数値 RAW 投影） | 削除済み。配信は生 XBRL から再導出 |

## 変更時の運用（段階 A）

- breaking なら該当 `schema_version` 定数を上げ、PR / コミットで分かるようにする
- 互換追加も含め、契約に触る変更は短いメモを残す（PR 説明または関連 docs）

## 変更メモ（段階 A）

- Notes の `lease_liabilities` / `borrowings_schedule` を REST / MCP / skills / `--note-types` / ingest から外した（breaking。`apiSkillsSchemaVersion` 4）。未知 note_type と同じ 404（reason 無し、retired breakdown 軸と同型）。パーサは残し、有利子負債の正本は breakdown 軸 `interest_bearing_debt`。`fin-vN` / `breakdown-interest-bearing-debt-v2` / 組立指紋は据え置き。
- Notes の `property_plant_equipment_schedule` / `goodwill_and_intangibles` を同じ形で外し、breakdown 軸 `property_plant_equipment` / `goodwill_and_intangibles` を追加した（breaking。`apiSkillsSchemaVersion` 5）。軸の行は種類別の正味帳簿価額（`amount`・`source_tag`）、小計は `row_kind=subtotal`。日本基準の `available_via_statement` に当たる reason は breakdown に無く、`not_found` になる。job-03（notes-heavy）は廃止。
- `GET /v1/companies/{code}/statement/notes`（MCP `get_statement_notes`）を廃止し、`GET /v1/companies/{code}/shares`（MCP `get_shares`）を追加した（breaking。`apiSkillsSchemaVersion` 6）。shares は {code, doc_id, items}（key = `eps` / `diluted_eps` / `bps` / `issued_shares`）。旧パスは常に 404。資本金・資本準備金・推移の表は公開も取り込みもしない（新規行は期末の発行済株式総数だけ）。`notes-issued-shares-and-capital-v1`・組立指紋・`fin-vN`・`company_statement_notes` のテーブルは据え置き（期末値は不変のため再 ingest・再組立を起こさない）。Feed Trend の tool 名は `get_shares`（Worker は旧名も受ける）。
- shares に IFRS の継続事業・非継続事業別 EPS（key `continuing_eps` / `discontinued_eps` / `continuing_diluted_eps` / `discontinued_diluted_eps`）を足した（互換追加。同じ書類の格納済み statement から取る）。statement の IFRS 1株当たり利益の行の `label` を標準タクソノミの冗長ラベルにした（値・行数は不変。`statement-v3` は据え置き、旧行は該当 code の再取り込みで直す）。
- breakdown に軸 `segment`（報告セグメント表）を足し、`product_service` を関連情報・収益分解の製品表だけにした（意味変更は breaking。`apiSkillsSchemaVersion` 7、`breakdown-product_service-v2`、`breakdown-segment-v1`、`breakdown-geography-v14`）。任意フィールド `segment_basis` / `disclosure_basis` / `same_as` / `employees_join` は互換追加。報告セグメント facts を geography にコピーしない。旧 `product_service` の `xbrl_facts` 行は再 ingest で `segment` へ移す。
- breakdown 軸 `goodwill` を名前付きセル opening / closing / amortization / impairment に変え、`goodwill_amortization` を REST / MCP / skills から外した（breaking。`apiSkillsSchemaVersion` 8、`breakdown-goodwill-v3`、read 床 3）。旧 amount 行は再 ingest まで 404。`fin-vN` / `screen-vN` は据え置き。セル分母の `status`（`disclosed` / `none_disclosed`）と行の `in_total` は v3 の配信前に足した（同じ schema 8 のまま）。
- 金額を全エンドポイントで通貨の基本単位（円・ドル）に揃え、単位を応答に載せた（breaking。`apiSkillsSchemaVersion` 9、financials / waterfall `schema_version` 3、statement 2、screen snapshot 2）。financials / waterfall は百万円の小数を基本単位の整数にし、トップの `unit` を `units`（キー → 単位コード）に替え、`years[].currency`（ISO 4217）を足した（`fields` で絞っても残る）。トップの `currency` は全年度が同じ通貨のときだけ値を持つ。waterfall の `dso_change_impact` / `dio_change_impact` / `dpo_change_impact` は `ccc_dso_effect` / `ccc_dio_effect` / `ccc_dpo_effect` に改名した（日。和が `ccc_change` になる向き）。statement の行 `unit` は unitRef（JPY / JPYPerShares / yen）から単位コードへ、年度に `currency`。shares の行 `unit` は `currency_per_share` / `shares`、トップに `currency`。screen は sales / cfo / fcf を円で返し、`*_min` / `*_max` も円で受ける。breakdown は互換追加で `currency` と `unit`（employees は persons）。単位コードは `currency_amount` / `currency_per_share` / `shares` / `persons` / `percent` / `percentage_points` / `times` / `days`（`AmountUnit.Code`）。格納値（`company_financials` / `screen_index` は百万円のまま）と `fin-vN` / `screen-vN` は据え置き、変換は read 時だけ。外貨建て開示（6269 の USD）は通貨を持つ前の格納行が JPY と読まれるので、該当 code の再取り込みで直す。
- financials / waterfall の `roe` の分母を期末の純資産合計から期末の親会社持分に替えた（意味変更で breaking。`schema_version` 4、`fin-v23`）。親会社持分は本表の親会社の所有者に帰属する持分（IFRS / US-GAAP）、無ければ純資産合計 − 非支配株主持分 − 新株予約権（日本基準）。`financial_leverage` も総資産 ÷ 親会社持分にし、`roe` = `net_margin` × `asset_turnover` × `financial_leverage` を保つ。期末値のまま（有報の期首・期末平均とは揃えない）。screen の `roe` は financials から投影するので同じ定義になる（screen snapshot の版は据え置き）。あわせて、外貨建て開示の邦貨併記（同じタグ・同じ期に USD と JPY の fact）で円の参考値を採っていた誤りを直し、開示通貨の値を採る（6269 の `bps` は 3,327.57 → 21.26 ドル）。
- financials / waterfall の `capex` を設備投資等の概要の総額（発生ベース）から CF 本表の固定資産の取得による支出（キャッシュベース）に替え、`depreciation`（CF 本表の営業CFの減価償却費）を足した（意味変更で breaking。`schema_version` 6、`fin-v26`）。capex は有形固定資産・無形固定資産（合算行・ソフトウェア）・投資不動産・探鉱・評価資産と開発・生産資産の取得に、賃貸・レンタル・リース用資産の取得を足す。賃貸・リース用資産の取得は投資CF・営業CFのどちらに載っていても足す。長期前払費用・使用権資産・除却による支出・リース債権／リース投資資産（ファイナンス・リース）は含めない。depreciation は IFRS では使用権資産の減価償却を含む。リースや割賦で取得した資産は CF に出ないので、概要の総額より小さくなる会社がある。過去の年度は再 ingest で同じ基準に揃える。
- waterfall から ROE・ROIC の前年差の要因分解（`roe_delta` / `roe_net_margin_effect` / `roe_asset_turnover_effect` / `roe_leverage_effect` / `roic_delta` / `roic_margin_effect` / `roic_turnover_effect`）を外した（breaking。financials / waterfall `schema_version` 5）。ROE のデュポン3要素 `net_margin` / `asset_turnover` / `financial_leverage`（期末の親会社持分。積が `roe`）は残す。ROE・ROIC は期末値で、マイナスの年もそのまま返す（有報が「−」の年も計算値）。格納行のキーは read 時に落ちるので `fin-vN` は据え置き、再 ingest は不要。
- blt-server 内蔵の MCP（ルートパス `POST /`）と Feed Trend（`GET /v1/feed/trend`・origin からの匿名カウンター送信・`workers/feed-trend`）を廃止した（breaking。`apiSkillsSchemaVersion` 10）。どちらも 404。`/v1/skills` の各 skill から `mcp_tool` を外し、`get-feed-trend` を消した。公開コネクタ（HAPIS `mcp/`）は REST を呼ぶので影響しない。
- `GET /v1/companies/{code}/breakdown?axis=research_and_development` を廃止した（breaking。`apiSkillsSchemaVersion` 11）。常に 404。`/v1/skills` の axis 一覧から外し、ingest の `breakdowns-rd` と本文総額の Jev を削除した。`/financials` の `rd` は別の抽出で、そのまま返る。HAPIS では非公開の軸だったので公開コネクタに影響しない。
- breakdown `axis=geography` の 404 reason に `domestic_dominant_90pct`（本邦の外部顧客への売上高が 90% 超のため省略）と `no_overseas_sales`（海外売上なし）を足した（値の追加なので互換。`apiSkillsSchemaVersion` は 11 のまま）。どちらでもない欠測は従来どおり `not_found`。
- breakdown `axis=segment` の行に、報告セグメント表のセル `segment_assets` / `flow`（`flow_metric`）/ `equity_method_investments` と、payload のセルごとの分母を足した（互換追加。`breakdown-segment-v2`）。`axis=equity_method_investments` は廃止し常に 404（breaking。`apiSkillsSchemaVersion` 12）。HAPIS では非公開の軸だったので公開コネクタに影響しない。
- breakdown の `axis` 省略時の既定を `product_service` から `segment` に変えた（意味の変更なので breaking。`apiSkillsSchemaVersion` 13）。`axis` を明示しているクライアントには影響しない。
- breakdown `axis=geography` の行にセル `assets`（地域ごとの有形固定資産／非流動資産）と、payload の `assets`（分母）・`assets_metric`（`property_plant_equipment` / `noncurrent_assets`）を足した（互換追加。開示の無い書類はキーを出さない。`apiSkillsSchemaVersion` は 14 のまま）。
- breakdown `axis=property_plant_equipment` / `goodwill_and_intangibles` を廃止して常に 404 にし、`axis=fixed_assets` に統合した（breaking。`apiSkillsSchemaVersion` 14、`breakdown-fixed-assets-v1`）。行に `asset_class`（`property_plant_equipment` / `intangible_assets`）、payload に同名キーで区分ごとの合計を持つ。日本基準は連結 BS の内訳科目から返す（旧2軸は IFRS だけで日本基準は `not_found` だった）。HAPIS では非公開の軸だったので公開コネクタに影響しない。
- breakdown の軸 `capex` を廃止して常に 404 にし、報告セグメント軸 `segment` へ統合した（breaking。`apiSkillsSchemaVersion` 15、`breakdown-segment-v3`、read 床 3）。行は `segment_key` とセル `{value, basis, source, decimals?}`（`external_sales` / `profit` / `segment_assets` / `capital_expenditures` / `noncurrent_asset_additions`）。`flow` / `flow_metric` は出さない。値は XBRL の tagged 円そのもので丸めない。セグメント+調整と連結のずれが丸め幅（`0.5 × 10^(-decimals) × 加算行数`）以内なら差額行は出さず `rounding_gaps` に生値だけ残す。幅を超えたずれだけ `row_kind=difference`。`GET /v1/companies/{code}/waterfall/segment` を追加。`fin-vN` / `screen-vN` は据え置き。
- 報告セグメント年次は `GET /waterfall/segment` 1 本にした（breaking。`apiSkillsSchemaVersion` 16）。`years`（既定 5、新しい順）と `fiscal_year`（単年）。各年は `segments` / `adjustment` / `consolidated` / `difference`。つなぎは行の `prior`（`connect` / `rename` / `reorg` / `break` と `basis`）と年の `line_cut`。`/waterfall/segment/transitions` は置かない。応答に無い年はサーバ側で補完しない。`cache_version` / ingest 範囲は変えない。
- breakdown `axis=segment` の `sales_basis` に値 `external_including_other_revenue` を足した（互換追加。`apiSkillsSchemaVersion` は 16 のまま）。外部顧客への売上高にその他の収益を足した計が連結売上高に一致する書類で、`external_sales` がその計になる。
- breakdown `axis=segment` は、単一セグメントの会社を 404 にせず返す。payload に `segment_structure`（`single` / `multiple`）を足した。事業名が取れない単一セグメントは `row_kind=EntityTotal` の行だけで、セグメント行は無い（`apiSkillsSchemaVersion` は 16 のまま。v3 は未取り込みのため版は上げない）。
- 報告セグメント年次 `GET /waterfall/segment` に、再編の組を足した（互換追加。`apiSkillsSchemaVersion` は 19 のまま）。つながなかった旧区分と新区分があれば、その年に `reorgs[]` を付ける。要素は `kind`（`merge`＝旧 2 以上・新 1、`split`＝旧 1・新 2 以上、`replace`＝旧 1・新 1、`regroup`＝複数対複数）、`from`（前年に開示された旧区分。`label` / `segment_key` / `value`）、`to`（当年の新区分）、`from_total` / `to_total`。旧→新の対応を決めるのは merge と split だけで、regroup は全行を並べて対応は決めない。新区分の行の `prior` には旧区分の `segment_key` 配列 `from` を足す（`decision` は従来どおり `reorg`）。終了・新規だけの年は `reorgs` を出さない。`key` 指定の系列には付けない。遡及後の前年値は格納していないので、新区分の前年値は返さない（`from_total` と `to_total` は別の期の値）。
- 報告セグメント年次 `GET /waterfall/segment` の年に `reorg_links[]`（`from` / `to` / `basis`: `same_key` / `name`）を足した（互換追加。`apiSkillsSchemaVersion` は 19 のまま）。旧も新も複数の再編で、移り先が分かる旧区分と新区分の組（名称は要素の一致か、3 文字以上の後ろ側の一致。語の一覧は持たず、全区分名に付く末尾と複数の区分名に出る要素を除く）。多対多で、`reorgs[]` の組をまたぐことがある。`reorgs[]` と `prior` は変えない。`same_key` / `name` は読み取り時に区分名と `segment_key` だけで決めるので再 ingest は要らない。金額で分けきれない再編（regroup を含む年）は、segment 内訳の ingest が、新しい年に同じキーの区分がない旧区分ごとに「主な移り先」を Jev で判定する（`liquid/d1.2` → 確信して選べなければ `liquid/d1.2-ultra`、各段 3 回一致・0.9。選択肢は新区分と決められない。材料は前年の有報の区分と売上・当年の区分と売上・当年の有報での前年売上の 3 つの一覧と、前年と当年の有報の再編の説明・各区分の事業と子会社の文（表は除く）。名称の似ていることは根拠にしない）。選べた旧区分は `company_segment_transitions` の `successor` 行（旧→新）、決められなかったものは `successor_review` 行に保存し、`basis=jev` の `reorg_links` を足す。モデルが選んだ旧区分は名称の対応より優先する（`prior` / `line_cut` には使わない。判定済みの旧区分は聞き直さない（「決められない」は入力・質問の版 `segmentReorgJudgeVersion` が同じものだけ。版を上げると聞き直す）。配信の経路では呼ばない。`successor*` 行は新しいサーバーのデプロイ後に書く）。金額は組み替えない。
- 報告セグメント年次 `GET /waterfall/segment` の年に `reorg_ends[]`（`from` / `basis`）、`reorg_splits[]`（`from` / `to` / `basis`。`to` は分かった行き先で空のことがある）、`reorg_basis_changed`（切り方を変えた年だけ true）を足した（互換追加。`apiSkillsSchemaVersion` は 20 のまま）。`basis` は `jev`。移り先の質問の文面は変えず、「決められない」旧区分だけ後段で理由（終了・分割・どちらでもない）を聞く。分割は新区分ごとに受け継いだかを聞き、2 区分以上が確かめられたときだけ行き先を持つ。終了は、前年の有報の区分の合計から当年の有報の前年の合計を引いた差が、終了とした旧区分の売上の合計の 95% 以上あるときだけ採る。切り方の変更は再編年に 1 回聞く。分類の版は `segmentReorgClassVersion`。新しい区分が無く旧区分だけが消えた年は、残る区分の前年の値が前年の開示と一致するとき（当年の有報に連結計があれば当年の区分と調整の合計の一致も）、読み取り時に `basis=deterministic` の `reorg_ends` を返す（モデルも再取り込みも不要）。終了・分割の旧区分は名称の対応（`reorg_links`）を出さず、金額で分けた組に含まれるときは組に分けない（このとき `reorgs[]` と新区分の `prior.from` は regroup 全体になる。`prior.decision` / `line_cut` は変えない）。保存は `company_segment_transitions` の `successor_none` / `successor_split` / `successor_basis_*` 行（schema 変更なし）。年には `reorg_flows[]`（`from` / `to` / `kind`: `continue` / `restated`（同じキーか改称で、前年の値が組み替えられた区分） / `rename` / `successor` / `split` / `group` / `absorbed`）も足した。帯を引いてよい旧→新の組だけを返す: 同じ区分の続き（同じキー・改称。再編の組がある年は、当年の有報の前年の値がある区分だけ）、モデルの移り先、分割の確かめた行き先、判定の無い merge / split / replace の組のうち旧の合計と当年の有報の前年の合計が丸め幅（0.1%）で合うもの。切り方を変えた年は続き以外を返さない。キーが変わっても区分名（記号と全角半角の違いは無視）が消えた旧区分と現れた新区分で 1 対 1 で同じで、当年の有報に前年の値がある組は `rename` か `restated`。名称の一部の一致だけの対応、regroup、終了、決められない、両端のどちらかの外部売上が 0 の組は返さない。`absorbed` は新しい区分が無く旧区分だけが消えた年で、前年の値が変わった区分が 1 つだけ、その増えた額が消えた旧区分の売上の合計と丸め幅（0.1% か 100 万円の大きい方）で合うもの（`reorgs[]` は変えない）。読み取り時に決まる。切り方を先に聞き、変えた年は「決められない」旧区分の理由を聞かない。移り先の質問を採る基準は 3 回一致・確率の中央値 0.85 に下げた（理由・行き先・切り方の質問と他の注記の判定は 0.9 のまま）。`segmentReorgJudgeVersion` は 4（版 3 以前の「決められない」は次の取り込みで聞き直す。有料の呼び出し。採用済みの行は聞き直さない）。切り方を変えた年は `reorg_links` にもモデルの対応（`jev`）を出さず、名称と同じキーの対応は残す。**書き込みの順番**: これらの値を知らないサーバーは年のつなぎとして扱い、古い取り込みバイナリは消すので、サーバーのデプロイと取り込みホストの再ビルドの後に取り込む。
- 地域別の年次推移 `GET /waterfall/geography` に `missing_years[]`（`fy_end` / `fiscal_year` / `doc_id` / `sales`）を足した（互換追加）。`years` の範囲内で地域別が無い年の連結売上高（財務取り込みの値）。`years[]` は変えない。`fiscal_year` 指定時は出さない。
- 地域別売上の年次推移 `GET /v1/companies/{code}/waterfall/geography` を追加した（互換追加。`apiSkillsSchemaVersion` は 19 のまま）。`years`（既定 5、新しい順）と `fiscal_year`（単年）。各年は `regions[]`（`label` / `region` / `value`、複合ラベルは `components`）、`comparable_group`、`comparable_regions[]`、`comparable_level`、`line_cut`。`region` は `japan` / `north_america` / `united_states` / `americas` / `latin_america` / `europe` / `asia` / `china` / `oceania` / `middle_east` / `africa` / `overseas` / `other` と、複合ラベルを `+` でつないだコード（`asia+oceania`）。辞書に無いラベルは `null`（開示ラベルのまま）。決定論の辞書だけで、Jev は使わない。地域の切り方が年で変わる会社は、隣り合う年の成分が同じ（段 1 で米国→北米・中国→アジア、段 2 で北米・中南米→米州に持ち上げて同じ）間だけを 1 つの `comparable_group` にし、`comparable_regions` は塊の全年で同じ区分キー。塊の境目の年は `line_cut=true`。うち内数・調整行は含めない。地域の行が無い年は出さない。`cache_version` と ingest 範囲は変えない。`hapis/catalog.json` には `visibility: "private"` で載せた（ゲートウェイは通すが公開 OpenAPI・skills・MCP ツールには出さず、API キーからは 404。iOS の App Attest だけ通る）。
- 報告セグメント年次 `GET /waterfall/segment` の `reorgs[]` で、regroup の分け方を広げた（互換追加）。前期列の値と旧の値が丸め幅で合わないとき（旧区分の一部が別の新区分へ移る再編）は、旧の値と新の前期値の差が 5% 以内で最も細かく分けられる組に分ける（例: U-NEXT HD 9418 の 25/08 は 通信＋エネルギー→通信・エネルギー＋金融、コンテンツ配信、店舗サービス＋業務用システム→店舗・施設）。値で分けた組には `balanced: true` を付ける（旧の行き先の大部分が分かる。金額の移動は表さない）。分けられなければ従来どおり regroup 1 組。
- `waterfall/geography` の `years` は、取れた年のうち新しい N 個ではなく、最新の年から数えた N 会計年度の範囲にした（途中の年が取れていない会社で、範囲の外の古い年を飛び飛びに出さない。例: 取れた年が 2026・2025・2022・2021 で `years=5` なら 2026・2025・2022）。`fiscal_year` 指定は従来どおり。
- `waterfall/geography` の `latest_status` / `reason` に `same_as_segment` を足した（互換追加）。直近の有報が地域ごとの情報を「セグメント情報に同じ」として省略している会社（`breakdown?axis=geography` が `same_as: segment`）。従来は `ok` だった。アプリは専用カードを出す（報告セグメント自体が地域区分の会社はセグメントカードで足りるので出さない）。
- `waterfall/geography` の応答に直近の有報の地域別の状態を足した（互換追加）。200 は `latest_status`（`ok` / `domestic_dominant_90pct` / `no_overseas_sales` / `unavailable` など）、404 は `reason`（同じ値）。年次推移は省略された年を落とすので、アプリは古い年の実データを最新のように見せないために使う（別に `breakdown?axis=geography` を取らなくて済む）。

## Codable 応答への段階移行

新規 REST エンドポイントは専用の `Codable` / `Sendable` 応答型を定義し、内部モデルから写像する。キー名は `CodingKeys` に集約する。

- Optional の自動合成 `encodeIfPresent` は nil のキーを省略する。必須 nullable キーには `encode(_:forKey:)`（Optional の nil を null として符号化）または `encodeNil(forKey:)` を使う。
- 既存の疎な保存 JSON はデコード可能なままにする。`0`・空文字・空配列・null・欠落を相互に置換しない。
- 移行前に `Spec/Contract` へ固定の JSON 期待値を追加し、キー集合・値の型・null・`fields` 射影・エラー形を該当範囲で検証する。期待値を実装の `CodingKeys` だけから生成しない。固定 JSON のキー集合と `CodingKeys.allCases` も突き合わせ、encode 漏れと期待値漏れを両方拾う。
- `FinancialsYear` は最初の移行対象。`encode(to:)` を `CodingKeys` 網羅 switch にし、直接の Codable エンコードでも全キーを出す。Summary / Waterfall の射影と REST 応答の意味は維持するため、`schema_version` / `cache_version` は変更しない。
- REST ルートと MCP の動的な封筒、Waterfall の派生値、外部 API の JSON は後続の個別移行対象とする。境界アダプターの `JSONSerialization` は残せるが、新しい応答組立を辞書へ広げない。非 Sendable 辞書を運ぶ回避策も、型付き境界への移行と一緒に除く。

## 段階 B で足す予定

- クエリ・ステータス・エラー形を厳格対象に上げるかの再検討
- `GET /v1/screen` と `GET /v1/screen/snapshot` を廃止した（breaking。どちらも private だったので skills・公開コネクタは影響なし）。`blt-ingest screen-rebuild` と `screen_index` の更新（financials ingest 後のフック）も廃止。`screen_index` テーブル自体はこの変更では削除していない（DROP は別途判断）。iOS アプリの条件検索（`Apps/BlueTicker` の ScreenSnapshot）は未対応で、別途撤去が必要。
- filing-content のセクション `segments` / `geography` / `revenue_recognition` / `major_facilities` / `research_and_development` を廃止した（breaking。`apiSkillsSchemaVersion` 17）。指定しても返らない。breakdown は XBRL から直接解決するので影響しない。DB の既存行からの削除は別途。
- `GET /v1/companies/{code}/filing-content`（skill `get-filing-content`、MCP `get_filing_content`）を廃止した（breaking。`apiSkillsSchemaVersion` 20。404）。取り込みの `filing-sections` ステージ（`--stages filing-sections` は usage エラー）、`/healthz` の `cache_versions.filing_sections*`、`status-rss` の「有報の文章」も外した。Neon の `company_filing_sections` は読まない・書かない。DROP は別PR（デプロイ後）。
- `GET /v1/companies/{code}/breakdown?axis=product_service` を廃止した（breaking。`apiSkillsSchemaVersion` 19）。常に 404（ボディ `error` は「製品・サービス別内訳は廃止しました」）。`/v1/skills` の axis 一覧から外し、ingest の `breakdowns-product_service` の段と `--axes product_service` を外した。DB の既存行は読まないだけで残る。構成は `segment`（事業別・地域別セグメント）と `geography` を使う。
- 業種ベンチマーク `GET /v1/benchmark/{group}` を追加した（互換追加。`apiSkillsSchemaVersion` は据え置き）。公開する業種グループは `industryBenchmarkPublicGroups`（現状 `bank` のみ）で、ほかは 404。`/v1/skills`・MCP・公開 OpenAPI には出さない。HAPIS カタログには `visibility: "private"` で載せる（iOS の App Attest だけが通る。比較タブ用）。反映はマージ後に `scripts/hapis-sync-catalog.sh --apply` とゲートウェイの再デプロイ。会社ごとに最新の有報 1 件、要レビュー・対象外・値なしの会社は出さない（古い書類へはさかのぼらない）。KPI は連結を優先し、無ければ提出会社。
- breakdown `axis=geography` の 404 reason と `waterfall/geography` の `latest_status` に `region_not_disclosed`（顧客の地域別に売上・収益を把握できず記載していない）と `no_country_over_10pct`（売上高の一国に係る金額が連結売上高の10%を超える国がないため記載を省略。1952・3627）を足した（値の追加なので互換。`apiSkillsSchemaVersion` は変えない）。既存の `not_found` 行は geography の `not_found` 行を消してから `--axes geography` で再分類する。
- breakdown `axis=geography` の 404 reason と `waterfall/geography` の `latest_status` に `domestic_immaterial_overseas`（本邦以外の顧客・所在資産に重要性が乏しいため記載を省略。割合は述べない。3993 PKSHA 26/09期）を足した（値の追加なので互換。`apiSkillsSchemaVersion` は据え置き）。
- breakdown `axis=geography` は、地域別の行が返せない（行が無い・省略・公開保留・`same_as`）会社でも、報告セグメントが地域別なら、その行を地域別として 200 で返す（`breakdown.source=segment`。金額は会社の所在地ごとの外部売上。行に `geo`）。従来 404 reason／空の行だったものが値になる（互換追加。`apiSkillsSchemaVersion` は据え置き）。
- breakdown `axis=fixed_assets` を廃止して常に 404 にした（breaking。`apiSkillsSchemaVersion` 21）。ingest の段と抽出コードを削除し、公開コネクタの `axis` 一覧（`hapis/catalog.json`）からも外した。格納行は本番から削除する。
- 業種ベンチマーク `GET /v1/benchmark/{group}` を廃止した（2026-12-06。ルートごと外したので 404。`/v1/skills`・MCP・公開 OpenAPI には出していなかったため `apiSkillsSchemaVersion` は変えない）。iOS の比較タブ（`CompareView` / `RegularCompareView` / `BenchmarkRankingView` ほか）、静的配信の Worker `workers/benchmark-static`、HAPIS カタログの `get-industry-benchmark`（private）も外した。`industry_kpi_facts` の取り込み（`--stages industry-kpis`）・モデル・マイグレーションも外し、本番テーブルは DROP した（2026-12-07）。
- shares の応答を `history`（直近5期。`years_ago` 0〜4、最新年度が先頭）だけにし、`items` を廃止した（breaking。`apiSkillsSchemaVersion` 22）。`history` の各要素は `eps` / `diluted_eps` / `bps` / `issued_shares` と、IFRS の `continuing_eps` / `discontinued_eps` / `continuing_diluted_eps` / `discontinued_diluted_eps`（損益計算書の当期・前期の2期分だけ＝`years_ago` 0・1）。値は最新の有報の主要な経営指標等の推移（XBRL の Summary タグの `PriorNYear*` 文脈）から取るので、株式分割・併合の遡及修正は次の有報から反映される。EPS・希薄化後 EPS・BPS は連結、`issued_shares` は提出会社の推移表（千株単位のため最新年度以外は千株未満が丸められる。最新年度は【株式の総数等】の正確な値）。`per_share_information` の payload に `per_share_history` を足した（`notes-*-vN` は据え置き。推移は該当 code の `per_share_information` の再取り込みで入り、未取り込みの行は個別の値から最新年度1件の `history` を返す）。iOS・既存クライアントは shares を使っていない（財務の EPS・BPS は financials のまま。将来 shares の `history` へ切り替える）。
- breakdown `axis=segment` の行セル `segment_assets` / `equity_method_investments` と payload の同名の分母を廃止し、`GET /waterfall/segment` の `metric=segment_assets` を 400 にした（breaking。`apiSkillsSchemaVersion` 25）。`metric` は `external_sales` / `profit` / `capital_expenditures` / `noncurrent_asset_additions`。
- relations の取引先（`type=customer` / `supplier`、主要な顧客と他社の顧客欄からの逆引き）を廃止した（2026-12-08、breaking。`apiSkillsSchemaVersion` 26）。`type` に混ざっていても無視し、これだけを指定すると 404（旧 iOS の取引先カードは 404 で「記載なし」になる）。抽出（`InformationForEachOfMainCustomersTextBlock`）と iOS の取引先カードを削除。DB の `kind = customer` の行は公開しない（`retiredRelationKinds`）。
- relations の `major_shareholder_of`（大株主になっている先＝他社の大株主欄からの逆引き）を廃止した（2026-12-10、breaking。`apiSkillsSchemaVersion` 27）。`type` に混ざっていても無視し、これだけを指定すると 404（旧 iOS の「大株主になっている先」は 404 で「開示にありません」になる）。逆引き専用の行は元々持たない（他社の `major_shareholder` 行を `related_code` で引いていた）ので、DB の削除は無い。iOS 株主構成カードの切り替え（`Picker`）を削除。
- relations（大株主。`GET /v1/companies/{code}/relations`）を廃止した（2026-12-15、breaking。`apiSkillsSchemaVersion` 34）。ルートごと外したので 404。公開コネクタの `get-relations`・iOS の株主構成カード・ingest stage `relations`・`company_relations` も外した。削除前に全行を書き出して退避済み（レガシー保管）。
- breakdown `axis=segment` の行セル `capital_expenditures` / `noncurrent_asset_additions` と `overview` ブロックを廃止し、`GET /waterfall/segment` の `metric=capital_expenditures` / `noncurrent_asset_additions` を 400 にした（2026-12-13、breaking。`apiSkillsSchemaVersion` 28）。`metric` は `external_sales` / `profit`。設備投資は financials の `capital_expenditures`（キャッシュ・フロー計算書の支出）だけにする。REST `note` の `capex_segments` は常に null（キーは残す）。`breakdown-segment-v3` は据え置き。
- financials / waterfall に上期（期首から6か月の累計）の売上高・純利益を足した（互換追加。`schema_version` 6 据え置き）。`years[]` に `h1_sales` / `h1_net_profit`（`currency_amount`）と `h1_doc_id`、封筒に `latest_h1`（最新の通期より後の年度の上期。`fy_end` / `doc_id` / `sales` / `net_profit`。無ければ null）。半期報告書(160)、2024-04 開始より前の年度は第2四半期報告書(140) から読む。上期は通期の組み立て（`financials` の段）では読まず、取り込みの段 `financials-h1` が書類ごとに足す: 格納済みの直近5年度と次の年度について、まだ読んでいない半期・第2四半期の書類だけを読み、既存の `company_financials` 行の上期の値（`h1_*` と `latest_h1`）だけを書き換える（`high_water`・`cache_version`・組立指紋は触らない。読んだ書類は `h1_doc_id` / `latest_h1.doc_id` に残し、値が取れなくても読み直さない）。通期の組み立て（全組立・新しい有報の年度だけを足す差分とも）では格納行の上期を同じ年度へ引き継ぎ、`latest_h1` の年度が通期になったらその年度の上期へ移す。`fin-vN` と financials の high-water（120・130）は据え置き。既存行への反映は `--stages financials-h1` の実行で入る。
- financials / waterfall の上期に営業利益を足した（2026-12-14、互換追加。`schema_version` 6 据え置き）。`years[]` に `h1_operating_profit`（`currency_amount`）、封筒の `latest_h1` に `operating_profit`。通期と同じ営業利益の抽出（直接タグ、無ければ売上総利益 − 販管費などの計算）で読み、経常利益・事業利益には落とさない。通期の営業利益が「営業利益」の年度（`op_label` が営業利益か未記録）だけに付け、銀行の業務純益・経常利益・事業利益の年度は null（`latest_h1` は最新の通期の年度で判断）。`financials-h1` は読み済みの書類を読み直さないので、この変更より前に上期を読んだ格納行の年度は null のまま。
- feed/updates の `doc_type` 省略時を 120 から 120,160（有報と半期報告書）にした（2026-12-14、既定の意味変更で breaking。`apiSkillsSchemaVersion` 29）。応答の形と feed の `schema_version` は変えない。有報だけが要るクライアントは `doc_type=120` を付ける。公開 RSS（`workers/feed-rss`）も 120 と 160 を載せ、iOS のホームのレールも半期報告書を出す。
- breakdown `axis=goodwill` を廃止して常に 404 にした（breaking。`apiSkillsSchemaVersion` 30）。ingest の段と抽出コードを削除し、公開コネクタの `axis` 一覧（`hapis/catalog.json`）からも外した。格納行は本番から削除する。財務諸表ののれん残高は変わらない。
- financials / waterfall の `years[]` から `eps` / `bps` と、`units` の同名キーを廃止した（2026-12-15、breaking。`schema_version` 7、`apiSkillsSchemaVersion` 31）。年度ごとに自分の有報の当期値を取っていたため、後の株式分割・併合の遡及修正が最新年度にしか反映されなかった（CCIグループ 7381 の 25/03 が分割前の 355.05 円、26/03 が分割後の 55.98 円）。1株当たりの値は `GET /v1/companies/{code}/shares`（MCP `get_shares`）の `history`（最新有報の主要な経営指標等の推移）が正本。iOS は財務の `eps` を `/shares` の `history` で上書きして使っており、`/financials` の `eps` / `bps` は読んでいないので、クライアントの変更は要らない。`fin-vN` は据え置き（格納行の `eps` / `bps` は読み側が出さない。再組立は不要）。
- financials の `years[]` に `esr`（上場の保険会社10社の連結・規制ベースのソルベンシー・マージン比率、％）を足した（2026-12-15、追加のみ。`schema_version` 7 のまま、`apiSkillsSchemaVersion` 33）。有報からは取らず、各社の開示資料から手入力した値を `company_solvency_ratios` に持ち、読み出し時に `fy_end` で年に重ねる（保存済みの財務データは書き換えない）。値がない年と保険会社以外は null。取り込みは `blt-ingest solvency import --file <tsv>`（code / period_end / ratio_percent の3列、`--dry-run`・`--replace`、取り消しは `solvency revoke`）。出典の資料は Google ドライブで管理し、DB には持たない。
- financials の `years[]` に `lease_repayment`（財務CFのリース債務・リース負債の返済額、支出を正）と `lease_repayment_basis`（その取り方。`standard_tag`＝標準タグの行、`label`＝会社拡張のラベルで拾った行）を足した（2026-12-16、追加のみ。`schema_version` 7 のまま、`apiSkillsSchemaVersion` 35）。会計基準を問わず本表の財務CFに行があれば入り、行が無い会社は両方 null。アプリはフリーCFを 営業CF − 設備投資 − リース返済（null は 0）で計算する。旧 `cfc`（営業CF＋投資CF）は残す。注記だけで開示する会社の読み取り（約25社、basis `note`）と `cfc` の廃止は後の段階。`fin-vN` は据え置き。既存行へは `--stages financials --fields lease_repayment` で項目だけ取り込む（本番の取り込みは承認後）。
- financials の `years[]` に `equity_ratio`（自己資本比率、％）・`cet1_ratio`（銀行の連結普通株式等 Tier1 比率、％）・`domestic_capital_ratio`（銀行の連結自己資本比率・国内基準、％）を足した（2026-12-15、追加のみ。`schema_version` 7 のまま、`apiSkillsSchemaVersion` 32）。`equity_ratio` は各年の有報の「主要な経営指標等の推移」の当期の開示値（計算し直さない。連結を優先し、連結を作らない会社は提出会社の値）。銀行の `equity_ratio` は純資産ベースで、規制上の比率は MD&A の自己資本比率の表（RORA の分母と同じ表）から読む。国際統一基準の銀行は `cet1_ratio`、国内基準の銀行は `domestic_capital_ratio` だけに値が入り、もう一方は null（銀行以外・読めない年・検算に合わない年も null）。`fin-vN` は据え置き。既存行へは `--stages financials --fields equity_ratio,cet1_ratio,domestic_capital_ratio` で項目だけ取り込む（再組立なし）。
- financials の `years[]` に `loans`（貸出金）と `deposits`（預金と譲渡性預金の合計。ゆうちょ銀行は貯金）を足した（2026-12-30、追加のみ。`schema_version` 8 のまま、`apiSkillsSchemaVersion` 41）。銀行だけ値が入る期末残高（円）で、貸借対照表の連結の値（連結を作らない会社は単体）。`fin-vN` は据え置き。既存行へは `--stages financials --fields loans,deposits` で項目だけ取り込む（本番の取り込みは承認後）。
- 地図用の展開表 `GET /v1/geo/regions` を追加した（互換追加。`apiSkillsSchemaVersion` は据え置き）。`{version, countries[], regions{}}`。`regions` は地域（`R:`）・グループ（`G:`）のキー → 含まれる国（ISO alpha-2、昇順）で、辞書（`assets/geo`）の包含関係をたどって作る。`DOMESTIC` / `OVERSEAS` / `OTHERS` は展開しない（アプリが同じ書類の他の行から決める。`OTHERS` は塗られていない領域全体）。`version` は辞書の指紋で、行の `geo_version`（`p2.<指紋>`）の後半と同じ。`ETag`（地図だけの国も含むマスタの指紋）と `Cache-Control: public, max-age=86400`、`If-None-Match` で 304。DB には触れない。`hapis/catalog.json` には `visibility: "private"` で載せた（公開 OpenAPI・skills・MCP には出さない。iOS の App Attest だけ通る）。反映はマージ後に `scripts/hapis-sync-catalog.sh --apply` とゲートウェイの再デプロイ。
- 報告セグメント年次 `GET /waterfall/segment`（`get-segment-waterfall`、MCP `get_segment_waterfall`）を廃止した（2026-12-20、breaking。404。`apiSkillsSchemaVersion` 36）。事業別は最新年度だけを使うため、年のつなぎ（再編の判定）の取り込みも止めた。最新年度は `GET /breakdown?axis=segment`、過去年度は `doc_id` を指定して引く。`company_segment_transitions` テーブルは残してあり、別の変更で削除する。
- 地域別売上の年次推移 `GET /waterfall/geography` で、報告セグメントが地域別の会社の、地域別が「セグメント情報に同じ」と省略された年を、同じ書類のセグメント行（外部売上）から地域別に読み替えて載せる（2026-12-20、互換追加。`apiSkillsSchemaVersion` は据え置き）。読み替えた年には `source: "segment"`、元の行（`segment_rows[]`: `label` / `value` / 地理タグ `geo`）、1 つ古い年（決算期が1年差）との地理タグによるつなぎ `geo_links[]`（`from` / `to` / `kind`: `same`＝国の集合が同じ、`overlap`＝重なる）が付く。名前の一致は使わない。読み替えられる直近の有報があるとき、`latest_status` は `same_as_segment` ではなく `ok`。
- financials / waterfall の `years[]` から `cfc` と、waterfall の `cf_debt_change` / `cf_dividends_parent` / `cf_buyback` / `cf_other_financing`、`units` の同名キーを廃止した。`buyback` は `buyback_ss`（株主資本等変動計算書だけ。CF へのフォールバックはやめた）、`cf_treasury_stock` は `buyback_cf`（CF 本表）に改名した（2026-12-21、breaking。`schema_version` 8、`apiSkillsSchemaVersion` 38）。`fin-vN` は据え置き。旧キーの格納行は読み出し時に新しい名前で返すため、再取り込みするまで `buyback_ss` には CF から取った値が残る行がある。財務CFの行を区分する Jev 呼び出し（`cash_flow_financing_row`）も削除した。
- 従業員数の内訳 `GET /breakdown?axis=employees` を廃止した（2026-12-21、breaking。404。`apiSkillsSchemaVersion` 39）。`segment` 行の `employees_join` も新規には付かない。従業員数の合計は financials の `employees`。
- 報告セグメント年次 `GET /waterfall/segment`（`get-segment-waterfall`、MCP `get_segment_waterfall`）を、年のつなぎ表なしで復活した（2026-12-26、互換追加。`apiSkillsSchemaVersion` は 39 のまま）。`years`（既定 5、新しい順）と `fiscal_year`（単年）。`years[]` は各年の書類の segment 行（`get-breakdown?axis=segment` と同じ形）、`series[]` は同じ `segment_key` の行を年をまたいでまとめた `points[]`（`external_sales` / `profit` のセル）。再編・改名でキーが変わった区分は別の系列になり、名前や金額での対応づけはしない。`prior` / `line_cut` / `reorgs[]` などのつなぎは返さない。DB・取り込みは変えない（格納済みの行を読むだけ）。
- 報告セグメント年次 `GET /waterfall/segment` の形を変えた（2026-12-27。breaking。フィールドの型の変更と削除があるので `apiSkillsSchemaVersion` 40）。`series[].points[]` は `external_sales` / `prior_year_external_sales` / `profit` を円の数値で持ち（開示なし・区分のない年は null）、`doc_id` は `years[]` にだけ載せる。`years[].rows` は `detail=full` を付けたときだけ返す。
