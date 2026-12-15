// 関係（大株主）テーブル company_relations を削除する。
// 読む公開面（GET /v1/companies/{code}/relations・iOS の株主構成カード・MCP の get-relations）と ingest stage `relations` を廃止したため未使用。
// 削除前に全行を書き出して退避済み（レガシー保管）。生の有報から取り直すこともできる。
// DROP TABLE IF EXISTS なので、テーブルが既に無い環境でも失敗しない。
// revert はテーブルを再作成しない（削除したデータは復元できず、取り込みコードも無い）。

import FluentKit
import SQLKit

struct DropCompanyRelations: AsyncMigration {
    var name: String { "BltServerCore.DropCompanyRelations" }

    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw("DROP TABLE IF EXISTS \(ident: "company_relations")").run()
    }

    func revert(on database: Database) async throws {}
}
