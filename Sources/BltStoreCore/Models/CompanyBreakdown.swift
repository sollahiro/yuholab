// 内訳取り込み: 書類1件・軸1つ分の正規化済み事業別/地域別売上スナップショット（BreakdownSnapshotPayload）= 1 行。
// docs/breakdown.md参照。company_filing_sections（有報セクション取り込み,
// 生のsegments/geography表）とは別テーブル。
// ingest の skip は現行 cache_version + !needs_review。LLM の needs_review=true だけ現行版でも再試行する。
// clean LLM の抽出差し替えは行削除または --doc-ids。決定論の破壊的変更だけ cache_version バンプ。
//
// 主キーは "doc_id#axis" の合成文字列（例: "S100XTLJ#product_service"）。本プロジェクトの既存テーブルは
// すべて単一 String ID の慣習（company_filing_sections 等）のため、複合IDではなくこの合成キーで揃える。
// axis が not_found（欠測）の場合は行自体を作らない（欠ける軸は出さない）。

import BlueTickerCore
import FluentKit
import Foundation

package final class CompanyBreakdown: Model, @unchecked Sendable {
    package static let schema = "company_breakdowns"

    /// "\(docID)#\(axis)"。`compositeID(docID:axis:)` で構成する。
    @ID(custom: "id", generatedBy: .user)
    package var id: String?

    /// EDINET docID。抽出元書類。
    @Field(key: "doc_id")
    package var docID: String

    /// "product_service" | "geography"。
    @Field(key: "axis")
    package var axis: String

    /// 4 桁証券コード（read-by-code の突き合わせに使う。company_filing_sections と同じ非正規化）。
    @Field(key: "code")
    package var code: String

    /// 提出日時（EDINET の submitDateTime 文字列）。同一 code の最新書類選択に使う。
    @Field(key: "submit_date_time")
    package var submitDateTime: String

    /// 正規化済みスナップショット（BreakdownSnapshotPayload）。JSONB（SQLite では TEXT）。
    @Field(key: "payload")
    package var payload: BreakdownSnapshotPayload

    /// payload.needsReview の複製。JSONB を掘らずに再処理キューを引くためのトップレベル列。
    @Field(key: "needs_review")
    package var needsReview: Bool

    /// 解決経路（"xbrl_facts" | "revenue_recognition_llm" | "segment_info_llm"）。
    /// `BusinessBreakdownResolver` の判断結果（監査・再計算方針の分岐に使う）。
    @Field(key: "source")
    package var source: String

    /// 生入力（ExtractedBreakdown）+ 採用した分母のみのハッシュ。プロンプト/モデル/スキーマは
    /// 含めない（含めるとプロンプト微修正のたびに正しい行まで再計算対象になってしまう）。
    /// ingest の skip は現行 `cache_version` + `!needs_review`（`content_hash` は見ない）。
    /// clean LLM を新しい抽出で書き直すときは行削除または `--doc-ids`。
    @Field(key: "content_hash")
    package var contentHash: String

    /// 契約スキーマ版（軸別: `productServiceBreakdownCacheVersion` / `geographyBreakdownCacheVersion`）。
    /// 当該軸の決定的経路の破壊的変更のときのみバンプする。
    @Field(key: "cache_version")
    package var cacheVersion: String

    /// LLM 経由の行にのみ添える軽量な監査情報（どの表・期間列・単位・利益開示有無を採用したか）。
    /// 生レスポンス全文のログ化は別途未着手。xbrl_facts 経由の行は nil。
    @OptionalField(key: "llm_audit")
    package var llmAudit: LLMBreakdownAuditPayload?

    /// product_service 軸が解決できなかった理由（`breakdownNotApplicable*`。issue #132）。
    /// `source == breakdownSourceNotApplicable` の行にのみ設定され、この場合 `payload` は
    /// プレースホルダ（`denominator=0`・`rows=[]`）で実データを持たない。read 経路はこのフィールドの
    /// 有無で「実データあり」と「notApplicable（reason付き）」を区別する（`loadStoredBreakdown` 参照）。
    @OptionalField(key: "not_applicable_reason")
    package var notApplicableReason: String?

    /// 行ごとの地理タグ（`GeoRowTagging`。docs/decisions/geo-tag-storage.md）。対象外の軸・書類は NULL。
    /// payload には入れない（`cache_version` を上げずに再計算できるように別列にする）。
    ///
    /// 列は JSONB。`[GeoRowTag]` を `@OptionalField` に直接載せると Fluent が Postgres の配列（`jsonb[]`）
    /// として書いて失敗する（SQLite では通るので気づきにくい）。`GeoRowTagList` のオブジェクトで包んで書く。
    @OptionalField(key: "geo_tags")
    package var geoTagList: GeoRowTagList?

    package var geoTags: [GeoRowTag]? {
        get { geoTagList?.tags }
        set { geoTagList = newValue.map(GeoRowTagList.init(tags:)) }
    }

    /// `geo_tags` を作ったときの版（`GeoRowTagging.version`）。NULL は未計算。
    @OptionalField(key: "geo_version")
    package var geoVersion: String?

    /// 最終更新時刻（正規化・upsert したタイミング）。
    @Timestamp(key: "updated_at", on: .update)
    package var updatedAt: Date?

    package init() {}

    /// id・doc_id・axis を同時に設定する。3つを個別に代入すると呼び出し側の規律だけに
    /// 依存して食い違う余地があるため、この便利イニシャライザ経由を基本にする。
    package convenience init(docID: String, axis: String) {
        self.init()
        self.id = Self.compositeID(docID: docID, axis: axis)
        self.docID = docID
        self.axis = axis
    }

    /// "doc_id#axis" 合成主キー。呼び出し側は必ずこの関数経由で id を組み立てること
    /// （直接文字列結合すると区切り文字の扱いがブレる）。
    package static func compositeID(docID: String, axis: String) -> String {
        "\(docID)#\(axis)"
    }
}

/// `geo_tags` 列の値。JSON 上は `{"tags": [GeoRowTag, ...]}`。
/// 配列をそのまま（または単一値コンテナで）渡すと、Fluent は Postgres の配列（`jsonb[]`）として書くので、
/// キー付きのオブジェクトで包んで JSONB の 1 つの値として書く。
package struct GeoRowTagList: Codable, Sendable, Equatable {
    package var tags: [GeoRowTag]

    package init(tags: [GeoRowTag]) { self.tags = tags }
}
