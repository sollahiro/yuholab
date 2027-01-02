# 有報LAB

日本の上場企業の有価証券報告書などを EDINET から取り込み、財務データとして提供するサービスです。このリポジトリには、取り込みツールと REST API（Swift）、iOS アプリ、MCP コネクタの公開定義が入っています。

## 使う

| 入口 | 場所 |
|---|---|
| iOS アプリ | [App Store](https://apps.apple.com/jp/app/id6807425773) |
| AI アシスタント（MCP） | `https://mcp.yuholab.com/mcp`（Google アカウントでサインイン。[使えるツール](https://yuholab.com/connector)） |
| 紹介サイト | [yuholab.com](https://yuholab.com)（[利用規約](https://yuholab.com/terms)・[プライバシー](https://yuholab.com/privacy)） |

REST API の本番ホストは保護されていて、直接は利用できません。

## できること

- 銘柄検索と短い会社説明
- 年次の財務サマリーと増減分析
- 事業別・地域別・従業員などの内訳
- 財務諸表本体、注記、株式の情報
- 提出書類の一覧と新着

## 仕組み

```mermaid
flowchart LR
    edinet[("EDINET")] --> ingest["blt-ingest（Mac）"]
    ingest --> local[("Postgres 正本")]
    local -->|publish| neon[("Neon 公開用")]
    neon --> server["blt-server（REST）"]
    server --> hapis["HAPIS ゲートウェイ"]
    hapis --> ios["iOS アプリ"]
    hapis --> mcp["MCP コネクタ"]
```

内部の抽出・解析ロジックは **BLT**（Business Line Terminal）と呼び、`blt-*` の名前はこの略です。公開の入口になる HAPIS は別リポジトリ（[sollahiro/hapis](https://github.com/sollahiro/hapis)）です。

## リポジトリ構成

| 場所 | 中身 |
|---|---|
| `Sources/` | 抽出・解析、取り込み（`blt-ingest`）、配信（`blt-server`） |
| `SwiftTests/`・`smoke/` | テストと期待値 |
| `Apps/BlueTicker/` | iOS アプリ |
| `hapis/` | ゲートウェイと MCP に出す範囲の定義（[説明](hapis/README.md)） |
| `workers/` | 紹介・規約ページと RSS フィードの Cloudflare Worker |
| `assets/` | 検索や分類に使う辞書とマスタ |
| `docs/` | 設計と契約 |

## ローカルで動かす

Swift 6.1 を使います。データベースがなくても、サーバーの起動と企業検索は試せます。

```bash
swift build --product blt-server
BLT_EDINET_API_KEY=dev-local-dummy ./.build/debug/blt-server   # http://127.0.0.1:3000
```

別のターミナルから呼びます。`127.0.0.1` では認証はありません。

```bash
curl "http://127.0.0.1:3000/v1/companies?q=7203"
curl "http://127.0.0.1:3000/v1/skills"   # API の一覧
```

財務データを返すには、取り込み済みの Postgres を `DATABASE_URL` で指定します（未指定は 503）。用意の手順は [local-rest-testing](.agents/skills/local-rest-testing/SKILL.md)、環境変数の一覧は [`.env.example`](.env.example) にあります。EDINET から実際に取得するには、EDINET の API キーが必要です。

テストは `swift test` です（[CI の内容](docs/ci-checks.md)）。iOS アプリのビルド条件は [`docs/ios-client.md`](docs/ios-client.md) にあります。

## 主な API

| パス | 内容 |
|---|---|
| `GET /v1/companies?q=` | 企業検索 |
| `GET /v1/companies/{code}/overview` | 会社説明 |
| `GET /v1/companies/{code}/financials` | 年次の財務サマリー（`?fields=sales,operating_profit` で項目を指定） |
| `GET /v1/companies/{code}/waterfall` | 年次の増減分析 |
| `GET /v1/companies/{code}/breakdown?axis=` | 内訳 |
| `GET /v1/companies/{code}/statement` | 財務諸表と注記 |
| `GET /v1/companies/{code}/filings` | 提出書類一覧 |

すべてのパスは [`docs/architecture.md`](docs/architecture.md) にあります。

## ドキュメント

- 設計: [architecture](docs/architecture.md)・[statement](docs/statement.md)・[breakdown](docs/breakdown.md)
- 認証と互換性: [api-auth](docs/api-auth.md)・[api-compatibility](docs/api-compatibility.md)
- 開発と運用（AI エージェント向けを含む）: [`AGENTS.md`](AGENTS.md)・[`.agents/skills/`](.agents/skills/)

## 免責事項

本ソフトウェアおよび提供される情報は、投資判断の参考として提供されるものであり、投資の勧誘を目的としたものではありません。最終的な投資判断は、必ず利用者ご自身の責任において行ってください。データは EDINET の提出書類を加工したもので、原本と異なる場合があります。

## ライセンス

[MIT](LICENSE)。Developed by [sollahiro](https://github.com/sollahiro)
