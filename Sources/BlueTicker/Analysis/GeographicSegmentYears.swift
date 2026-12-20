// 報告セグメントが地域別の書類の行を、年次推移（`waterfall/geography`）の年に読み替え、
// 隣り合う年の行を地理タグ（`GeoRowTag`）の国の集合でつなぐ。名前の一致は使わない。
// つなぎ方は docs/decisions/geo-tags.md の「年度間の連続性」に沿う（同じ集合なら連続、重なれば枝分かれ）。

import Foundation

public enum GeographicSegmentYears {
    /// 1 行。`tag` は地理タグ（無ければ nil）。
    public struct Row: Equatable, Sendable {
        public var label: String
        public var value: Double
        public var tag: GeoRowTag?
    }

    /// 区分の行がすべて `segment_basis=geographic`（2 行以上）で、外部売上のある行が 2 行以上のときの行。
    /// それ以外（事業別・単一・外部売上なし）は nil。
    public static func rows(fromGeographicSegments payload: BreakdownSnapshotPayload) -> [Row]? {
        guard payload.axis == breakdownAxisSegment else { return nil }
        let segments = payload.rows.enumerated().filter { $0.element.rowKind == "segment" }
        guard segments.count >= 2,
            segments.allSatisfy({ $0.element.segmentBasis == breakdownSegmentBasisGeographic })
        else { return nil }
        let tags = GeoRowTagging.tags(for: payload) ?? []
        let tagByIndex = Dictionary(tags.map { ($0.rowIndex, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = segments.compactMap { index, row -> Row? in
            guard let value = row.externalSales?.value, value > 0 else { return nil }
            return Row(label: row.label, value: value, tag: tagByIndex[index])
        }
        return rows.count >= 2 ? rows : nil
    }

    /// 行ごとの国の集合。決められない行（解けない・地理でない・範囲が空）は nil。
    /// 「その他」は、親の国から同じ年の他の行の国を除いた残り。国内は日本、海外は世界から日本を除いた範囲。
    public static func countrySets(_ rows: [Row]) -> [Set<String>?] {
        let direct: [Set<String>?] = rows.map { row in
            guard let tag = row.tag else { return nil }
            switch tag.kind {
            case "KEYS":
                let set = tag.keys.reduce(into: Set<String>()) { $0.formUnion(countries(of: $1)) }
                return set.isEmpty ? nil : set
            case "DIFFERENCE":
                let base = tag.base.reduce(into: Set<String>()) { $0.formUnion(countries(of: $1)) }
                let removed = tag.except.reduce(into: Set<String>()) { $0.formUnion(countries(of: $1)) }
                let set = base.subtracting(removed)
                return set.isEmpty ? nil : set
            case "RELATIVE":
                return tag.keys.contains(GeoTags.domestic) ? ["JP"] : nil
            default:
                return nil
            }
        }
        return rows.enumerated().map { index, row in
            if let set = direct[index] { return set }
            guard let tag = row.tag else { return nil }
            let others = direct.enumerated().filter { $0.offset != index }.reduce(into: Set<String>()) {
                if let set = $1.element { $0.formUnion(set) }
            }
            if tag.kind == "OTHERS", let parent = tag.parent, parent != GeoTags.world {
                let set = countries(of: parent).subtracting(others)
                return set.isEmpty ? nil : set
            }
            if tag.kind == "RELATIVE", tag.keys.contains(GeoTags.overseas) {
                let set = countries(of: GeoTags.world).subtracting(["JP"]).subtracting(others)
                return set.isEmpty ? nil : set
            }
            return nil
        }
    }

    private static func countries(of key: String) -> Set<String> {
        key == GeoTags.world ? Set(GeoTags.allCountryKeys()) : GeoTags.countries(of: key)
    }

    /// 前の年（`older`）と今の年（`newer`）の行を、国の集合が重なるものどうしでつなぐ。
    /// `kind` は、同じ集合なら `same`、重なるだけなら `overlap`（枝分かれ・まとまり）。
    public static func links(older: [Row], newer: [Row]) -> [[String: Any]] {
        let olderSets = countrySets(older)
        let newerSets = countrySets(newer)
        var out: [[String: Any]] = []
        for (n, newRow) in newer.enumerated() {
            guard let newSet = newerSets[n] else { continue }
            for (o, oldRow) in older.enumerated() {
                guard let oldSet = olderSets[o], !oldSet.isDisjoint(with: newSet) else { continue }
                out.append([
                    "from": oldRow.label, "to": newRow.label,
                    "kind": oldSet == newSet ? "same" : "overlap",
                ])
            }
        }
        return out
    }
}
