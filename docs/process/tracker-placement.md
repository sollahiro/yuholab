# 課題と進捗の置き場所

2026-12-26 時点の置き場所。旧課題管理のチケット番号やそのホスト名は Git に新たに書かない（`scripts/ci/cichecks.py` の tracker-ref。baseline は shrink-only）。

旧トラッカー Sheet（実害・現在地・バックログ）は 2026-12-26 に廃止した。生きている進捗は GitHub Issues とプロジェクトのメモで管理する。

| 種類 | 正本 |
|---|---|
| 決定・契約・プロセス | このリポジトリの `docs/`（および `.agents/`） |
| 実装不具合・コード作業・生きている進捗・手動作業 | GitHub Issues（`sollahiro/yuholab`、HAPIS は `sollahiro/hapis`） |
| 実害（有報と公開面の不一致） | GitHub Issues（`sollahiro/yuholab`、ラベル `実害`） |
| コード変更 | GitHub PR |

新しい実害はラベル `実害` を付けた GitHub Issue に書く（コード・書類・フィールド・期待値と実際の値・出典箇所を本文に残す）。件数やゲートの数字は Git に書かない。
