---
name: production-ingest
description: 本番 Neon への定期・手動取り込み、ジョブ編成、件数確認、訂正有報の手動処理を行うときに使う。任意のエージェント向けの取り込み運用正本。
---

# 本番取り込み運用

任意のコーディングエージェントがこのファイルを読んで実行する。特定の Bot・製品チャネル・クラウドエージェント機能には依存しない。スケジューラは launchd / cron など実行ホスト側に置く。

## 目的

- 上場企業の EDINET 有報を `blt-ingest` で Neon 本番へ取り込み、配信（Fly の `blt-server`）が読む正本を更新する。
- stage 系統ごとにプロセスを分け、失敗時の再実行範囲と `needs_review` 多発軸を隔離する。
- Git に置く取り込み運用の正本はこの skill のみ。固定の起動スクリプトは置かない。処理本体（抽出・計算・DB 書き込み）は `Sources/BltIngest*` / `Sources/BltIngestCore` / `Sources/BltCore` が正であり、再生成しない。

関連する禁止事項・設計は既存ファイルのまま読む。

| 対象 | 正本 |
|---|---|
| 接続変数 | `.env.example` |
| Neon ブランチ（子ブランチは使わない） | `docs/process/neon-branches.md` |
| 訂正有報 130 | `.agents/rules/amendments.md` |
| R2 生 XBRL | `.agents/rules/caching.md` |
| `cache_version` / `fin-vN` / `screen-vN` | `.agents/rules/versioning.md` |
| 抽出ロジックの変更 | `.agents/skills/xbrl-development/SKILL.md` |
| ローカル Postgres 検証 | `.agents/skills/local-rest-testing/SKILL.md` |
| Fly / Tunnel | `.agents/skills/deploy/SKILL.md` |
| 件数・公開ゲートの記録（GitHub Issues） | `.agents/skills/tracker/SKILL.md` |
| 会社アイコン | ingest しない（`.agents/skills/company-icon-quality/SKILL.md`） |

## 実行環境

- 本番 write は手元 Mac の repo checkout から `blt-ingest` を動かす。Fly / Docker の `blt-server` は読み取り専用。
- 市場は `JP`、開示 Source は `EDINET`。
- 生 XBRL の取得順はローカル展開 → R2（`BLT_R2_XBRL_BUCKET`、オブジェクト `jp/edinet/xbrl/{docID}.zip`）→ EDINET。バケット未設定でも ingest は可。
- 標準タクソノミ日本語ラベルは git の `assets/taxonomy/labels/`。`BLT_ASSETS_PATH` 未設定なら `$REPO/assets`。CWD が repo 根でないとき（launchd 等）は明示する。
- `assets/nikkei225.csv` は gitignore。処理順の先頭寄せだけ。未配置でも母集団は上場全体のまま（0 件にはならない）。
- 生成したラッパー・チューニングファイル・ログは Git 外（`.build/`、gitignore 済みの手元パス、または repo 外）。コミットしない。

## ローカル正本と publish

Mac のローカル Postgres を正本にし、取り込み・手入力・調査はそこで行う。Neon はアプリ（blt-server）の読み取りだけにして、変わった行を `blt-ingest publish` で送る（Neon の転送量を使わないため）。**下の「切り替え」が済むまでは、この節以外の手順（Neon へ直接書く）のまま。**

切り替え（1 回だけ。Neon への書き込みを止めてから）:

1. ローカルに Neon と同じ major の Postgres を用意し、丸ごとコピーする。コピーは Neon の転送量を使う（DB の大きさと同程度かそれ以上）ので、残量を確認してから行う。
   ```bash
   pg_dump --format=custom --schema=public --no-owner --no-privileges "$BLT_NEON_WRITE_DATABASE_URL" -f .build/neon.dump
   createdb yuholab && pg_restore --no-owner --no-privileges -d yuholab .build/neon.dump
   ```
2. `DATABASE_URL` をローカルにして `blt-ingest publish setup`（変更の控えとトリガーを置く）。
3. `blt-ingest publish verify` で表ごとの件数と要約値が一致することを確認する（Neon が返すのは表ごとに 1 行）。

切り替え後の決まり:

