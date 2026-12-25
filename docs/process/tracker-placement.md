# 課題と進捗の置き場所

2026-11-12 時点の置き場所。旧課題管理のチケット番号やそのホスト名は Git に新たに書かない（`scripts/ci/cichecks.py` の tracker-ref。baseline は shrink-only）。

生きている進捗・バックログ・運用の正本は **オーナー管理のトラッカー Sheet** とする。URL はここだけに置く。

[オーナー管理のトラッカー Sheet](https://docs.google.com/spreadsheets/d/1r4ppxOmTLAdMcizHE9oLBXqvz6cNYSGvYZgGZ5q28vs/edit)

| 種類 | 正本 |
|---|---|
| 決定・契約・プロセス | このリポジトリの `docs/`（および `.agents/`） |
| 実装不具合・コード作業 | GitHub Issues（`sollahiro/yuholab`） |
| 実害（有報と公開面の不一致） | GitHub Issues（`sollahiro/yuholab`、ラベル `実害`）。旧 Sheet のタブ「実害トラッカー」は 2026-12-25 に廃止し、アーカイブとして残す（更新しない） |
| 生きている進捗・運用・手動作業・非コードのバックログ | 同 Sheet の「現在地」「BLT バックログ」 |

新しい実害はラベル `実害` を付けた GitHub Issue に書く（コード・書類・フィールド・期待値と実際の値・出典箇所を本文に残す）。他の文書からは「オーナー管理のトラッカー Sheet」（現在地・バックログ）と呼び、このファイルへ辿る。
