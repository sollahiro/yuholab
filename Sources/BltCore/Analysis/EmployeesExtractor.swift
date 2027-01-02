import Foundation
import SwiftSoup

struct EmployeesResult {
    var current: Double?
    var prior: Double?
    var method: String
    var scope: String
}

enum EmployeesExtractor {

    static func extract(fieldSet: FieldSet, tagElements: XbrlTagElements) -> EmployeesResult {
        var item = resolveItem(fieldSet, tags: Xbrl.employeeTags)
        var forceNonConsolidated = false
        // 連結の当期値が空（xsi:nil）で前期値だけ残る提出者（6016 ジャパンエンジン 2023/03:
        // 連結が前期 345 のみ・当期は提出会社 355 のみ開示）は、連結の前期値が非連結の
        // フォールバックを塞ぐため current が nil になる。当期の非連結値があればそれを使う。
        if item.current == nil {
            let nc = resolveItemPreferCurrent(
                fieldSetFromNonConsolidatedInstant(tagElements), tags: Xbrl.employeeTags)
            if nc.current != nil {
                item = nc
                forceNonConsolidated = true
            }
        }
        guard let tag = item.tag else {
            return EmployeesResult(current: nil, prior: nil, method: "not_found", scope: "unknown")
        }
        let ctxMap = tagElements[tag] ?? [:]
        let scope: String = forceNonConsolidated ? "nonconsolidated" : ctxMap.keys.contains(where: {
            ContextHelpers.isConsolidatedInstant($0) || ContextHelpers.isConsolidatedPriorInstant($0)
        }) ? "consolidated" : "nonconsolidated"
        return EmployeesResult(current: item.current, prior: item.prior, method: "direct", scope: scope)
    }
}