- ラッパーは `DATABASE_URL` にローカル正本を入れ、`BLT_INGEST_WRITE=1`（Neon を `DATABASE_URL` にする指定）は使わない。`BLT_NEON_WRITE_DATABASE_URL` は publish の送り先としてだけ使う。
- サイクルの最後に `blt-ingest publish` を回す。取り込みが失敗したサイクルでは回さない。
- Neon へ直接書かない。`overrides` / `solvency` は、`DATABASE_URL` が控えのある正本ならそこへ書く。
- 調査や集計はローカル正本に対して行う。
- マイグレーションは、ローカル → Neon の順に `blt-ingest migrate` してから publish とデプロイをする。表を足すマイグレーションは `PublishSync.swift` の `publishTables`（送らないなら `publishExcludedTables`）にも足し、`publish setup` をもう一度実行する。
- `publish --dry-run` は未反映の行数だけを表示する（Neon に接続しない）。削除が 1,000 行を超えると止まるので、意図した削除なら `--max-deletes N` を付ける。`TRUNCATE` は使えない。
- ローカル正本はバックアップする（下の「控え・自動更新・新しい Mac への移行」）。

## 標準動作（1 サイクル）

stage 系統ごとにプロセスを分け、1 プロセスに `--stages` を詰め込まない（失敗時の再実行範囲・所要時間・`needs_review` 多発軸の隔離のため）。最新年度を先に回し、過去年度バックフィルは別サイクル。探索的試し書きはしない。件数（`--limit`）・周期・どの stage を回すかは実行側が決める（Git に表で固定しない）。

守る順序と依存:

- `sync` を最初に回す。新着書類の台帳（`edinet_documents`）が無いと、他の stage の対象が決まらない。`--from` を省略した `sync` は、高水位（`synced_through`）ではなく `--to` の 7 日前（`--lookback-days N` で変更、0 で無効）から取り直す。過去日の一覧が途中のスナップショットのまま入って後から書類が欠落する（2026-07-14 の午後の提出が丸ごと抜けた実例）のを、毎回の同期で拾うため。範囲内で `created` が 0 でなければ、その日は欠落していた（要調査）。7 日より古い欠落は `--from YYYY-MM-DD` で手動に取り直す（既存行は変えず、欠けた行だけ作る）。
- `financials` は組立の最後。BPS / EPS を埋めるなら `statements` と `statement-notes`（`per_share_information,issued_shares_and_capital`）を先に回す。
- `financials-h1`（業績カードの上期の売上高・純利益）は `financials` の後。格納済みの `company_financials` 行に、まだ読んでいない半期報告書（160）・第2四半期報告書（140）の上期だけを書類ごとに足す（通期は組み直さない）。行の無い会社は飛ばす。`--stages` 省略時の `ingest` に入る。
- `breakdowns` は時間がかかり、LLM（Jev）にも依存するので、他の stage と分けて回す。依存が無ければ別スロットでもよい。
- `overviews` は他 stage に依存しない。`--stages` 省略時の `ingest` には `overviews`・`industry-kpis` は入らない（明示指定だけ）。`industry-kpis` は標準サイクルに載せない。
- 旧 PPE / のれん注記の stage と、後継の `breakdowns` の `fixed_assets` 軸は廃止済み。
- `breakdowns` の `goodwill` 軸は廃止済み。
- 会社概要（`overviews`）は一度入れたら固定とし、定例に載せない（2026-12 に生成モデルの廃止で既存の概要が失敗行に上書きされたため）。新規上場・再生成は `--stages overviews --codes ...` で手動。関係（`relations`。大株主）の stage は 2026-12-15 に廃止した。
- segment の年のつなぎ（`company_segment_transitions`）は、定期実行では直近 72 時間に segment の行が書かれた会社だけ書き直す（全社の payload を毎回読むと DB の転送量が大きい）。`--codes` / `--doc-ids` はその会社。つなぎの規則や判定の版を変えたとき、または 72 時間を超えて定期実行が止まったときは、手動で `BLT_SEGMENT_TRANSITIONS_ALL=1` を付けて `--stages breakdowns --axes segment` を 1 回回す。
- 1 つでも失敗したらサイクルを止め、後ろの stage を続けない。

## 変えてよい項目 / 変えてはいけない安全条件

