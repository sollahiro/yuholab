// 関係の公開 REST（`GET /v1/companies/{code}/relations`）の読み取り。company_relations の格納行だけを返す。
// 自社の有報の行（大株主）だけを返す。他社の有報からの逆引き（大株主になっている先）は 2026-12 に廃止した。
// 公開可否は `isPubliclyServableRelation`。`needs_review` は応答に載せない。住所も載せない。

import BltStoreCore
import BlueTickerCore
import Fluent
import Foundation

/// 公開応答の材料。DB 行から写したもの（テストでも組み立てやすいよう Fluent から切り離す）。
struct RelationServeRow: Sendable, Equatable {
    var code: String
    var docID: String
    var fyEnd: String?
    var section: String
    var kind: String
    var position: Int
    var nameRaw: String
    var nameNorm: String
    var amountYen: Double?
    var segmentLabel: String?
    var relatedCode: String?
    var resolution: String?
    var needsReview: Bool
    var decidedBy: String
    var shares: Double?
    var bookValueYen: Double?
    var purpose: String?
    var isDeemed: Bool?
    var holder: String?
    var ratio: Double?
    var rank: Int?
    /// 大株主の住所。区分の判定にだけ使い、応答には載せない。
    var address: String?
    var sectionStatus: String?
    var warning: String?

    init(_ model: CompanyRelation) {
        code = model.code
        docID = model.docID
        fyEnd = model.fyEnd
        section = model.section
        kind = model.kind
        position = model.position
        nameRaw = model.nameRaw
        nameNorm = model.nameNorm
        amountYen = model.amountYen
        segmentLabel = model.segmentLabel
        relatedCode = model.relatedCode
        resolution = model.resolution
        needsReview = model.needsReview
        decidedBy = model.decidedBy
        shares = model.shares
        bookValueYen = model.bookValueYen
        purpose = model.purpose
        isDeemed = model.isDeemed
        holder = model.holder
        ratio = model.ratio
        rank = model.rank
        address = model.address
        sectionStatus = model.sectionStatus
        warning = model.warning
    }

    var isServable: Bool {
        kind != relationKindNone
            && isPubliclyServableRelation(
                kind: kind, needsReview: needsReview, resolution: resolution,
                warning: warning)
    }
}

/// `relations` の読み取り結果。
enum RelationsServeResult {
    case ok([String: Any])
    case badRequest(String)
    case notFound
    case dbUnavailable
}

/// `relations` の DB 読み取り共通ロジック。`db` の扱いは `serveStoredFinancials` 参照。
func serveStoredRelations(
    code: String, types typeQuery: String?, limit: Int?, cursor: String?, db: Database?,
    logger: Logger
) async -> RelationsServeResult {
    guard isValidRelationsCompanyCode(code) else {
        return .badRequest("銘柄コードが不正です: \(code)")
    }
    // 廃止した type（取引先）だけの要求は、未格納と同じ 404。
    if relationTypesAreAllRetired(typeQuery) { return .notFound }
    let types: Set<CompanyRelationQueryType>
    switch parseCompanyRelationTypes(typeQuery) {
    case .success(let parsed): types = parsed
    case .failure(let error): return .badRequest(error.message)
    }
    let offset: Int
    if let cursor, !cursor.isEmpty {
        guard let parsed = parseRelationsCursor(cursor, types: types) else {
            return .badRequest("cursor が不正です（別の type の cursor は使えません）")
        }
        offset = parsed
    } else {
        offset = 0
    }
    let pageSize = min(max(limit ?? companyRelationsDefaultLimit, 1), companyRelationsMaxLimit)
    let result = await serveStored(db: db, logger: logger) { db in
        let own = try await loadRelationRows(code: code, db: db)
        let names = await relationCompanyNames(own: own)
        guard
            let response = buildCompanyRelationsResponse(
                code: code, own: own, types: types, offset: offset,
                limit: pageSize, companyName: { names[$0] })
        else { return nil }
        return try relationsJSONObject(response)
    }
    switch result {
    case .ok(let value): return .ok(value)
    case .notFound: return .notFound
    case .dbUnavailable: return .dbUnavailable
    }
}

/// 自社の行を読む。
func loadRelationRows(code: String, db: Database) async throws -> [RelationServeRow] {
    try await CompanyRelation.query(on: db)
        .filter(\.$code == code)
        .sort(\.$section).sort(\.$position)
        .all()
        .map(RelationServeRow.init)
}

