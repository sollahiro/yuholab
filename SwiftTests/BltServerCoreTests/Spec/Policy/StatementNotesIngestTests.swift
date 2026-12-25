// 財務諸表注記取り込みの汎用機構（対象選定・staleness・upsert・skip・read 床）を検証する。
// 各 note_type 固有の XBRL 抽出は `RealXbrlStatementNotesTests` / 外出しオラクル側。
// 機構のみを見るため、固定結果を返すフェイクリゾルバを使う。

import Fluent
import FluentSQLiteDriver
import Foundation
import Logging
import Testing
import Vapor

@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore
@testable import BlueTickerCore

private func withMigratedApp(_ body: (Application) async throws -> Void) async throws {
    let app = try await Application.make(.testing)
    do {
        app.databases.use(.sqlite(.testMemory), as: .sqlite)
        app.migrations.add(CreateEdinetDocument())
        app.migrations.add(AddParentDocIDToEdinetDocuments())
        app.migrations.add(CreateCompanyFinancials())
        app.migrations.add(CreateCompanyHalfFinancials())
        app.migrations.add(AddHighWaterToCompanyFinancials())
        app.migrations.add(AddAssemblyFingerprintToCompanyFinancials())
        app.migrations.add(AddLlmAuditToCompanyFinancials())
        app.migrations.add(CreateCompanyStatementNotes())
        try await app.autoMigrate()
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

private func seedDoc(
    _ docID: String, secCode: String, submit: String = "2025-06-20 09:00",
    periodEnd: String? = nil,
    ordinance: String? = Api.ordinanceCompanyDisclosure, form: String? = "030000",
    db: Database
) async throws {
    let model = EdinetDocument()
    model.id = docID
    model.edinetCode = "E00001"
    model.secCode = secCode
    model.filerName = "テスト株式会社"
    model.docTypeCode = Api.docTypeAnnualReport
    model.ordinanceCode = ordinance
    model.formCode = form
    model.submitDateTime = submit
    model.periodEnd = periodEnd
    try await model.create(on: db)
}

/// 機構テスト用: 常に同じ resolved を返す。
private func fixedResolvedResolve(value: Double = 123.45) -> StatementNoteResolveFn {
    { _, _ in
        .resolved(
            payload: StatementNotePayload(value: value, unit: "yen_per_share"),
            source: statementNoteSourceXbrlFacts, contentHash: String(value))
    }
}

@Suite struct StatementNotesIngestTests {

    // MARK: - 解決結果の格納

    @Test func ingestStoresResolvedPayloadFromResolver() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", db: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation,
                resolve: fixedResolvedResolve(value: 99.0))

            #expect(summary.stored == 1)
            let key = CompanyStatementNote.compositeID(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            let row = try #require(try await CompanyStatementNote.find(key, on: app.db))
            #expect(row.payload.value == 99.0)
            #expect(row.payload.unit == "yen_per_share")
            #expect(row.source == statementNoteSourceXbrlFacts)
        }
    }

    @Test func ingestRespectsPrecomputedCandidateKeepList() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", db: app.db)
            try await seedDoc("S2", secCode: "67580", db: app.db)
            let sets = AnnualReportCandidateSets(
                keep: [FilingDocCandidate(docID: "S1", code: "7203", submitDateTime: "2025-06-20 09:00")],
                purge: [])

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203", "6758"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation,
                candidateSets: sets,
                resolve: fixedResolvedResolve())

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(
                try await CompanyStatementNote.find(
                    CompanyStatementNote.compositeID(
                        docID: "S2", noteType: statementNoteTypePerShareInformation),
                    on: app.db) == nil)
        }
    }

    @Test func ingestPrefersCachedDocWhenLimitCutsOff() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", submit: "2025-06-20 09:00", db: app.db)
            try await seedDoc("S2", secCode: "67580", submit: "2024-06-20 09:00", db: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203", "6758"], years: 3, limit: 1,
                cachedDocIDs: ["S2"], noteType: statementNoteTypePerShareInformation,
                resolve: fixedResolvedResolve())

            #expect(summary.attempted == 1)
            let stored = CompanyStatementNote.compositeID(
                docID: "S2", noteType: statementNoteTypePerShareInformation)
            let skipped = CompanyStatementNote.compositeID(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            #expect(try await CompanyStatementNote.find(stored, on: app.db) != nil)
            #expect(try await CompanyStatementNote.find(skipped, on: app.db) == nil)
        }
    }

    // MARK: - 異常系

    @Test func ingestFailsWithoutStoringWhenResolverReturnsFailed() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", db: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation
            ) { _, _ in .failed }

            #expect(summary.attempted == 1)
            #expect(summary.failed == 1)
            #expect(summary.stored == 0)
            #expect(try await CompanyStatementNote.query(on: app.db).count() == 0)
        }
    }

    @Test func ingestWritesNotApplicableWhenResolverSaysNotFound() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", db: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation
            ) { _, _ in .notApplicable(reason: statementNoteNotApplicableNotFound) }

            #expect(summary.notApplicable == 1)
            let key = CompanyStatementNote.compositeID(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            let row = try #require(try await CompanyStatementNote.find(key, on: app.db))
            #expect(row.source == statementNoteSourceNotApplicable)
            #expect(row.notApplicableReason == statementNoteNotApplicableNotFound)
            #expect(row.needsReview == false)
        }
    }

    // MARK: - 汎用機構（staleness / skip）

    @Test func ingestReattemptsNotApplicableRowWhenVersionStaleAndRewritesReason() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "83060", db: app.db)
            let stale = CompanyStatementNote(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            stale.code = "8306"
            stale.submitDateTime = "2025-06-20 09:00"
            stale.payload = StatementNotePayload(needsReview: false, warnings: [])
            stale.needsReview = false
            stale.source = statementNoteSourceNotApplicable
            stale.contentHash = ""
            stale.cacheVersion = "notes-eps-v1"
            stale.notApplicableReason = statementNoteNotApplicableNotFound
            try await stale.create(on: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["8306"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation
            ) { _, _ in
                .notApplicable(reason: statementNoteNotApplicableAvailableViaStatement)
            }

            #expect(summary.notApplicable == 1)
            let key = CompanyStatementNote.compositeID(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            let row = try #require(try await CompanyStatementNote.find(key, on: app.db))
            #expect(row.cacheVersion == perShareInformationNoteCacheVersion)
            #expect(row.notApplicableReason == statementNoteNotApplicableAvailableViaStatement)
            #expect(isKnownStatementNoteNotApplicableReason(row.notApplicableReason ?? ""))
        }
    }

    @Test func ingestSkipsWhenStoredAtCurrentVersion() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", db: app.db)
            let pre = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            pre.code = "7203"
            pre.submitDateTime = "2025-06-20 09:00"
            pre.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            pre.needsReview = false
            pre.source = statementNoteSourceXbrlFacts
            pre.contentHash = "100.0"
            pre.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await pre.create(on: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation
            ) { _, _ in
                Issue.record("resolver must not run for an up-to-date document")
                return .failed
            }

            #expect(summary.skipped == 1)
            #expect(summary.attempted == 0)
        }
    }

    @Test func ingestForceDocIDsRewritesCurrentVersionNotes() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", db: app.db)
            let pre = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            pre.code = "7203"
            pre.submitDateTime = "2025-06-20 09:00"
            pre.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            pre.needsReview = false
            pre.source = statementNoteSourceXbrlFacts
            pre.contentHash = "100.0"
            pre.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await pre.create(on: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation,
                forceDocIDs: ["S1"],
                resolve: fixedResolvedResolve(value: 200.0))

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            #expect(summary.skipped == 0)
            let key = CompanyStatementNote.compositeID(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            let row = try #require(try await CompanyStatementNote.find(key, on: app.db))
            #expect(row.payload.value == 200.0)
        }
    }

    @Test func ingestReattemptsXbrlFactsRowWhenVersionStale() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S1", secCode: "72030", db: app.db)
            let stale = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            stale.code = "7203"
            stale.submitDateTime = "2025-06-20 09:00"
            stale.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            stale.needsReview = false
            stale.source = statementNoteSourceXbrlFacts
            stale.contentHash = "100.0"
            stale.cacheVersion = "notes-eps-v0"
            try await stale.create(on: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["7203"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation,
                resolve: fixedResolvedResolve(value: 200.0))

            #expect(summary.attempted == 1)
            #expect(summary.stored == 1)
            let key = CompanyStatementNote.compositeID(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            let row = try #require(try await CompanyStatementNote.find(key, on: app.db))
            #expect(row.payload.value == 200.0)
            #expect(
                row.cacheVersion == statementNoteCacheVersion(forType: statementNoteTypePerShareInformation))
        }
    }

    // MARK: - read 経路（loadStoredStatementNote）

    @Test func loadByCodeReturnsLatestDocument() async throws {
        try await withMigratedApp { app in
            let old = CompanyStatementNote(docID: "S24", noteType: statementNoteTypePerShareInformation)
            old.code = "7203"
            old.submitDateTime = "2024-06-20 09:00"
            old.payload = StatementNotePayload(value: 90, unit: "yen_per_share")
            old.needsReview = false
            old.source = statementNoteSourceXbrlFacts
            old.contentHash = "90.0"
            old.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await old.create(on: app.db)

            let latest = CompanyStatementNote(docID: "S25", noteType: statementNoteTypePerShareInformation)
            latest.code = "7203"
            latest.submitDateTime = "2025-06-20 09:00"
            latest.payload = StatementNotePayload(value: 123.45, unit: "yen_per_share")
            latest.needsReview = false
            latest.source = statementNoteSourceXbrlFacts
            latest.contentHash = "123.45"
            latest.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await latest.create(on: app.db)

            let result = try await loadStoredStatementNote(
                code: "7203", docId: nil, noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .found(let json) = result else {
                Issue.record("expected .found, got \(result)")
                return
            }
            #expect(json["doc_id"] as? String == "S25")
            #expect(json["code"] as? String == "7203")
            #expect(json["note_type"] as? String == statementNoteTypePerShareInformation)
            let note = try #require(json["note"] as? [String: Any])
            #expect(note["value"] as? Double == 123.45)
        }
    }

    @Test func loadByCodeSkipsNewerTrustFilingPreferringCompanyAnnual() async throws {
        try await withMigratedApp { app in
            try await seedDoc(
                "S100YCDE", secCode: "82530", submit: "2026-06-16 11:38", db: app.db)
            try await seedDoc(
                "S100YZ8K", secCode: "82530", submit: "2026-08-28 16:00",
                ordinance: "030", form: "09A000", db: app.db)

            func seedNote(_ docID: String, submit: String, value: Double) async throws {
                let row = CompanyStatementNote(
                    docID: docID, noteType: statementNoteTypePerShareInformation)
                row.code = "8253"
                row.submitDateTime = submit
                row.payload = StatementNotePayload(value: value, unit: "yen_per_share")
                row.needsReview = false
                row.source = statementNoteSourceXbrlFacts
                row.contentHash = "\(value)"
                row.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
                try await row.create(on: app.db)
            }
            try await seedNote("S100YCDE", submit: "2026-06-16 11:38", value: 100)
            try await seedNote("S100YZ8K", submit: "2026-08-28 16:00", value: 999)

            let result = try await loadStoredStatementNote(
                code: "8253", docId: nil, noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .found(let json) = result else {
                Issue.record("expected .found, got \(result)")
                return
            }
            #expect(json["doc_id"] as? String == "S100YCDE")

            let explicit = try await loadStoredStatementNote(
                code: "8253", docId: "S100YZ8K",
                noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .absent = explicit else {
                Issue.record("expected .absent for trust doc_id, got \(explicit)")
                return
            }
        }
    }

    @Test func loadByDocIdReturnsThatDocument() async throws {
        try await withMigratedApp { app in
            let row = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            row.code = "7203"
            row.submitDateTime = "2025-06-20 09:00"
            row.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            row.needsReview = false
            row.source = statementNoteSourceXbrlFacts
            row.contentHash = "100.0"
            row.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await row.create(on: app.db)

            let result = try await loadStoredStatementNote(
                code: "7203", docId: "S1", noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .found(let json) = result else {
                Issue.record("expected .found, got \(result)")
                return
            }
            #expect(json["doc_id"] as? String == "S1")
        }
    }

    @Test func loadByDocIdRejectsMismatchedCode() async throws {
        try await withMigratedApp { app in
            let row = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            row.code = "7203"
            row.submitDateTime = "2025-06-20 09:00"
            row.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            row.needsReview = false
            row.source = statementNoteSourceXbrlFacts
            row.contentHash = "100.0"
            row.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await row.create(on: app.db)

            let result = try await loadStoredStatementNote(
                code: "6758", docId: "S1", noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .absent = result else {
                Issue.record("expected .absent, got \(result)")
                return
            }
        }
    }

    /// 未知の note_type は行の有無に関わらず absent（将来 note_type 追加時の安全側デフォルト）。
    @Test func loadRejectsUnknownNoteType() async throws {
        try await withMigratedApp { app in
            let row = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            row.code = "7203"
            row.submitDateTime = "2025-06-20 09:00"
            row.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            row.needsReview = false
            row.source = statementNoteSourceXbrlFacts
            row.contentHash = "100.0"
            row.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await row.create(on: app.db)

            let result = try await loadStoredStatementNote(
                code: "7203", docId: nil, noteType: "unknown_note_type", db: app.db)
            guard case .absent = result else {
                Issue.record("expected .absent, got \(result)")
                return
            }
        }
    }

    @Test func loadRejectsDroppedNoteTypesEvenIfRowsExist() async throws {
        try await withMigratedApp { app in
            for noteType in ["dividends", "policy_holding_securities"]
                + retiredStatementNoteTypes
            {
                let row = CompanyStatementNote(docID: "S1", noteType: noteType)
                row.code = "7203"
                row.submitDateTime = "2025-06-20 09:00"
                row.payload = StatementNotePayload(needsReview: false, warnings: [])
                row.needsReview = false
                row.source = statementNoteSourceXbrlFacts
                row.contentHash = "x"
                row.cacheVersion = "notes-legacy-v1"
                try await row.create(on: app.db)

                let result = try await loadStoredStatementNote(
                    code: "7203", docId: nil, noteType: noteType, db: app.db)
                guard case .absent = result else {
                    Issue.record("expected .absent for \(noteType), got \(result)")
                    return
                }
            }
        }
    }

    @Test func loadReturnsNotApplicableReasonWhenRowIsNotApplicable() async throws {
        try await withMigratedApp { app in
            let row = CompanyStatementNote(
                docID: "S1", noteType: statementNoteTypePerShareInformation)
            row.code = "7203"
            row.submitDateTime = "2025-06-20 09:00"
            row.payload = StatementNotePayload(needsReview: false, warnings: [])
            row.needsReview = false
            row.source = statementNoteSourceNotApplicable
            row.contentHash = ""
            row.cacheVersion = statementNoteCacheVersion(
                forType: statementNoteTypePerShareInformation)
            row.notApplicableReason = statementNoteNotApplicableNotFound
            try await row.create(on: app.db)

            let result = try await loadStoredStatementNote(
                code: "7203", docId: nil,
                noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .notApplicable(let reason) = result else {
                Issue.record("expected .notApplicable, got \(result)")
                return
            }
            #expect(reason == statementNoteNotApplicableNotFound)
        }
    }

    @Test func loadReturnsAbsentWhenXbrlFactsRowBelowFloor() async throws {
        try await withMigratedApp { app in
            let row = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            row.code = "7203"
            row.submitDateTime = "2025-06-20 09:00"
            row.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            row.needsReview = false
            row.source = statementNoteSourceXbrlFacts
            row.contentHash = "100.0"
            row.cacheVersion = "notes-eps-v0"
            try await row.create(on: app.db)

            let result = try await loadStoredStatementNote(
                code: "7203", docId: nil, noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .absent = result else {
                Issue.record("expected .absent, got \(result)")
                return
            }
        }
    }

    // MARK: - servable/unservable 集計

    @Test func countServableStatementNotesSplitsByReadFloor() async throws {
        try await withMigratedApp { app in
            let servable = CompanyStatementNote(docID: "S1", noteType: statementNoteTypePerShareInformation)
            servable.code = "7203"
            servable.submitDateTime = "2025-06-20 09:00"
            servable.payload = StatementNotePayload(value: 100, unit: "yen_per_share")
            servable.needsReview = false
            servable.source = statementNoteSourceXbrlFacts
            servable.contentHash = "100.0"
            servable.cacheVersion = statementNoteCacheVersion(forType: statementNoteTypePerShareInformation)
            try await servable.create(on: app.db)

            let unservable = CompanyStatementNote(docID: "S2", noteType: statementNoteTypePerShareInformation)
            unservable.code = "6758"
            unservable.submitDateTime = "2025-06-20 09:00"
            unservable.payload = StatementNotePayload(value: 50, unit: "yen_per_share")
            unservable.needsReview = false
            unservable.source = statementNoteSourceXbrlFacts
            unservable.contentHash = "50.0"
            unservable.cacheVersion = "notes-eps-v0"
            try await unservable.create(on: app.db)

            let coverage = try await countServableStatementNotes(db: app.db)
            #expect(coverage.servable == 1)
            #expect(coverage.unservable == 1)
        }
    }

    @Test func loadHidesNeedsReviewNotesFromPublicSurface() async throws {
        try await withMigratedApp { app in
            let row = CompanyStatementNote(
                docID: "S100W0S7", noteType: statementNoteTypePerShareInformation)
            row.code = "8316"
            row.submitDateTime = "2025-06-20 09:00"
            row.payload = StatementNotePayload(
                value: 70, unit: "shares", needsReview: true,
                warnings: [
                    "overlay_regression:row_loss:S100X7DX:orig=S100W0S7:tag=Holding:before=70:after=13"
                ])
            row.needsReview = true
            row.source = statementNoteSourceXbrlFacts
            row.contentHash = "70"
            row.cacheVersion = statementNoteCacheVersion(
                forType: statementNoteTypePerShareInformation)
            try await row.create(on: app.db)

            let byCode = try await loadStoredStatementNote(
                code: "8316", docId: nil, noteType: statementNoteTypePerShareInformation,
                db: app.db)
            guard case .absent = byCode else {
                Issue.record("expected .absent for needs_review note, got \(byCode)")
                return
            }
            let byDoc = try await loadStoredStatementNote(
                code: "8316", docId: "S100W0S7",
                noteType: statementNoteTypePerShareInformation, db: app.db)
            guard case .absent = byDoc else {
                Issue.record("expected .absent by doc_id, got \(byDoc)")
                return
            }
        }
    }

    @Test func ingestSkipsDeterministicNeedsReviewWithoutOverwriting() async throws {
        try await withMigratedApp { app in
            try await seedDoc("S100W0S7", secCode: "83160", db: app.db)
            let pre = CompanyStatementNote(
                docID: "S100W0S7", noteType: statementNoteTypePerShareInformation)
            pre.code = "8316"
            pre.submitDateTime = "2025-06-20 09:00"
            pre.payload = StatementNotePayload(value: 70, unit: "shares", needsReview: true)
            pre.needsReview = true
            pre.source = statementNoteSourceXbrlFacts
            pre.contentHash = "70"
            pre.cacheVersion = statementNoteCacheVersion(
                forType: statementNoteTypePerShareInformation)
            try await pre.create(on: app.db)

            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["8316"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation
            ) { _, _ in
                Issue.record("resolver must not run for deterministic needs_review")
                return .failed
            }

            #expect(summary.skipped == 1)
            #expect(summary.attempted == 0)
            let key = CompanyStatementNote.compositeID(
                docID: "S100W0S7", noteType: statementNoteTypePerShareInformation)
            let row = try #require(try await CompanyStatementNote.find(key, on: app.db))
            #expect(row.payload.value == 70)
            #expect(row.needsReview == true)
        }
    }

    @Test func ingestLogsOverlayRegressionAndKeepsOriginalValuesHidden() async throws {
        try await withMigratedApp { app in
            try await seedDoc(
                "S100W0S7", secCode: "83160", periodEnd: "2025-03-31", db: app.db)
            let handler = OverlayRegressionLogCapture()
            let logger = Logger(label: "test") { _ in handler }
            let warning =
                "overlay_regression:row_loss:S100X7DX:orig=S100W0S7:tag=Holding:before=70:after=13"
            let summary = try await runStatementNotesIngest(
                db: app.db, listedCodes: ["8316"], years: 3, limit: nil,
                noteType: statementNoteTypePerShareInformation, logger: logger
            ) { _, _ in
                .resolved(
                    payload: StatementNotePayload(
                        value: 70, unit: "shares", needsReview: true, warnings: [warning]),
                    source: statementNoteSourceXbrlFacts, contentHash: "70")
            }

            #expect(summary.stored == 1)
            let key = CompanyStatementNote.compositeID(
                docID: "S100W0S7", noteType: statementNoteTypePerShareInformation)
            let row = try #require(try await CompanyStatementNote.find(key, on: app.db))
            #expect(row.payload.value == 70)
            #expect(row.needsReview == true)
            let published = try await loadStoredStatementNote(
                code: "8316", docId: nil, noteType: statementNoteTypePerShareInformation,
                db: app.db)
            guard case .absent = published else {
                Issue.record("overlay regression must stay hidden, got \(published)")
                return
            }
            // 進み具合の notice が同じロガーに出るので、警告だけを見る。
            let warnings = handler.messages.filter { $0.level == .warning }
            #expect(warnings.count == 1)
            #expect(warnings[0].level == .warning)
            #expect(warnings[0].metadata["event"] == .string("xbrl_overlay_regression"))
            #expect(warnings[0].metadata["code"] == .string("8316"))
            #expect(warnings[0].metadata["fy"] == .string("2025-03-31"))
            #expect(warnings[0].metadata["original_doc_id"] == .string("S100W0S7"))
            #expect(warnings[0].metadata["correction_doc_id"] == .string("S100X7DX"))
            #expect(warnings[0].metadata["reason"] == .string("row_loss"))
        }
    }
}

private final class OverlayRegressionLogCapture: LogHandler, @unchecked Sendable {
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace
    var messages: [(level: Logger.Level, metadata: Logger.Metadata)] = []

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        messages.append((event.level, event.metadata ?? [:]))
    }
}