恒久的な変更（順序・必須ガード・既定の意味）は本 skill を PR で直す。一回限りの limit / skip / 対象銘柄は実行記録（Git 外の env・ログ）に置く。件数・skip の変更だけで PR しない。

変えてよい:

- 各 stage の `--limit`、stage 間の sleep、どの stage を飛ばすか（`sync` は飛ばさない）
- その回だけの `--codes` / `--doc-ids` / `--note-types` / `--axes`
- ラッパーの置き場、ログパス、launchd の時刻（環境側。この skill は切替しない）
- 一度生成したラッパーの再利用・定期実行。毎回の再生成は必須ではない

変えてはいけない:

- ユーザー明示なしの本番 write。`.env` の既定 `DATABASE_URL` を WRITE に固定しない
- 読み取り URL（`BLT_NEON_READ_DATABASE_URL`）への書き込み、本番 schema の `DROP` / 作り直し
- Fly 上での ingest / migrate
- 未検証ロジック・探索 ingest の本番書き込み
- `needs_review`・あいまい失敗・異常欠測・訂正有報 130 の自動処理
- 会社アイコンの ingest
- `--codes` / `--doc-ids` / `--axes` を定期サイクルの既定にすること（手動・単発専用）
- 秘密情報を argv・Git・ログへ出すこと

### 空白で上書きしない守り（`company_financials`）

- 財務の書き込み（全組立・新年度の追加・`--fields`）は、書く直前に格納行と年度（fy_end）ごと・項目ごとに比べる。数字が空白になる項目は格納値を残す。別の数字は新しい値を書く。空白から数字、年度の追加・脱落、上期の項目（`h1_*`）は対象外。格納 years がある会社が対象外（プレースホルダ）へ変わるときは、書かずに保留する（`financials_blank_held_placeholder`）。
- 記録は警告ログ（`financials_blank_held`）と、Mac のローカルに日付別の JSONL（`~/.blt-ingest/blank-guard/YYYY-MM-DD.jsonl`、`BLT_BLANK_GUARD_LOG_DIR` で変更）。1 社 1 行で、`held`（残した項目）・`blanked_allowed`（許して空白にした項目）・`changed`（別の数字へ変わった項目）に会社・年度・項目・前の値を持つ。DB には置かないので Neon の転送量は増えない。
- 計算で出す項目は組で守る。どれかの数字が空白で残るなら、同じ組（有利子負債・ネットキャッシュ・ネットD/E・ROIC・投下資本回転率、営業利益と利益率・NOPAT・ROIC、粗利と販管費、ROE のデュポン3要素、運転資本と回転日数）はまとめて格納値を残す。古い値と新しい値が混ざった計算結果は保存しない。現金・総資産などの入力は新しい値のまま書く。
- 本当に空白へ戻したいとき（誤った値の取り消し、判定の変更で項目を除外する取り込み直しなど）だけ `--allow-blank 項目名,…` を付ける。`all` は全項目。`ibd` は有利子負債の組（有利子負債・ネットキャッシュ・ネットD/E・ROIC・投下資本回転率）。**全社に最初から付けない**（読み取りに失敗した会社まで空白になる）。手順は、(1) 付けずに流す、(2) 記録の `held` に残った会社を確かめる、(3) 空白が正しい会社だけ `--stages financials --codes 会社 --doc-ids 最新年の書類ID --allow-blank ibd` で流し直す（`--doc-ids` はその会社を強制的に組み直す指定）。(1) で行の版と high-water は更新済みなので、(3) を `--doc-ids` なしで流しても何も起きない。
- 行の削除・作り直し（手作業の SQL、`DELETE`）はこの守りを通らない。その前に対象行を退避する（`CREATE TABLE ... AS SELECT`）。

## 入力 / コマンド契約

バイナリ: `$REPO/.build/release/blt-ingest`（無ければ先に release ビルド）。サブコマンドの詳細は `Sources/BltIngest/main.swift`。

秘密・接続は `.env`（gitignore）。運用チューニングは Git 外の env（従来名 `ingest.local.env` でも、別パスでも可）。

