// 業種 KPI テーブル industry_kpi_facts を削除する。
// 読む公開面（/v1/benchmark・比較タブ）を廃止したため未使用。生 XBRL から再導出できる。
// DROP TABLE IF EXISTS なので、テーブルが既に無い環境でも失敗しない。
// revert はテーブルを再作成しない（削除したデータは復元できず、取り込みコードも無い）。

import FluentKit
import SQLKit

struct DropIndustryKpiFacts: AsyncMigration {
    var name: String { "BltServerCore.DropIndustryKpiFacts" }

    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw("DROP TABLE IF EXISTS \(ident: "industry_kpi_facts")").run()
    }

    func revert(on database: Database) async throws {}
}
