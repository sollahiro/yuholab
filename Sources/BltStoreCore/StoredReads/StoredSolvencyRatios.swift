import FluentKit
import Foundation
import SQLKit

/// 有効な手入力の連結規制ESR（％）を決算期末ごとに返す。行が無い・テーブルが無い（未 migrate）ときは空。
/// financials の読み取りを、このテーブルの有無で失敗させない。
package func loadSolvencyRatios(code: String, db: Database) async -> [String: Double] {
    guard
        let rows = try? await CompanySolvencyRatioRow.query(on: db)
            .filter(\.$code == code)
            .filter(.sql(SQLRaw("revoked_at IS NULL")))
            .all()
    else { return [:] }
    return Dictionary(rows.map { ($0.periodEnd, $0.ratio) }, uniquingKeysWith: { first, _ in first })
}