| 変数 | 意味 |
|---|---|
| `BLT_INGEST_WRITE` | `1` のときだけ `DATABASE_URL="$BLT_NEON_WRITE_DATABASE_URL"` を束縛。WRITE URL 未設定なら停止 |
| `BLT_EDINET_API_KEY` | 必須。未設定なら停止 |
| `OPENROUTER_OVERVIEW_API_KEY` | overviews を手動で回すなら必須（未設定なら失敗させる。CLI 単体は skip する） |
| `OPENROUTER_DECISION_API_KEY` | Jev（内訳の分類など）。未設定なら `needs_review` で残す（job は止めない）。`OpenRouter decisions HTTP 403` がログに続くときは、鍵の失効・残高・上限を確認する |
| `BLT_R2_XBRL_BUCKET` / `BLT_R2_ACCOUNT_ID` / `BLT_R2_ACCESS_KEY_ID` / `BLT_R2_SECRET_ACCESS_KEY` | 生 XBRL の R2（正本）。4 つそろわないと R2 は無効（ローカル → EDINET の経路になる） |
| `BLT_INGEST_FLUSH_MAX_ITEMS` / `BLT_INGEST_FLUSH_INTERVAL_SEC` | 取り込み結果をまとめて書く（バッファ flush）しきい値。件数（既定 200）または最初の 1 件を積んでからの経過秒（既定 1800）のどちらかで流す。小さくすると中断時の取りこぼしが減り、大きくすると Neon の起動回数が減る |
| `BLT_INGEST_LOCK_FILE` / `BLT_INGEST_LOCK_WAIT_SEC` | 排他ロックのファイル（既定 `/tmp/blt-ingest-<uid>.lock`）と待ち秒数（既定 0 = すぐ失敗） |
| `BLT_ASSETS_PATH` | 未設定なら `$REPO/assets` |

生 XBRL の取得（R2 が正本）:

- 取得順は「ローカル展開 → R2（`jp/edinet/xbrl/{docID}.zip`）→ EDINET」。R2 から取れた書類は展開して使う。R2 に無く EDINET から取った書類は、展開に成功した直後に R2 へ PUT する。書類（docID）ごとの ZIP は変わらない（訂正有報は別の docID）。
- ローカル展開（`tmp_cache/edinet/`）は使い捨てのキャッシュ。消えても動く。別の Mac でも `.env` の R2 と EDINET の設定だけで動かせるよう、R2 の設定は必須とする。
- R2 の GET / PUT が失敗しても ingest は止まらない（stderr に `R2 XBRL GET/PUT 失敗` が出るだけ）。ログで失敗が続いていないかを見る。PUT が失敗した書類は、ローカルに展開が残っていると R2 へ再 PUT されない。補うときは、その docID のローカル展開を消して再取得する。

書き込み先の決め方:

1. `BLT_INGEST_WRITE=1` → WRITE URL を `DATABASE_URL` にする。無ければ停止。
2. それ以外で `DATABASE_URL` が空 → 停止。
3. `DATABASE_URL` が `BLT_NEON_READ_DATABASE_URL` と同じ → 停止（読み取りロールでは migrate も書き込みも拒否される）。
4. 検証はローカル Postgres の `DATABASE_URL`。Neon 本番ブランチを使い捨て検証に使わない。Neon の子ブランチは作らない。

再ビルド判定（定例ラッパー用）: スタンプ `$REPO/.build/blt-ingest.built-commit`。見るパスは `Sources/BltCore`、`Sources/BltStoreCore`、`Sources/BltIngestCore`、`Sources/BltIngest`、`Package.swift`、`Package.resolved`。HEAD コミット単位（作業ツリーの未コミット変更は見ない）。`blt-ingest` は Vapor / MCP をリンクしない。

一時ラッパーを書くときの骨子（全文の固定スクリプト化はしない）:

- repo 根で `.env` と Git 外チューニングを load する
- 上記の write ガードを通す
- 必要なら release ビルドしてから、上の順序・依存に従って `blt-ingest` を呼ぶ
- 失敗したら残ジョブを続けない（途中再開は DB 側の skip）
- ログは Git 外

## Neon の稼働時間（compute）を抑える書き込み

Neon 無料枠は CU-hours 制で、最後のクエリから 5 分で suspend する。各 stage は抽出（XBRL 取得・解析・LLM）を DB に触れずに進め、書き込みは `DeferredWriteBuffer`（`Sources/BltIngestCore/DeferredWriteBuffer.swift`）に積んでまとめて流す。ループの途中で DB を読む設計にしない（upsert の find・縮小ガード・既存行の保護判定は flush 内か、分類時の索引で行う）。

