# 有報LAB リブランディング方針

出典: 旧課題管理のチケット（移行日 2026-11-12）。当時の題名: 有報LAB リブランディング計画（表に出る名称を移行、blt 接頭辞は維持）。
この文書は決定・契約の正本としてリポジトリで維持する。件数や進捗の最新値はここに書かない。

## 方針（2026-10-27 決定）

* 製品名として表に出るもの（API、MCP、ドキュメント、フィード）は「有報LAB」に統一する。
* 内部の `blt` 接頭辞は **Business Line Terminal** の略として残す（`blt-ingest`、`BLT_*` 環境変数、`blt_reader` / `blt_feed_reader` ロール）。旧課題管理のチームキーも同じ略だったが、いまの正本はリポジトリのこの文書と `AGENTS.md`。
* 「blt は Business Line Terminal の略」と `AGENTS.md` に明記し、エージェントが旧ブランドの残りとして消さないようにする。
* 英字の識別子は `yuholab`（ドメインに合わせる）。`yuho-lab` にはしない（`AGENTS.md` で確定）。

## 現状（読み取り調査 2026-10-27、以降の進捗は GitHub Issues）

* 調査時点: blue-ticker @ `3a5fe026` で約1,700か所、hapis @ `21ca050` で約135か所（28ファイル）の表記が残っている。
* iOS の表示名（`CFBundleDisplayName`）と法務ページ（`yuholab.com`）は対応済み。`sollahiro.com/blue-ticker/*` は 301 で残している。
* 内蔵 MCP は 2026-11-08 に廃止。公開コネクタは HAPIS 側。

## 残作業（壊れるものはほぼない表示名・ドキュメント）

- [ ] README、docs、`AGENTS.md`、`.agents/**` に残る「Blue Ticker」「ブルーティッカーAPI」表記を「有報LAB」に変更（新たに旧名を書かない）
- [x] `blt` の意味（Business Line Terminal）をルールに一行追加
- [x] GitHub リポジトリ名を `sollahiro/yuholab` に変更（2026-11-15）。旧URLは GitHub が転送する。コード内のリファラURLとドキュメントは追随済み
- [ ] 公開フィード `feed.sollahiro.com/blue-ticker/...` のパスを移行（購読者側が壊れるので 301 で並行させる）

## リポジトリ内の旧名の整理（2027-01-02）

フォルダ・ファイル・型・モジュール・環境変数の旧名は改名した。内部の名前は `blt`、アプリ（`Apps/`）は製品名の `YuhoLAB` にそろえる。

| 旧 | 新 |
|---|---|
| `Apps/BlueTicker`（Xcode のプロジェクト・スキーム・ターゲット） | `Apps/YuhoLAB`（`YuhoLAB`） |
| `Sources/BlueTicker`（モジュール `BlueTickerCore`） | `Sources/BltCore`（`BltCore`） |
| `SwiftTests/BlueTickerTests` | `SwiftTests/BltCoreTests` |
| `BLUE_TICKER_ASSETS_PATH` / `BLUE_TICKER_USER_DATA_PATH` | `BLT_ASSETS_PATH` / `BLT_USER_DATA_PATH` |
| `blueTickerVersion` | `bltVersion` |
| SwiftPM パッケージ名 `BlueTicker` | `blt` |
| `~/.config/blue-ticker` | `~/.config/blt` |

次は変えると保存データ・公開 URL・取り込みが壊れるので残す。

| 識別子 | 残す理由 |
|---|---|
| Bundle ID `com.sollahiro.BlueTicker` | App Store の同一アプリとして更新するため |
| CloudKit `iCloud.com.sollahiro.BlueTicker` | ユーザーのリストの同期データ |
| Keychain service `com.sollahiro.BlueTicker.*` | 端末に保存済みのトークンと App Attest の鍵 |
| R2 `blue-ticker-raw-xbrls` / `blue-ticker-icons` | バケットは改名できない（コピーと切り替えが必要） |
| `feed.yuholab.com/blue-ticker/edinet-filings.xml` | 公開中のアプリと RSS 購読者が読んでいる |
| `/blue-ticker`（`/privacy`・`/terms`）の 301 | 旧 URL からの転送 |
| HAPIS の Worker 名・slug（`hapis-blue-ticker-*`） | `sollahiro/hapis` 側の資源 |

## 関連

Claude Connectors Directory への掲載は公開 MCP の出荷面。進捗はGitHub Issues（置き場は `docs/process/tracker-placement.md`）。
