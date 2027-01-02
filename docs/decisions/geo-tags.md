# 地理タグ（地域ラベルの正規化）

開示どおりのラベル（`labelRaw`）はそのまま保持し、裏側にキーを付ける。キーは `assets/geo/` の seed で管理する。件数や進捗は書かない（棚卸しの数字はGitHub Issues とプロジェクトのメモにある）。

## 用途（優先順）
1. 表記揺れの正規化（最優先）
2. 年度間の連続性の判定（同じ会社の行のキー集合が同じなら連続）
3. 世界地図への地域別売上の表示（キーの粒度のまま塗る。国への按分はしない）

## データ（`assets/geo/`）
- `master.json`: エンティティ（`COUNTRY` ISO alpha-2 / `REGION` `R:` / `GROUP` `G:` / 疑似キー `DOMESTIC`・`OVERSEAS`（相対）と `OTHERS`（残余））と関係（`CONTAINS` / `OVERLAPS` / `SIMILAR_TO`、`scheme`、`valid_from/to`）。国集合への展開は `CONTAINS` をたどる。
- `aliases.json`: 正規化済みラベル（NFKC・空白除去）→ 解釈結果。解釈結果の `kind`:
  - `KEYS`: `keys`（並記は配列）と任意の `parent`（文脈。キーの一部ではない）
  - `DIFFERENCE`: `{base, except[]}`（`アジア(中国除く)`）。除外は配列にしない
  - `OTHERS`: `parent` の残余（`その他(アジア)` → `OTHERS` + `R:ASIA`）
  - `RELATIVE`: `DOMESTIC` / `OVERSEAS`
  - `NON_GEO`: 地理でないラベル（セグメント区分・ブランド名・販売形態）
  - `UNRESOLVED`: 無理にタグを付けない（`reason` を持つ）
- 検査: `python3 -I scripts/geo/validate_geo_seed.py [--labels <label TSV>]`。キーの実在、循環、国への展開、名前の衝突、カバー率を見る。

## 解釈規則
1. 複合地域（欧米・アジア・オセアニア・EMEA・中華圏など）は開示どおりの範囲を `R:` / `G:` として登録し、標準の国集合へは展開しない。
2. 「子(親)」「親/子」はキー＝子、親は `parent`（検証と「その他」の基準だけに使う）。`中国(アジア)` → `CN`。
3. 「その他」系は `OTHERS` + `parent`（`その他(アジア)`・`アジアその他`・`その他アジア` → `OTHERS` + `R:ASIA`）。範囲（何を除いた残りか）は書類内の構成が揃うまで確定しない。ただし「X他」「X・その他」「X及びその他」は親の残りではなく成分の並記（`keys` = [X, `OTHERS`]）。
4. 括弧内が上位地域なら補足として捨てる。演算子として読むのは「除く／以外／を除く」（DIFFERENCE）と「含む」（`中国(香港含む)` → `CN`,`HK`）だけ。
5. 誤記は通常の別名として登録する（種別は設けない）。
6. 台湾・香港は明記がなければ含めない（`中国` は `CN` のみ）。
7. 会社固有の地域名は、マスタの地域の和に落とす（`NWE` → 北欧 ∪ 西欧）。落とせないものだけ会社限定の別名。
8. 国内／海外は `DOMESTIC` / `OVERSEAS` だけ。売上先か拠点かはキーに持たせず、軸から導く。
9. 入れ子行は既存の構造を使う。`category_group`（親）と `category`（子）がある行は 2・3 の規則で `parent` を作る。親に「うち〜」が重なった行（`row_kind=subtotal`）は内数であり加算しない（キーは付ける）。
10. 並記は `keys` の配列、除外は `{base, except}`。
11. 同じ書類で北米と米国が並ぶとき、親子（米国が `subtotal`）は内数として扱う。兄弟（どちらも `segment`）は、兄弟の和が合計に一致するなら `北米` は `{base: R:NORTH_AMERICA, except: [US]}` と読む（`CONTEXTUAL`）。和が合わないときだけ `needs_review`。数値で決まるものは人手に回さない。
12. 連続性の判定: 同じ会社の行のキー集合が同じなら連続。`OTHERS` は、同じ年に並ぶ他のキーが同じときだけ連続。

## 対象
- `geography` 軸と、`segment` 軸の `segment_basis=geographic` の行。いずれも `row_kind=segment` の行だけ（subtotal / reconciling / EntityTotal にはキーを付けない）。
- `geography` 軸が `same_as: segment` のときは値を複製せず、segment 側の行にだけ付ける。

## 地域の範囲
- 北米＝米国・カナダ・メキシコ。北中米＝北米 ∪ 中米・カリブ。中南米＝中米・カリブ ∪ 南米 ∪ メキシコ。
- アジアはオセアニアも中東も含まない。中東（＝中近東）は独立した地域。
- 欧州はロシア・CIS を含まず、トルコを含む。EMEA＝欧州 ∪ CIS ∪ 中東 ∪ アフリカ。
- メキシコ（北米・中南米）とトルコ（欧州・中東）は重なりを許す。1行は開示されたキーを1つ（または並記の配列）しか持たないので、二重計上にはならない。

- タグの版（`geo_version`）は、ラベルの読み方（別名・名称・キーどうしの包含）から決まる。地域に含まれる国の一覧はタグに保存しないので、一覧を変えても版は変わらない。
- `"mapOnly": true` の国は、地図の塗り分けだけに使い、名称をラベルの解釈に使わない。

## 反映
- 結果は payload に入れない（`cache_version` のバンプと再取り込みを避ける）。別テーブルまたは読み出し時の付与とし、`master_version` と `parser_version` を持たせる。
- 実行は取り込みのバッチ。読み出し時には計算しない。
- 評価は、人手で確定した正解セットとの金額加重の一致率で行う（日本を除いた分母でも出す）。
- Swift: `GeoTags.resolve`（`Sources/BltCore/Analysis/Geography/GeoTag.swift`）が辞書→マスタ名→構造規則（括弧・スラッシュ・並記・「その他」）の順に解く。seed は `GeoTagSeed.generated.swift` に埋め込む（`python3 -I scripts/geo/generate_swift_seed.py`。JSON が正本で、同期は `GeoTagTests` が検査する）。
- `GeographyRegion`（地域別売上の推移）は `GeoTags` で解いてから既存の粗い区分コードへ寄せる。区分コードに寄せられないとき（解けない・国だけ）は従来の語の辞書へ落とす。API の形と区分コードは変えない。
- 書類・行単位の結果テーブルと公開 API へのキー出力は未着手。

## 地図データの配信
- 形状はアプリ同梱。`python3 -I scripts/geo/build_map_asset.py <Natural Earth 110m geojson> <out.json>` で作る（辞書の国キーに合わせ、110m に無い小国・地域は点にする）。
- 展開表（地域・グループのキー → 国）は `GET /v1/geo/regions`（`docs/api-compatibility.md`）。辞書と同じ版で配信するので、辞書の更新はアプリのリリースなしで地図に反映される。`OTHERS` は展開せず、アプリが塗られていない領域全体として扱う。