- 書き込みは 1 件ずつ `withDbRetry`（60 秒・5 回）。バッファの中身が失われても（プロセス死亡）、skip 条件は DB の行なので次回に再抽出される。
- stage の終了時、または途中で例外になったときも best effort で flush する。
- 配信側（blt-server）のマスタデータ確認は定期タイマーではなく、起動時と間隔経過後の最初のリクエストで行う（アクセスが無い間は Neon を起こさない）。

## 再実行・途中再開・排他

- `--limit` は未処理側から消化する。現行 `cache_version` で skip できる行は skip する（ステージごとの skip 条件は実装側）。これが途中再開。
- `--codes` は limit を無視して指定銘柄を全件。`--doc-ids` は原本 120 の会社-FY 単位で cache_version / needs_review でも skip しない。他 FY は purge しない。定期サイクルでは使わない。
- `--fields capex,depreciation` は `financials` を項目だけの組み直しにする（`FinancialsPatchField`）。格納行の high-water・年数が現行で、組立指紋が現行（または違いが外した正本だけで、その項目を読み直せば済む）の会社だけ、その項目を各年度の書類から読み直す。Jev は呼ばず、全組立・新年度の追加はしない。現行版の行も組み直すので、版を上げない狭い修正の反映に使う。`--stages financials` が要り、`--doc-ids` とは併用しない。版を上げた理由が `financialsFieldChangesByVersion` の項目だけなら、`--fields` なしの定例でも前の版の行はその項目だけ組み直す。
- `--axes` は `breakdowns` を指定軸だけに絞る（未指定は全軸）。`--doc-ids` は書類の全軸を書き直すので、軸を絞りたいときは行を削除して `--codes` と併用する。定期サイクルでは使わない。
- ジョブ失敗はそのサイクルを止める。次のスケジュールで、skip されなかった残件から再開する。
- 書き込みを伴う `blt-ingest` のコマンド（migrate / sync / ingest / master-data-upload / overrides add|revoke / publish）は、`flock` の排他ロックで同時に 1 つだけ。別のプロセスが保持中は、既定ですぐ失敗する（`BLT_INGEST_LOCK_WAIT_SEC` で待てる）。ロックはプロセス終了時に OS が解放するので、古いロックは残らない。定例のジョブ間（sleep 中）には手動実行が入り得る。

## 成功判定

- 各 `blt-ingest` が exit 0。失敗した job より後を「成功」と数えない。
- ログに WRITE 接続の明示がある（本番 write のとき）。READ URL のまま書いていない。
- 取り込み状況は各テーブルの `cache_version` 別の件数と最終更新で見る（取り込み状況 RSS は廃止）。件数の Git 固定はしない。
- マイグレーション後は `/healthz` の `cache_versions` がイメージとずれていないこと。

## 異常時対応

- `BLT_EDINET_API_KEY` / WRITE URL / バイナリ欠落 → 停止。ダミーキーで本番取得しない。
- overviews を手動で回すとき Overview キー欠落 → その job を失敗させる（黙って skip しない）。
- DB 不安定で sync が中断 → 残りは次回。無理に全件リトライで書き込まない。
- `needs_review`・異常欠測・訂正 130 → 自動で消さない。`.agents/rules/amendments.md` に従い手動。
- DB 操作は 1 回 60 秒でタイムアウトし、`withDbRetry` が最大 5 回再試行する。全社・全件のループを 1 つの `withDbRetry` で包まない（会社数が多いと毎回タイムアウトし、再試行も先頭からやり直しになる）。会社 1 社・書類 1 件の単位で包む。`DB retry exhausted` が出たら、どの `label` かを見る。
- ローカル Postgres の 42P07（テーブルはあるが `_fluent_migrations` が空）だけ、接続先がローカルでデータが空であることを確認して schema を再作成してよい。本番には適用しない。

## 手動・単発

本番対象・Stage・母集団・公開範囲はユーザー確認後。ロジック変更は先に xbrl-development skill とローカル Postgres で確認する。

