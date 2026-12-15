// 保険会社の連結規制ESR（経済価値ベースのソルベンシー比率）の手入力行。公開契約ではなくサーバー内部スキーマ。
// 有報の XBRL に数値タグが無く、会社の開示資料から目視確認して入れる。出典 URL はコードに持たず、行のデータとして持つ。
// 有効行は (code, period_end) ごとに 1 件（revoked_at IS NULL の部分ユニーク）。

import FluentKit
import Foundation

package final class CompanySolvencyRatioRow: Model, @unchecked Sendable {
    package static let schema = "company_solvency_ratios"

    @ID(key: .id)
    package var id: UUID?

    /// 4 桁の銘柄コード（`company_financials` と同じ）。
    @Field(key: "code")
    package var code: String

    /// 決算期末（`years[].fy_end` と同じ `YYYY-MM-DD`）。
    @Field(key: "period_end")
    package var periodEnd: String

    /// 連結の規制ESR（％）。
    @Field(key: "ratio")
    package var ratio: Double

    @Field(key: "source_title")
    package var sourceTitle: String

    @Field(key: "source_url")
    package var sourceURL: String

    @Field(key: "created_by")
    package var createdBy: String

    @Timestamp(key: "created_at", on: .create)
    package var createdAt: Date?

    @OptionalField(key: "revoked_at")
    package var revokedAt: Date?

    package init() {}

    package convenience init(
        code: String, periodEnd: String, ratio: Double, sourceTitle: String, sourceURL: String,
        createdBy: String
    ) {
        self.init()
        self.id = UUID()
        self.code = code
        self.periodEnd = periodEnd
        self.ratio = ratio
        self.sourceTitle = sourceTitle
        self.sourceURL = sourceURL
        self.createdBy = createdBy
    }
}
