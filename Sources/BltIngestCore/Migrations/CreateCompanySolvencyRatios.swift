// 保険会社の連結規制ESR（手入力）のテーブル。有効行は (code, period_end) の部分ユニーク。
// CREATE INDEX IF NOT EXISTS にする（autoMigrate のタイムアウト付きリトライで重複名エラーにしない）。

import BltStoreCore
import FluentKit
import SQLKit

struct CreateCompanySolvencyRatios: AsyncMigration {
    func prepare(on database: Database) async throws {
        try await database.schema(CompanySolvencyRatioRow.schema)
            .id()
            .field("code", .string, .required)
            .field("period_end", .string, .required)
            .field("ratio", .double, .required)
            .field("source_title", .string, .required)
            .field("source_url", .string, .required)
            .field("created_by", .string, .required)
            .field("created_at", .datetime)
            .field("revoked_at", .datetime)
            .create()

        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw(
            """
            CREATE UNIQUE INDEX IF NOT EXISTS company_solvency_ratios_active_uniq
            ON company_solvency_ratios (code, period_end)
            WHERE revoked_at IS NULL
            """
        ).run()
    }

    func revert(on database: Database) async throws {
        if let sql = database as? SQLDatabase {
            try await sql.drop(index: "company_solvency_ratios_active_uniq").ifExists().run()
        }
        try await database.schema(CompanySolvencyRatioRow.schema).delete()
    }
}