```bash
DATABASE_URL="$BLT_NEON_WRITE_DATABASE_URL" ./.build/release/blt-ingest ingest \
  --codes 7203 --doc-ids S100W0S7 \
  --stages financials,statements,statement-notes,breakdowns \
  --note-types per_share_information
```

内訳の 1 軸だけ再取り込みする例: `--stages breakdowns --axes capex`（行を消したあと `--codes` と併用）。

保険会社の連結規制ESR（`esr`）は有報からではなく手入力で、`blt-ingest solvency import --file <tsv> --dry-run` で検証してから、ユーザーのOKの後に `BLT_NEON_WRITE_DATABASE_URL` を明示して取り込む（手順は insurance-esr-update）。

financials の項目だけを組み直す例: `--stages financials --fields capex,depreciation`（`--codes` と併用すればその会社だけ）。自己資本比率と銀行の規制比率を既存行へ足す例: `--stages financials --fields equity_ratio,cet1_ratio,domestic_capital_ratio`（版は上げない。銀行の 2 項目は銀行だけ値が入る）。従業員数の取り方を直したときは `--stages financials --fields employees --codes ...`（他の値と Jev の判定は変わらない）。自己株式の取得・配当金の支払額は `--fields buyback_ss,buyback_cf,dividend_paid_cf`。

`cache_version` バンプ可否は versioning ルール。LLM 出力だけの訂正は上げない。現行版の clean な LLM 行は `--codes` でも skip されるため、対象行を消すか `needs_review=true` にしてから個別 ingest する。

## 運用ホストの要件（実装はホスト側。Git に置かない）

取り込みを実行するホストのラッパーは、次を満たす。具体的なコマンド・通知先・追従先（main かタグか）は、ホストごとに決める。

- **更新確認**: サイクルの冒頭で、追従先との差を確認する。古い場合は通知する（自動で切り替えるかは運用で決める。既定は通知のみ）。再ビルドは、上の「再ビルド判定」で依存パスに差分があるときだけ。ビルドに失敗したらサイクルを止める（古いバイナリで続けない）。
- **失敗通知**: サイクルが異常終了したときに通知する（ログを見に行かないと気づけない状態にしない）。skip している stage があるときは、サイクルのログ冒頭に `SKIP: …` と出す（戻し忘れを防ぐ）。
- **ログ**: 日次または一定サイズでローテーションし、stdout と stderr を分ける。

## 控え・自動更新・新しい Mac への移行

取り込み Mac を作り直せるように、ホスト側のスクリプトが満たす内容を置く。スクリプトそのものは Git に置かず、この節から作る。

### 正本 DB の控え

取り込みサイクルの最後に必ず取る（取り込みや publish が失敗した回も）。

- `pg_dump --format=custom` で DB 全体を取る（publish の状態 `blt_publish` とトリガーも含める）。`pg_restore -l` で読めることを確かめる。
- 日次: `~/Backups/yuholab-daily/yuholab-YYYY-MM-DD.dump`（同期しない）。新しい順に 30 個。
- 週次・月次: `~/Backups/yuholab/weekly/yuholab-YYYY-Www/` と `monthly/yuholab-YYYY-MM/`。`~/Backups/yuholab` を Google ドライブの同期フォルダにする。週・月の最初の 1 回だけ作り、8 個と 12 個を残す。
- 週次・月次は 10MB ずつの部品（`yuholab-<日付>.dump.part-aa` …）と元ファイルの SHA-256（`.dump.sha256`）を置く。1 ファイルのままだと不安定な回線で送れないことがある。つないだ SHA-256 が元と一致してから同期フォルダへ移す。
- 古い世代の削除は、名前が上の規則に合うものだけを対象にする。
- ドライブのアプリが動いていない、または直近 24 時間に控えのアップロードが取り消された（`~/Library/Application Support/Google/DriveFS/canceled_uploads/`）ときは macOS 通知を出し、`.build/backup-status.log` に残す。

### デプロイ済みの版への自動更新

サイクルの冒頭で、`deploy.yml` の直近の成功 run の名前（`Deploy <sha>`）が指すコミットへ `checkout --detach` して release ビルドする（`gh` の認証が要る）。次のときは更新せず、通知して今のバイナリで続ける。

