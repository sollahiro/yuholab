# 地理タグの保存と公開（行単位の結果テーブル）

`docs/decisions/geo-tags.md` の「反映」で未着手だった、書類・行単位の結果の保存と、公開応答へのキー出力の設計。収益構造カード（世界地図・年度間の接続）の前提。**この文書は設計の提案で、schema 変更の実装はオーナーの確認後に行う。**

## 決めること（提案）
1. **保存先は `company_breakdowns` に足す列**（`geo_tags` JSONB と `geo_version` 文字列。どちらも NULL 可・既定値なし）。新しいテーブルは作らない。
   - 1 書類 × 1 軸の行と一緒に持つので、読み出しで結合が要らず、内訳を保存する処理と同じ場所で書ける。
   - NULL 可で既定値なしの列追加は Postgres では瞬時に終わる。`payload` は変えず、`cache_version` のバンプも不要（geo-tags.md「反映」）。
2. **新しい書類は、内訳を保存する処理（`storeBreakdown`）と一緒にタグ付けする**。すでに列に値がある行は、そのまま読むだけで再計算しない。
3. **まだ列が空の既存行は、定期処理（内訳取り込みステージの最後）が `geo_tags` / `geo_version` だけを埋める**（内訳の再抽出はしない）。埋まるまでは応答に `geo` を出さない。
4. 解釈は決定論（`GeoTags.resolve`）だけを使い、LLM は使わない。読み出し時には計算しない。

### 列
| 列 | 型 | 内容 |
|---|---|---|
| `geo_tags` | JSONB（NULL 可） | `{"tags": [行ごとの結果（下記）]}`。配列そのものは Fluent が `jsonb[]` として書いて失敗するので、オブジェクトで包む。対象外の軸・行が無い書類は NULL |
| `geo_version` | string（NULL 可） | `master_version` と `parser_version` を合わせた版（例 `m3.p2`） |

`geo_tags.tags[]` の要素（`payload.rows` の添字 `row_index` で対応）:
```json
{ "row_index": 0, "label_raw": "米国",
  "kind": "KEYS", "keys": ["US"], "parent": "R:NORTH_AMERICA" }
```
`kind` は `KEYS` / `DIFFERENCE`（`base`・`except`。応答の `base` は 1 つなら文字列、複数なら配列。保存は常に配列）/ `OTHERS`（`parent`）/ `RELATIVE`（`DOMESTIC`・`OVERSEAS`）/ `NON_GEO` / `UNRESOLVED`（`reason`）。`row_kind=segment` の行だけに付け、subtotal / reconciling / EntityTotal の行は含めない。対象の軸は `geography` と `segment`（`segment_basis=geographic` の行）。`same_as: segment` の geography 軸は NULL。`label_raw` は読み出し時に行と一致するか確かめる（ずれていたら付与しない）。

内訳を再抽出して保存するとき（`payload` が変わるとき）は、同じ処理の中で `geo_tags` を作り直す（古いタグを残さない）。

## 公開応答（互換追加）
`/breakdown?axis=geography|segment` の対象行に、結果があれば `geo` を足す。結果が無い書類・行ではキーごと省略する（既存の応答は変わらない）。
```json
{ "label": "米国", "geo": { "kind": "KEYS", "keys": ["US"], "parent": "R:NORTH_AMERICA" } }
```
- 追加のみで、既存のフィールド・`cache_version`・`apiSkillsSchemaVersion` は据え置く。
- 地図用の「キー → 国の集合」展開はクライアントではなく、マスタを持つ側の別エンドポイントまたは同梱データで提供する（別の決定。ここでは行のキーだけを出す）。

## 取り込みと再計算
- 新しい書類: `storeBreakdown` が `payload` と一緒に `geo_tags` / `geo_version` を書く。
- 既存の書類: 定期処理が、`geo_version` が NULL または現行と違う行を読み、`geo_tags` / `geo_version` だけを更新する（冪等。専用の一括再取り込みは作らない）。
- 辞書・マスタを更新したときは版が変わり、次の定期処理で自動的に再計算される。

## 検査
- 既存の `scripts/geo/validate_geo_seed.py` に加え、書類単位で「未解決の金額比率」を出す（金額加重。geo-tags.md の評価方針に合わせる）。
- 行の添字・`label_raw` の不一致は書き込み時に落とす（部分書き込みをしない）。

## 範囲外（別の決定）
- 年度間の接続（同じ・分割・合流・範囲拡大）の判定と、その公開形。この表の `keys` / `DIFFERENCE` を入力にして、別途設計する。
- 世界地図の国ポリゴンとキー展開の配信方法。

## 実装の段取り（確認後）
1. migration（`company_breakdowns` に 2 列）と `CompanyBreakdown` モデルの追加。
2. 結果の組み立てと、`storeBreakdown` での書き込み、定期処理での埋め戻しと、そのテスト。
3. 読み出し（`loadStoredBreakdown`）で `geo` を付与するテストと、`docs/breakdown.md`・API 説明の更新。
