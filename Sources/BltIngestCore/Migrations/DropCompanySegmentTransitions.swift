// 年のつなぎ表 company_segment_transitions を削除する。
// 事業別は最新年度だけを使うようになり、報告セグメントが地域別の会社の年のつなぎも地理タグ
// （waterfall/geography の geo_links）で決めるので、配信も取り込みもこの表を読み書きしない。
// DROP TABLE IF EXISTS なので、テーブルが既に無い環境（本番は 2026-12-20 に手で削除済み）でも失敗しない。
// revert は当時のスキーマで表を再作成するのみで、削除されたデータは復元しない。

import FluentKit
import SQLKit

struct DropCompanySegmentTransitions: AsyncMigration {
    var name: String { "BltServerCore.DropCompanySegmentTransitions" }

    func prepare(on database: Database) async throws {
        guard let sql = database as? SQLDatabase else { return }
        try await sql.raw("DROP TABLE IF EXISTS \(ident: "company_segment_transitions")").run()
    }

    func revert(on database: Database) async throws {
        try await CreateCompanySegmentTransitions().prepare(on: database)
    }
}
