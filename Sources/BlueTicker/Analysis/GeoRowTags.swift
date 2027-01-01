// 内訳の行ごとの地理タグ（docs/decisions/geo-tag-storage.md）。
// 開示どおりのラベルは変えず、裏側に `GeoTags.resolve` の結果を付ける。決定論だけ（LLM なし）。
// 対象は geography 軸の行と、segment 軸の `segment_basis=geographic` の行（いずれも `row_kind=segment` のみ）。
// segment 軸の区分が全部地域の書類（`isRegionSegmentation`）は、`business` の行にも付ける。
// 結果は `company_breakdowns.geo_tags`（payload には入れない）に、`geo_version` と一緒に保存する。

import Foundation

/// 行1つの結果。`rowIndex` は `payload.rows` の添字。`labelRaw` は読み出し時に行と一致するか確かめる。
public struct GeoRowTag: Codable, Sendable, Equatable {
    public var rowIndex: Int
    public var labelRaw: String
    public var kind: String
    public var keys: [String]
    public var parent: String?
    public var base: [String]
    public var except: [String]
    public var reason: String?

    public init(
        rowIndex: Int, labelRaw: String, kind: String, keys: [String] = [], parent: String? = nil,
        base: [String] = [], except: [String] = [], reason: String? = nil
    ) {
        self.rowIndex = rowIndex
        self.labelRaw = labelRaw
        self.kind = kind
        self.keys = keys
        self.parent = parent
        self.base = base
        self.except = except
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case rowIndex = "row_index"
        case labelRaw = "label_raw"
        case kind, keys, parent, base, except, reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rowIndex = try c.decode(Int.self, forKey: .rowIndex)
        labelRaw = try c.decode(String.self, forKey: .labelRaw)
        kind = try c.decode(String.self, forKey: .kind)
        keys = try c.decodeIfPresent([String].self, forKey: .keys) ?? []
        parent = try c.decodeIfPresent(String.self, forKey: .parent)
        base = try c.decodeIfPresent([String].self, forKey: .base) ?? []
        except = try c.decodeIfPresent([String].self, forKey: .except) ?? []
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
    }

    /// 保存する JSON は空の項目を省く（行数が多いので小さく保つ）。
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rowIndex, forKey: .rowIndex)
        try c.encode(labelRaw, forKey: .labelRaw)
        try c.encode(kind, forKey: .kind)
        if !keys.isEmpty { try c.encode(keys, forKey: .keys) }
        try c.encodeIfPresent(parent, forKey: .parent)
        if !base.isEmpty { try c.encode(base, forKey: .base) }
        if !except.isEmpty { try c.encode(except, forKey: .except) }
        try c.encodeIfPresent(reason, forKey: .reason)
    }

    /// REST/MCP 応答の行に付ける `geo`（`row_index` / `label_raw` は出さない）。空の項目は省く。
    public func geoJSONObject() -> [String: Any] {
        var object: [String: Any] = ["kind": kind]
        if !keys.isEmpty { object["keys"] = keys }
        if let parent { object["parent"] = parent }
        // 1 つなら文字列で返す（公開済みのアプリ 1.3.0 は文字列しか読めず、配列だと応答全体を読めない）。
        if base.count == 1 { object["base"] = base[0] } else if !base.isEmpty { object["base"] = base }
        if !except.isEmpty { object["except"] = except }
        if let reason { object["reason"] = reason }
        return object
    }
}

public enum GeoRowTagging {
    /// 解釈ロジックの版。規則を変えたら上げる。
    public static let parserVersion = "p4"

    /// 保存する版。解釈ロジックの版と、辞書・マスタの内容（seed）から決まる。辞書を更新すると変わり、
    /// 次の定期処理で再計算される。
    public static var version: String { "\(parserVersion).\(GeoTags.seedFingerprint)" }

    /// タグを付ける対象の軸か（geography 軸、または地域の報告セグメントを含む segment 軸）。
    public static func isTaggable(_ payload: BreakdownSnapshotPayload) -> Bool {
        switch payload.axis {
        case breakdownAxisGeography:
            return true
        case breakdownAxisSegment:
            return payload.rows.contains { $0.segmentBasis == breakdownSegmentBasisGeographic }
        default:
            return false
        }
    }