/// 応答に出す上場企業コード → 社名（マスタ）。
func relationCompanyNames(own: [RelationServeRow]) async -> [String: String] {
    var names: [String: String] = [:]
    for code in Set(own.compactMap(\.relatedCode)) {
        if let name = await listedCompanyName(forCode: code) { names[code] = name }
    }
    return names
}

/// 格納行から公開応答を組み立てる（純粋関数）。公開できる行が無ければ nil（404）。
func buildCompanyRelationsResponse(
    code: String, own: [RelationServeRow],
    types: Set<CompanyRelationQueryType>, offset: Int, limit: Int,
    companyName: (String) -> String?
) -> CompanyRelationsResponse? {
    let servableOwn = own.filter(\.isServable)
    guard !servableOwn.isEmpty else { return nil }

    func ref(_ relatedCode: String?) -> CompanyRelationCompanyRef? {
        guard let relatedCode else { return nil }
        return CompanyRelationCompanyRef(code: relatedCode, name: companyName(relatedCode) ?? relatedCode)
    }
    func evidence(_ row: RelationServeRow) -> CompanyRelationEvidence {
        CompanyRelationEvidence(docID: row.docID, section: row.section, fyEnd: row.fyEnd, fromCode: row.code)
    }
    /// 名前解決の結果（`name_exact` / `ambiguous` 等）。
    func ownReasons(_ row: RelationServeRow) -> [String] {
        row.resolution.map { [$0] } ?? []
    }
    var items: [CompanyRelationItem] = []

    if types.contains(.majorShareholder) {
        let holders = servableOwn.filter { $0.kind == relationKindMajorShareholder }
            .sorted { ($0.rank ?? Int.max, $0.position) < ($1.rank ?? Int.max, $1.position) }
        for row in holders {
            items.append(
                CompanyRelationItem(
                    type: relationTypeMajorShareholder, kind: row.kind, company: ref(row.relatedCode),
                    nameRaw: row.nameRaw, reasons: ownReasons(row),
                    majorShareholder: CompanyRelationMajorShareholder(
                        rank: row.rank, shares: row.shares, ratio: row.ratio,
                        category: ShareholderCategoryRules.classify(
                            name: row.nameRaw, address: row.address, isListed: row.relatedCode != nil)),
                    evidence: evidence(row)))
        }
    }
    let page = Array(items.dropFirst(offset).prefix(limit))
    let nextOffset = offset + page.count
    return CompanyRelationsResponse(
        code: code, relations: page,
        omitted: omittedRelationTypes(own: own, types: types),
        nextCursor: nextOffset < items.count ? relationsCursor(offset: nextOffset, types: types) : nil)
}

/// `next_cursor`。要求の type の組と結び付ける（別の type の要求に使うと 400）。中身は不透明として扱う。
func relationsCursor(offset: Int, types: Set<CompanyRelationQueryType>) -> String {
    let key = types.map(\.rawValue).sorted().joined(separator: ",")
    return Data("v1|\(key)|\(offset)".utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// `cursor` を読む。版・type の組が違う、または壊れていれば nil（400）。
func parseRelationsCursor(_ cursor: String, types: Set<CompanyRelationQueryType>) -> Int? {
    var base64 = cursor.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while base64.count % 4 != 0 { base64 += "=" }
    guard let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf8) else {
        return nil
    }
    let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    let key = types.map(\.rawValue).sorted().joined(separator: ",")
    guard parts.count == 3, parts[0] == "v1", parts[1] == key, let offset = Int(parts[2]), offset >= 0 else {
        return nil
    }
    return offset
}

/// 自社の有報が記載を省略した type（要求された type のうち）。overlay 回帰の書類は数えない。
func omittedRelationTypes(own: [RelationServeRow], types: Set<CompanyRelationQueryType>) -> [String] {
    var omitted: [String] = []
    for row in own
    where row.kind == relationKindNone && row.sectionStatus == relationSectionStatusOmitted
        && !(row.warning.map { hasOverlayRegressionWarning([$0]) } ?? false)
    {
        let type: (String, Bool)?
        switch row.section {
        case relationSectionMajorShareholders:
            type = (relationTypeMajorShareholder, types.contains(.majorShareholder))
        default: type = nil
        }
        if let (name, requested) = type, requested, !omitted.contains(name) { omitted.append(name) }
    }
    return omitted
}

/// Codable の応答を `jsonResponse` に渡せる JSON オブジェクトへ。
func relationsJSONObject(_ response: CompanyRelationsResponse) throws -> [String: Any] {
    let data = try JSONEncoder().encode(response)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw RelationsEncodingError()
    }
    return object
}

struct RelationsEncodingError: Error {}
