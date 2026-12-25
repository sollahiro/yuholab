# blt-server ロードマップ

**方針・ゴール・非ゴールの索引**。構成は `docs/architecture.md`、手順は `.agents/skills/deploy/SKILL.md`、cache 床は各 Contract 定数（バンプ規則は `.agents/rules/versioning.md`）、経緯は Git。

サイクル段階・本番件数・公開ゲート・残作業の現在地はGitHub Issues（置き場は `docs/process/tracker-placement.md`）。Git に件数や TODO チェックリストを置かない。

## 方針

- **REST `/v1` が契約の正**。製品面は REST・iOS・公開 MCP コネクタ（HAPIS `mcp/` が HAPIS ゲートウェイ経由で REST を呼ぶ。Claude を先に、次に ChatGPT）。
- Core はサーバー専用にしない（テスト・ingest 計算と共有）。
- 公開入口は HAPIS（`public-api.md`）。機能単位の有料マスクは採らない。
- Summary の水準値は **Statement / Note / Breakdown → financials** 組立（`financials-summary-separation.md`）。Waterfall も同行走査のため同じ切替に乗る。

read 床・バンプ規則は `.agents/rules/versioning.md` のみ（ここへ値を書かない）。床の引き上げは旧版 stale 消化後。

## ゴール / 非ゴール

**ゴール**: ユーザー向け実行を blt-server（remote）へ集約（達成）。近傍は REST の安定と iOS。

**非ゴール**: 各サブコマンドへの backend 選択、床の「現行から N つ前」機械オフセット、`CacheManager` と EDINET external の無理な単一抽象化、数値 facts の Neon / R2 永続（生 XBRL L2 から再導出する。進捗はGitHub Issues）。blt-server に MCP を持たせること（公開コネクタは HAPIS 側。内蔵 MCP は 2026-11-08 に廃止）。

## 関連

`architecture.md` · `public-api.md` · `api-auth.md` · `api-compatibility.md` · `breakdown.md` · `statement.md` · `financials-summary-separation.md` · `ios-client.md` · `.agents/rules/versioning.md` · `.agents/skills/deploy/SKILL.md` · `.agents/skills/production-ingest/SKILL.md`
