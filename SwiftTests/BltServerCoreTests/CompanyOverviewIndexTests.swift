import BlueTickerCore
import Fluent
import FluentSQLiteDriver
import Testing
import Vapor

@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore

private actor Counter {
    private(set) var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

private final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 0)
}

@Suite struct CompanyOverviewIndexTests {
    @Test func fetchReadsOnlyServableBodies() async throws {
        let app = try await Application.make(.testing)
        do {
            app.databases.use(.sqlite(.testMemory), as: .sqlite)
            app.migrations.add(CreateCompanyOverviews())
            try await app.autoMigrate()
            for (code, applicable, ok) in [("7269", true, true), ("0001", false, true), ("0002", true, false)] {
                let text = applicable ? "四輪車を製造販売する。" : ""
                let payload = CompanyOverviewPayload(
                    applicable: applicable, overview: text, charCount: text.count, reason: "", ok: ok,
                    okDetail: "", clipped: false, attempts: 1, model: companyOverviewDefaultModel,
                    inputCharsTotal: 1, inputCharsUsed: 1, inputThin: false)
                try await CompanyOverview(
                    code: code, docID: "S100", submitDateTime: "2025-06-20 09:00",
                    payload: payload, contentHash: "h"
                ).create(on: app.db)
            }
            let entries = try #require(await fetchOverviewEntries(db: app.db))
            #expect(CompanyOverviewSearch.match("四輪車", in: entries) == ["7269"])
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }

    @Test func reusesEntriesUntilTTLAndKeepsThemWhenReloadFails() async throws {
        let clock = Clock()
        let calls = Counter()
        let index = CompanyOverviewIndex(ttl: 100, retryAfter: 10, waitBudget: .seconds(5), now: { clock.date })
        let fetch: CompanyOverviewIndex.Fetch = {
            await calls.next() == 1 ? [.init(code: "7269", overview: "四輪車")] : nil
        }
        #expect(await index.entries(fetch: fetch).count == 1)
        clock.date = Date(timeIntervalSince1970: 50)
        #expect(await index.entries(fetch: fetch).count == 1)
        #expect(await calls.value == 1)
        clock.date = Date(timeIntervalSince1970: 200)
        #expect(await index.entries(fetch: fetch).count == 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await calls.value == 2)
        #expect(await index.entries(fetch: fetch).count == 1)
    }
}
