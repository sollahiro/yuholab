# 地理タグの保存と公開（行単位の結果テーブル）

`docs/decisions/geo-tags.md` の「反映」で未着手だった、書類・行単位の結果の保存と、公開応答へのキー出力の設計。収益構造カード（世界地図・年度間の接続）の前提。**この文書は設計の提案で、schema 変更の実装はオーナーの確認後に行う。**

## 決めること（提案）
1. **保存先は新しいテーブル `company_breakdown_geo_tags`**。`company_breakdowns` には列を足さない。
   - 理由: 既存テーブルへの ALTER を避ける。`payload` は変えず `cache_version` のバンプも不要（geo-tags.md「反映」）。マスタ・辞書の版が変わっても、このテーブルだけ再計算できる。
2. **主キーは `company_breakdowns` と同じ `"doc_id#axis"`**。1 書類 × 1 軸で 1 行。軸は `geography` と `segment`（`segment_basis=geographic` の行を含む書類）のみ。`same_as: segment` の geography 軸には行を作らない。
3. **解釈は取り込みバッチで行い、読み出し時には計算しない**。決定論（`GeoTags.resolve`）だけを使い、LLM は使わない。

## テーブル
| 列 | 型 | 内容 |
|---|---|---|
| `id` | string（主キー） | `doc_id#axis` |
| `doc_id` / `axis` / `code` | string | 書類・軸・4 桁コード（読み出しの突き合わせ用。company_breakdowns と同じ非正規化） |
| `tags` | JSONB | 行ごとの結果の配列（下記） |
| `master_version` | string | `assets/geo/master.json` の版 |
| `parser_version` | string | 解釈ロジックの版 |
| `unresolved_count` | int | `UNRESOLVED` の行数（品質確認用） |
| `updated_at` | timestamp | 更新時刻 |

`tags[]` の要素（`company_breakdowns.payload.rows` の添字 `row_index` で対応させる）:
```json
{ "row_index": 0, "label_raw": "米国",
  "kind": "KEYS", "keys": ["US"], "parent": "R:NORTH_AMERICA" }
```
`kind` は `KEYS` / `DIFFERENCE`（`base`・`except`）/ `OTHERS`（`parent`）/ `RELATIVE`（`DOMESTIC`・`OVERSEAS`）/ `NON_GEO` / `UNRESOLVED`（`reason`）。`row_kind=segment` の行だけに付け、subtotal / reconciling / EntityTotal の行は含めない。`label_raw` は読み出し時に行と一致するか確かめる（ずれていたら付与しない）。

## 公開応答（互換追加）
`/breakdown?axis=geography|segment` の対象行に、結果があれば `geo` を足す。結果が無い書類・行ではキーごと省略する（既存の応答は変わらない）。
```json
{ "label": "米国", "geo": { "kind": "KEYS", "keys": ["US"], "parent": "R:NORTH_AMERICA" } }
```
- 追加のみで、既存のフィールド・`cache_version`・`apiSkillsSchemaVersion` は据え置く。
- 地図用の「キー → 国の集合」展開はクライアントではなく、マスタを持つ側の別エンドポイントまたは同梱データで提供する（別の決定。ここでは行のキーだけを出す）。

## 取り込みと再計算
- 取り込みバッチ（新しいコマンド）が、`company_breakdowns` の対象行を読み、`GeoTags.resolve` の結果を書く。冪等で、`master_version` と `parser_version` が現行と同じ行は飛ばす。
- 新しい書類は、通常の内訳の取り込みのあとに同じ処理を呼ぶ。過去の書類は既存の定期処理で順次埋まる（専用の一括再取り込みは作らない）。
- 辞書・マスタを更新したときは版が変わり、次の定期処理で自動的に再計算される。

## 検査
- 既存の `scripts/geo/validate_geo_seed.py` に加え、書類単位で「未解決の金額比率」を出す（金額加重。geo-tags.md の評価方針に合わせる）。
- 行の添字・`label_raw` の不一致は書き込み時に落とす（部分書き込みをしない）。

## 範囲外（別の決定）
- 年度間の接続（同じ・分割・合流・範囲拡大）の判定と、その公開形。この表の `keys` / `DIFFERENCE` を入力にして、別途設計する。
- 世界地図の国ポリゴンとキー展開の配信方法。

## 実装の段取り（確認後）
1. migration（新テーブル）と `CompanyBreakdownGeoTags` モデル。
2. 結果の組み立てと書き込み（取り込みバッチ）と、そのテスト。
3. 読み出し（`loadStoredBreakdown`）で `geo` を付与するテストと、`docs/breakdown.md`・API 説明の更新。