- 今の HEAD とデプロイ済みが枝分かれしている、または未コミットの変更がある（`Package.resolved` だけの差分は控えて戻す）。
- `cache_version` の値が変わる（全社の取り込み直しになる）。比較はファイル名を除いた定義行で行う（改名で止めない）。
- `Sources/BltIngestCore/Migrations` に `import` 行以外の差分がある。
- ビルドか起動確認に失敗した（元のコミットとバイナリに戻す）。

これは上の「ビルドに失敗したらサイクルを止める」の例外で、元の版に戻せるので続ける。

### 新しい Mac への移行

Apple の移行アシスタントで同じユーザー名のまま移すのが最も確実（`.env` のリンクや launchd は絶対パス）。作り直すときは次の順。

1. Xcode、Homebrew、`postgresql@18`（UTF8）、`gh`（認証）、Google ドライブのアプリを入れる。
2. リポジトリを clone し、取り込み用の worktree を作る。
3. Git にも控えにも無いものを旧 Mac から移すか作り直す: `.env`（`.env.example` を参照。`DATABASE_URL` はローカル正本）、`ingest.local.env`、任意の `assets/nikkei225.csv`。旧 Mac の未コミットの変更、stash、push していないコミットも確認する（clone では移らない）。
4. 控えから正本を戻す。週次・月次は `cat yuholab-*.dump.part-* > x.dump` でつなぎ、SHA-256 を照合する。日次はそのまま使える。
   ```bash
   createdb yuholab && pg_restore --no-owner --no-privileges -d yuholab x.dump
   ```
5. publish する前に `blt-ingest publish verify` と `blt-ingest publish --dry-run` を実行する。`publish setup` のやり直しは不要な想定（新しい Mac での復元は未実施）。控えが最後の publish より古いと Neon の方が新しく、verify が一致しない。そのまま publish すると古い値で上書きしうるので、publish せず、控え以降の取り込みをやり直してから差を確かめる。
6. この skill からラッパー（取り込み → publish → 控え）を作り、launchd（毎朝 6:00）に登録する。ドライブの同期フォルダに `~/Backups/yuholab` を追加し直す。
7. 旧 Mac の定例を止めてから、新しい Mac の定例を動かす（2 台から publish しない）。

## 出荷順（マイグレーション）

スキーマを変えるのは Mac の書き込み側だけ。`blt-server` は起動時に migrate しない。

- `blt-ingest migrate` は未適用分だけを `DATABASE_URL` へ適用する。`sync` / `ingest` / `master-data-upload` / `overrides add|revoke` も冒頭で同じ適用を行う。`overrides list` とサーバー起動は適用しない。
- マイグレーションを含む PR を main に入れたら、(1) Mac で `DATABASE_URL="$BLT_NEON_WRITE_DATABASE_URL" ./.build/release/blt-ingest migrate`、(2) GitHub Actions の Deploy を `workflow_dispatch`。差分に `Sources/*/Migrations/` を含む自動デプロイは失敗で止まる。

## 手元 Mac の Git 管理外ファイル（この skill では削除しない）

現行の定例は、launchd が Git 管理外の `ingest-run-cycle.local.sh` を呼び、それが repo 内の取り込みプログラムを起動していた。gitignore 済みの次は **まだディスク上に残り得る**。この skill を読んだだけでは消えないし、消したと扱わない。

- `scripts/jp/edinet/ingest-run-cycle.local.sh`
- `scripts/jp/edinet/ingest.local.env`
- `scripts/jp/edinet/local/`
- `scripts/install-launchd.sh` / `scripts/launchd/` / `scripts/blt-scheduled-sync.sh`

切替・削除条件（実施は実行ホストの管理者。この変更だけでは launchd を動かさない）:

1. 新しいラッパーが本 skill の CLI 契約だけで `blt-ingest` を呼び、削除済みの `ingest-common.sh` / `ingest-job-*.sh` / `ingest-run-cycle.sh` を source / exec しないことを確認する。
2. launchd の Program がその新しいラッパーを指す（または旧ラッパーを同じ契約に書き換える）。
3. 旧パスを呼ぶ plist が残っていないことを確認してから、旧 `.local.sh` を消す。
4. 取り込み Mac へこの変更を pull する前に 1–2 を終える。先に pull すると、旧ラッパーが無い Git 管理スクリプトを呼んで定例が止まる。
