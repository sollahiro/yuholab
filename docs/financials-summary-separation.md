# financials（Summary）と正本の分離

`company_financials`（公開面は Summary / Waterfall）を、正本（statement / breakdown）からの組立ビューへ寄せる**現行の設計**。ドメイン個別の仕様は `statement.md` / `breakdown.md`。`fin-vN` のバンプ規則は `.agents/rules/versioning.md`。

## 用語

| 名 | 意味 |
|---|---|
| financials | 実装・Neon（`company_financials` / `.../financials`） |
| Summary | 水準値投影（`get_financial_summary` / `GET .../financials`） |
| Waterfall | 同行走査の分析投影（`get_waterfall` / `GET .../waterfall`） |

1行 JSONB に同居し、read 時投影で分かれる。Summary 専用テーブルはない。

## データフロー

同一 XBRL パスで resolver 直呼び:

```
XBRL → statement / breakdown（正本）
         ↓
      IndividualAnalyzer（組立スナップショット）
         ↓
      company_financials → Summary / Waterfall
```

- 正本 API も直接公開。`company_financials` は materialized view（read 時 join は採らない）。
- 生値の正本は **statement / breakdown のみ**（Filing は本文ではない）。
- **組立**: そのフィールドを計算できることが前提。statement で取れたらそれ。取れなければ breakdown。**employees は `EmployeesExtractor` の全社合計、rd は `RDExtractor` の合計が正本**（statement PL の研究開発行は使わない）。**capex と depreciation は statement の CF 本表が正本**（`CapexDepreciationResolver`）。capex は投資CFの有形固定資産・無形固定資産（合算行・ソフトウェアを含む）・投資不動産・探鉱・評価資産と開発・生産資産の取得による支出に、賃貸・レンタル・リース用資産の取得を足す（支出を正）。賃貸・リース用資産の取得は投資CF・営業CFのどちらに載っていても足す。長期前払費用・使用権資産・除却による支出・リース債権／リース投資資産（ファイナンス・リース）は含めない。depreciation は営業CFの減価償却費の行（標準タグ、無ければ「減価償却」か「有形固定資産…減価償却費」で始まる行。区分の付かない営業CFタグの行も読む）に、無形固定資産・ソフトウェア・賃貸資産・リース車両等の償却を別行で開示する会社はその行を足す。本体が有形固定資産だけの行なら「その他の償却費」も足す。本体がどれにも当たらない会社は賃貸・レンタル・社用資産やソフトウェアの償却費の行を使う。除却損・売却原価が混ざる行は足さない（のれん・長期前払費用・顧客関連資産・コンテンツ等の償却は足さない）。行が無ければ null。設備投資等の概要の総額（旧正本）は 2026-12-13 に使わなくした。1 値を複数源の**合計同士**から足し合わせない。IBD は下表（項目タグの合算。notes 合計での代用ではない）。
- 派生は組立層。financials 層で XBRL を再解釈しない。

## 設計方針（確定）

