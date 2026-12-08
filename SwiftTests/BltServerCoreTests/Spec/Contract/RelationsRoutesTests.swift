// 関係の公開 REST（GET /v1/companies/{code}/relations）の仕様。
// インメモリ SQLite に company_relations を作り、格納行から応答（逆引き・公開可否・省略・ページング）を見る。
// 社名は同梱の EDINET コードリストから引く。

import Fluent
import FluentSQLiteDriver
import Foundation
import Testing
import Vapor

@testable import BlueTickerCore
@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore

private func withRelationsApp(
    databases: Bool = true, _ body: (Application) async throws -> Void
) async throws {
    let app = try await Application.make(.testing)
    do {
        if databases {
            app.databases.use(.sqlite(.memory), as: .sqlite)
            app.migrations.add(CreateCompanyRelations())
            app.migrations.add(AddVotingRatioDetailToCompanyRelations())
            try await app.autoMigrate()
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("blt-relations-tests-\(UUID().uuidString)", isDirectory: true)
        try await registerRoutes(app, context: BltServerContext(apiKey: "test-key", cacheDir: dir))
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

private func send(_ app: Application, _ path: String) async throws -> (HTTPResponseStatus, [String: Any]?) {
    let request = Request(
        application: app, method: .GET, url: URI(string: path), on: app.eventLoopGroup.next())
    let response = try await app.responder.respond(to: request).get()
    var json: [String: Any]?
    if let string = response.body.string, let data = string.data(using: .utf8) {
        json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    return (response.status, json)
}

private func seed(
    _ app: Application, code: String, docID: String = "S100TEST", section: String, kind: String,
    position: Int = 0, name: String, relatedCode: String? = nil, resolution: String? = nil,
    decidedBy: String = relationDecidedByRule, needsReview: Bool = false, amount: Double? = nil,
    votingRatio: Double? = nil, votingRatioIndirect: Double? = nil, votingRatioCloseParties: Double? = nil,
    rank: Int? = nil, ratio: Double? = nil, shares: Double? = nil,
    bookValue: Double? = nil, address: String? = nil, sectionStatus: String? = nil,
    warning: String? = nil
) async throws {
    let draft = CompanyRelationDraft(
        section: section, kind: kind, position: position, nameRaw: name, amountYen: amount,
        votingRatio: votingRatio, votingRatioIndirect: votingRatioIndirect,
        votingRatioCloseParties: votingRatioCloseParties, decidedBy: decidedBy, needsReview: needsReview, shares: shares,
        bookValueYen: bookValue, isDeemed: kind == relationKindInvestee ? false : nil,
        holder: kind == relationKindInvestee ? relationHolderReportingCompany : nil, ratio: ratio,
        rank: rank, address: address, sectionStatus: sectionStatus)
    let row = CompanyRelation(
        code: code, docID: docID, submitDateTime: "2026-06-20 09:00", fyEnd: "2026-03-31",
        draft: draft, warning: warning)
    row.relatedCode = relatedCode
    row.resolution = resolution ?? (kind == relationKindNone ? nil : relatedCode == nil ? relationResolutionUnresolved : relationResolutionNameExact)
    try await row.create(on: app.db)
}

private func relations(_ json: [String: Any]?) -> [[String: Any]] {
    json?["relations"] as? [[String: Any]] ?? []
}

@Suite struct RelationsRoutesTests {

    @Test func returns503WithoutDatabase() async throws {
        try await withRelationsApp(databases: false) { app in
            let (status, _) = try await send(app, "/v1/companies/9409/relations")
            #expect(status == .serviceUnavailable)
        }
    }

    @Test func returns400ForUnknownTypeAndInvalidCode() async throws {
        try await withRelationsApp { app in
            let (unknown, json) = try await send(app, "/v1/companies/9409/relations?type=competitor")
            #expect(unknown == .badRequest)
            #expect((json?["error"] as? String)?.contains("competitor") == true)
            let (badCode, _) = try await send(app, "/v1/companies/94/relations")
            #expect(badCode == .badRequest)
        }
    }

    @Test func returns404WhenNothingIngested() async throws {
        try await withRelationsApp { app in
            let (status, _) = try await send(app, "/v1/companies/9409/relations")
            #expect(status == .notFound)
        }
    }

    @Test func retiredCustomerRowsAndTypesAreNotServed() async throws {
        try await withRelationsApp { app in
            // 取引先（顧客・仕入先）は廃止。DB に残った行は公開せず、type=customer / supplier だけの要求は 404。
            try await seed(
                app, code: "9409", section: "main_customers", kind: relationKindCustomer,
                name: "㈱電通", relatedCode: "4324", resolution: relationResolutionNameExact,
                amount: 95_235_000_000)
            for (code, query) in [
                ("9409", "type=customer"), ("4324", "type=supplier"), ("9409", "type=customer,supplier"),
                ("9409", ""), ("4324", ""),
            ] {
                let (status, _) = try await send(app, "/v1/companies/\(code)/relations?\(query)")
                #expect(status == .notFound)
            }
        }
    }

    @Test func retiredTypeIsIgnoredWhenMixedWithActiveType() async throws {
        try await withRelationsApp { app in
            try await seed(
                app, code: "7203", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                name: "株式会社豊田自動織機", relatedCode: "6201", rank: 1, ratio: 0.09)
            let (status, json) = try await send(app, "/v1/companies/7203/relations?type=customer,major_shareholder")
            #expect(status == .ok)
            let item = try #require(relations(json).first)
            #expect(item["type"] as? String == "major_shareholder")
            #expect(item["basis"] as? String == "disclosed")
            #expect(item["reasons"] as? [String] == [relationResolutionNameExact])
            let company = item["company"] as? [String: Any]
            #expect(company?["code"] as? String == "6201")
            let evidence = item["evidence"] as? [String: Any]
            #expect(evidence?["doc_id"] as? String == "S100TEST")
            #expect(evidence?["from_code"] as? String == "7203")
            #expect(evidence?["section"] as? String == relationSectionMajorShareholders)
            #expect(item["needs_review"] == nil)
            #expect(Set(item.keys) == Set(CompanyRelationItem.CodingKeys.allCases.map(\.rawValue)))
            #expect(Set(json?.keys.map { $0 } ?? []) == Set(CompanyRelationsResponse.CodingKeys.allCases.map(\.rawValue)))
        }
    }

    @Test func ambiguousRowIsServedWithNullCompany() async throws {
        try await withRelationsApp { app in
            try await seed(
                app, code: "1111", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                name: "株式会社あいまい", resolution: relationResolutionAmbiguous, needsReview: true)
            let (status, json) = try await send(app, "/v1/companies/1111/relations")
            #expect(status == .ok)
            let item = try #require(relations(json).first)
            #expect(item["company"] is NSNull)
            #expect(item["needs_review"] == nil)
            #expect(item["reasons"] as? [String] == [relationResolutionAmbiguous])
        }
    }

    @Test func reverseLookupIsOneItemPerCounterparty() async throws {
        try await withRelationsApp { app in
            // 9409 の大株主欄に 4324 本体と 4324 の子会社が両方載っている。
            try await seed(
                app, code: "9409", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                position: 0, name: "㈱電通", relatedCode: "4324", resolution: relationResolutionNameExact,
                rank: 1, ratio: 0.2)
            try await seed(
                app, code: "9409", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                position: 1, name: "株式会社電通グループ", relatedCode: "4324", rank: 2, ratio: 0.1)
            let (_, json) = try await send(app, "/v1/companies/4324/relations?type=major_shareholder_of")
            let items = relations(json)
            #expect(items.count == 1)
            #expect((items.first?["major_shareholder"] as? [String: Any])?["ratio"] as? Double == 0.2)
            #expect(
                items.first?["reasons"] as? [String]
                    == [relationReasonDisclosedByCounterparty, relationResolutionNameExact])
        }
    }

    @Test func returns404WhenNoRowIsServable() async throws {
        try await withRelationsApp { app in
            try await seed(
                app, code: "1111", section: relationSectionAffiliatedEntities, kind: relationKindAffiliate,
                name: "株式会社保留", decidedBy: relationDecidedByJev, needsReview: true)
            try await seed(
                app, code: "2222", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                name: "株式会社訂正", warning: "overlay_regression")
            let (jev, _) = try await send(app, "/v1/companies/1111/relations")
            #expect(jev == .notFound)
            let (overlay, _) = try await send(app, "/v1/companies/2222/relations")
            #expect(overlay == .notFound)
        }
    }

    @Test func omittedSectionIsReported() async throws {
        try await withRelationsApp { app in
            try await seed(
                app, code: "1111", section: relationSectionMajorShareholders, kind: relationKindNone,
                name: "", sectionStatus: relationSectionStatusOmitted)
            // 1111 を大株主として載せている他社（逆引きだけが公開できる行）。
            try await seed(
                app, code: "2222", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                name: "株式会社1111", relatedCode: "1111", rank: 1, ratio: 0.1)
            let (status, json) = try await send(app, "/v1/companies/1111/relations")
            #expect(status == .ok)
            #expect(json?["omitted"] as? [String] == ["major_shareholder"])
            #expect(json?["next_cursor"] is NSNull)
            let (_, filtered) = try await send(app, "/v1/companies/1111/relations?type=major_shareholder_of")
            #expect(filtered?["omitted"] as? [String] == [])
        }
    }

    @Test func retiredInvesteeRowsAreNotServed() async throws {
        try await withRelationsApp { app in
            // 政策保有株式は廃止。DB に残った行は公開しない（`type` も受け付けない）。
            try await seed(
                app, code: "7203", section: "policy_holdings", kind: relationKindInvestee,
                name: "株式会社デンソー", relatedCode: "6902", shares: 100, bookValue: 5_000_000)
            let (_, own) = try await send(app, "/v1/companies/7203/relations")
            #expect(!relations(own).contains { ($0["type"] as? String)?.hasPrefix("investee") == true })
            let (_, reverse) = try await send(app, "/v1/companies/6902/relations")
            #expect(!relations(reverse).contains { ($0["type"] as? String)?.hasPrefix("investee") == true })
        }
    }

    @Test func majorShareholdersByRankWithoutAddressAndReverse() async throws {
        try await withRelationsApp { app in
            try await seed(
                app, code: "7203", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                position: 1, name: "株式会社豊田自動織機", relatedCode: "6201", rank: 2, ratio: 0.09,
                shares: 1000, address: "愛知県刈谷市")
            try await seed(
                app, code: "7203", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                position: 0, name: "日本マスタートラスト信託銀行株式会社", rank: 1, ratio: 0.128, shares: 2000,
                address: "東京都港区")
            let (_, json) = try await send(app, "/v1/companies/7203/relations?type=major_shareholder")
            let items = relations(json)
            #expect(items.map { ($0["major_shareholder"] as? [String: Any])?["rank"] as? Int } == [1, 2])
            #expect((items[0]["major_shareholder"] as? [String: Any])?["ratio"] as? Double == 0.128)
            let body = String(data: try JSONSerialization.data(withJSONObject: json ?? [:]), encoding: .utf8) ?? ""
            #expect(!body.contains("address"))
            #expect(!body.contains("愛知県"))

            let (status, reverse) = try await send(app, "/v1/companies/6201/relations?type=major_shareholder_of")
            #expect(status == .ok)
            let held = try #require(relations(reverse).first)
            #expect(held["type"] as? String == "major_shareholder_of")
            #expect((held["company"] as? [String: Any])?["code"] as? String == "7203")
        }
    }

    @Test func paginatesWithCursor() async throws {
        try await withRelationsApp { app in
            for i in 0..<3 {
                try await seed(
                    app, code: "1111", section: relationSectionMajorShareholders, kind: relationKindMajorShareholder,
                    position: i, name: "株主\(i)", rank: i + 1)
            }
            let (_, first) = try await send(app, "/v1/companies/1111/relations?limit=2")
            #expect(relations(first).count == 2)
            let cursor = try #require(first?["next_cursor"] as? String)
            let (_, second) = try await send(app, "/v1/companies/1111/relations?limit=2&cursor=\(cursor)")
            #expect(relations(second).map { $0["name_raw"] as? String } == ["株主2"])
            #expect(second?["next_cursor"] is NSNull)
            let (bad, _) = try await send(app, "/v1/companies/1111/relations?cursor=x")
            #expect(bad == .badRequest)
            // 別の type の要求には使えない。
            let (otherType, _) = try await send(app, "/v1/companies/1111/relations?type=major_shareholder_of&cursor=\(cursor)")
            #expect(otherType == .badRequest)
        }
    }

    @Test func servabilityIsPureFunction() {
        #expect(isPubliclyServableRelation(kind: relationKindMajorShareholder, needsReview: true, resolution: relationResolutionAmbiguous, warning: nil))
        // 関係会社・政策保有株式・主要な顧客は廃止した区分（DB に残っていても出さない）。
        for kind in [relationKindCustomer, relationKindParent, relationKindSubsidiary, relationKindAffiliate, relationKindOtherRelated, relationKindUnclassified, relationKindInvestee] {
            #expect(!isPubliclyServableRelation(kind: kind, needsReview: false, resolution: nil, warning: nil))
        }
        #expect(!isPubliclyServableRelation(kind: relationKindMajorShareholder, needsReview: false, resolution: nil, warning: "overlay_regression"))
    }
}