    /// 報告セグメントの区分が全部地域の書類か（2 行以上）。`segment_basis` は member 名のキーワードで決まるので、
    /// 国の member（`UsaReportableSegmentMember` など）は `business` になる。そこで、地域の行が 1 つ以上ある書類は、
    /// 残りの行が表示名から国・地域・「その他」と解ければ、全体を地域の区分として扱う。
    public static func isRegionSegmentation(_ payload: BreakdownSnapshotPayload) -> Bool {
        guard payload.axis == breakdownAxisSegment else { return false }
        let segments = payload.rows.filter { $0.rowKind == "segment" }
        guard segments.count >= 2,
            segments.contains(where: { $0.segmentBasis == breakdownSegmentBasisGeographic })
        else { return false }
        return segments.allSatisfy { row in
            if row.segmentBasis == breakdownSegmentBasisGeographic { return true }
            switch GeoTags.resolve(row.label).kind {
            case .keys, .difference, .others, .relative: return true
            case .nonGeo, .unresolved: return false
            }
        }
    }

    /// 行ごとの結果。対象外の軸・行が無いときは nil（列は NULL のまま）。
    public static func tags(for payload: BreakdownSnapshotPayload) -> [GeoRowTag]? {
        guard isTaggable(payload) else { return nil }
        let onlyGeographic = payload.axis == breakdownAxisSegment && !isRegionSegmentation(payload)
        let targets = payload.rows.enumerated().filter { _, row in
            row.rowKind == "segment" && (!onlyGeographic || row.segmentBasis == breakdownSegmentBasisGeographic)
        }
        // 1 回目は文脈なしで解き、各行のキーを集める。2 回目は他の行のキーを文脈にして解く
        // （「アジア・中国他」は、中国が別の行にあればアジアから中国を除いた範囲）。
        let firstPass = targets.map { index, row in (index, row, resolve(row, siblings: [])) }
        var out: [GeoRowTag] = []
        for (position, entry) in firstPass.enumerated() {
            let (index, row, _) = entry
            var siblings: Set<String> = []
            for (other, item) in firstPass.enumerated() where other != position {
                if item.2.kind == .keys { siblings.formUnion(item.2.keys) }
            }
            let contextual = resolve(row, siblings: siblings)
            out.append(tag(for: row, index: index, resolution: contextual))
        }
        return out.isEmpty ? nil : out
    }

    /// 行の表記から解く。XBRL 由来の行は `labelRaw` が要素名（JapanReportableSegmentsMember など）なので、
    /// 解けなければ表示名 `label` でもう一度解く。それでも解けない「国内〜」（国内食品事業など）は国内とする。
    private static func resolve(_ row: BreakdownRowPayload, siblings: Set<String>) -> GeoResolution {
        // 表示名が「その他」でも、要素名が国内のその他（OtherDomestic…）なら国内の残余。
        if row.category == nil, row.labelRaw.hasPrefix("OtherDomestic") {
            return GeoResolution(kind: .others, parent: GeoTags.domestic)
        }
        let primary = row.category ?? row.labelRaw
        let result = GeoTags.resolve(primary, siblings: siblings)
        if result.kind == .unresolved, row.category == nil, row.label != row.labelRaw {
            let alt = GeoTags.resolve(row.label, siblings: siblings)
            if alt.kind != .unresolved { return alt }
        }
        let name = row.category ?? row.label
        if result.kind == .unresolved, name.hasPrefix("国内"), !name.hasPrefix("国内外") {
            return GeoResolution(kind: .relative, keys: [GeoTags.domestic])
        }
        return result
    }

    private static func tag(for row: BreakdownRowPayload, index: Int, resolution initial: GeoResolution) -> GeoRowTag {
        var resolution = initial
        // 入れ子（親見出し＋子）は、子を解いて親見出しを文脈（parent）にする。
        if row.category != nil, let group = row.categoryGroup, resolution.kind == .keys,
            resolution.parent == nil
        {
            let parent = GeoTags.resolve(group)
            if parent.kind == .keys, parent.keys.count == 1, resolution.keys != parent.keys {
                resolution.parent = parent.keys[0]
            }
        }
        return GeoRowTag(
            rowIndex: index, labelRaw: row.labelRaw, kind: resolution.kind.rawValue,
            keys: resolution.keys, parent: resolution.parent, base: resolution.base,
            except: resolution.except, reason: resolution.reason)
    }

    /// 保存済みの結果を行に付ける。`label_raw` が一致する行だけに付け、ずれた結果は捨てる。
    public static func geoObjects(rowCount: Int, rows: [BreakdownRowPayload], tags: [GeoRowTag])
        -> [Int: [String: Any]]
    {
        var out: [Int: [String: Any]] = [:]
        for tag in tags where tag.rowIndex >= 0 && tag.rowIndex < rowCount {
            guard rows[tag.rowIndex].labelRaw == tag.labelRaw else { continue }
            out[tag.rowIndex] = tag.geoJSONObject()
        }
        return out
    }
}