| 項目 | 方針 |
|---|---|
| 格納 | `company_financials` 維持 |
| `fin-vN` | 存続。破壊的変更だけバンプ（`.agents/rules/versioning.md`）。IA 切替や既存の正しい値を保つ細粒度修正では上げない |
| 新規生値 | まず正本へ。financials に足さない |
| 組立 | statement → breakdown。取れた源を1つ採用。**employees / rd は全社合計の抽出のみ**。capex / depreciation は CF 本表の行。取れなければ null |
| IBD | breakdown `interest_bearing_debt` 軸の合計行（= `in_total=true` の行の和。全行の和ではない。decider 無し）。銀行は bank components 行の合計。軸が `needs_review`（公開保留）・`not_found`・解決不能のときは既存の `IBDExtractor.extractCanonical` 値をそのまま使い、内部の method `legacy_ibd_extractor_fallback` と warnings に理由（未確認の Jev 分類行など）を残す（公開フィールドは増やさない）。無借金の 0 は旧 Extractor の `zero_debt` のまま |
| 銀行業の比率 | 銀行（IBD の銀行判定 `isBank` = statement Instant に `DepositsLiabilitiesBNK`、または EDINET コードリストの提出者業種が銀行業（ゆうちょ 7182）。bank components と同じ判定。保険・証券は対象外）は `net_cash` / `net_de` / `roic` / `nopat_margin` / `invested_capital_turnover` を null。預金を IBD に含めないため有利子負債ベースの比率は意味を持たない（2026-10-12 決定）。`interest_bearing_debt`（預金を除く）は残す。Waterfall の `net_cash_change` / `debt_change_impact` も null（`cash_change_impact` は残す）。キーは増やさない。例外として銀行の `roic` は RORA（親会社株主に帰属する当期純利益 ÷ 期末リスク・アセット、％）を入れる。RWA は MD&A の連結自己資本比率の表（`BankRiskWeightedAssets`、総所要自己資本額が 8%／4% に合わなければ null）。証券・保険は null のまま（2026-12-06） |
| employees / rd | 書類の全社合計（`BreakdownFinancialsResolver` 経由）。financials はパススルー。PL 行は使わない |
| 資金配分 | Waterfall 専用（Summary には出さない）。statement の CF 本表行から組む（`CashAllocationResolver`）。`cff`（財務CF合計）、`cf_debt_change`（借入金・社債・CP・リース負債の増減。BS の `interest_bearing_debt` 軸と同じくリース込み）、`cf_dividends_parent`（親会社株主への配当）、`cf_buyback`（自己株式の取得による支出。取得と処分を純額で 1 行にした書類はその行。処分による収入・子会社が持つ自己株式の取得は含めない。支払は負）、`cf_other_financing`（財務CF − 有利子負債の増減 − 配当 − 自己株式の取得。自己株式の処分による収入・非支配持分への配当などを含む）、`cf_fx_effect`（換算差額。行が無い書類は 0）、`cf_cash_change`（CF 本表の期末残高 − 期首残高）、`cf_other_cash_change`（現金増減 − 営業CF − 投資CF − 財務CF − 換算差額。連結範囲の変更・売却目的資産への振替など3区分の外の行）。符号は CF のまま（収入が正、支出が負）で、`cfc + cff + cf_fx_effect + cf_other_cash_change = cf_cash_change`。財務CFの行は 標準タグの一覧 → 会社拡張タグのラベル規則 → 決まらない行だけ Jev（区分だけ選ぶ。0.9・3 回一致。金額は返させない）の順で区分し、区分した行の和が財務CF合計に 行数 × 1百万円（百万円単位の行ごとの丸め）の範囲で一致したときだけ内訳を出す（未区分・不一致・キー無しは3つとも null）。銀行は内訳を null（`cff` / 換算差額 / 現金増減は残す）。US-GAAP は HTML 本表の区分が揃わないので全て null。Jev の判断は `company_financials.llm_audit.cashAllocationJev` |
| 上期（H1） | 業績カードの上期・下期の積み上げ専用の例外（2026-12-13 決定。別テーブルは作らず、`company_financials` の格納行に足す）。各年度に `h1_sales` / `h1_operating_profit` / `h1_net_profit` / `h1_doc_id`、封筒に最新の通期より後の年度の上期 `latest_h1`（無ければ null）。上期の営業利益は通期と同じ `OperatingProfitExtractor` で読み（経常利益には落とさない。US-GAAP は営業利益タグ）、通期の営業利益が「営業利益」の年度だけに付ける（業務純益・経常利益・事業利益の年度は null。2026-12-14）。半期報告書(160)、2024-04 開始より前の年度は第2四半期報告書(140) の当期累計コンテキスト（160 `InterimDuration`、140 `CurrentYTDDuration`）だけを `FirstHalfIncomeResolver` が読む（タグ順は通期 Summary と同じ。前年同期・3か月は使わない）。直近5年度＋翌年度。12 か月でない年度（決算期変更）には付けない。上期売上が 0 以下か通期売上を超える年は売上だけ null。statement 正本は通らない。下期は通期 − 上期でクライアントが出す。通期の組み立てでは読まず、取り込みの段 `financials-h1` が書類ごとに足す（まだ読んでいない書類だけを読み、格納行の上期の値だけを書き換える。high-water・版・組立指紋は触らない）。通期の組み立て（全組立・新しい有報の年度だけを足す差分とも）では格納行の上期を引き継ぎ、`latest_h1` の年度が通期になればその年度へ移す（`FinancialsResponse.carryOverFirstHalf`）。high-water の対象は 120・130 のまま（`Api.financialsFreshnessDocTypes`） |
| ingest 依存 | 順序変更は採らない。同一 XBRL パスで resolver 直接呼び。正本 `cache_version` が変わったら `assembly_fingerprint` 不一致で financials を再組立する（`fin-vN` は上げない） |

正本の原則: 水準値は正本 resolver の結果。statement は XBRL タグ（US-GAAP 本表は `USGAAPStatementHtml`。`USGAAPHtml` は仮想タグヘルパと Extractor 単体テスト用）。notes の表パースは notes 側。financials は選んで渡すだけ。goodwill / PPE 明細は Summary 置換対象外（正本 API）。

## コード索引

| 用途 | パス |
|---|---|
| 正本索引 | `Models/FinancialsContract.swift`（`フィールド正本`） |
| 組立指紋 | `financialsAssemblyFingerprint`（`company_financials.assembly_fingerprint`） |
| 組立 | `Services/IndividualAnalyzer.swift` |
| statement パススルー | `Analysis/StatementFinancialsResolver.swift` |
| IBD 組立 | `BreakdownFinancialsResolver.financialsCanonicalInterestBearingDebt` |
| notes | `Analysis/StatementNotesResolver.swift` |
| 上期（H1） | `Analysis/FirstHalfIncomeResolver.swift`（`firstHalfTargets` / `applyFirstHalf` / `carryOverFirstHalf`）、取り込み `BltIngestCore/FirstHalfIngest.swift` |
| breakdown 分母 | `Analysis/BreakdownFinancialsResolver.swift`（sales / employees / rd） |

## 関連

`statement.md` · `breakdown.md` · `.agents/rules/versioning.md` · `architecture.md`
