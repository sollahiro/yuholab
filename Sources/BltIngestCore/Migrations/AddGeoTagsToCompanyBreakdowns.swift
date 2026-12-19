// company_breakdowns に行ごとの地理タグの列を追加する（docs/decisions/geo-tag-storage.md）。
// geo_tags は GeoRowTag の配列（JSONB）、geo_version は作ったときの版。どちらも nullable・既定値なしで、
// 既存行は NULL のまま。保存時のタグ付けと定期処理の埋め戻しで埋まる。

import BltStoreCore
import FluentKit

struct AddGeoTagsToCompanyBreakdowns: AsyncMigration {
    // 既存の migration と同じ規則（MigrationNameStabilityTests）。
    var name: String { "BltServerCore.AddGeoTagsToCompanyBreakdowns" }

    func prepare(on database: Database) async throws {
        // SQLite（テスト）は 1 文で 1 列しか足せない。
        try await database.schema(CompanyBreakdown.schema).field("geo_tags", .json).update()
        try await database.schema(CompanyBreakdown.schema).field("geo_version", .string).update()
    }

    func revert(on database: Database) async throws {
        try await database.schema(CompanyBreakdown.schema).deleteField("geo_version").update()
        try await database.schema(CompanyBreakdown.schema).deleteField("geo_tags").update()
    }
}
