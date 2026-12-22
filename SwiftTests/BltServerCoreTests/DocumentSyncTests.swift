// 書類同期の DB 書き込みロジック（ネットワーク非依存部）を検証する。
// 取得（fetchDocumentsForSync）は EDINET 依存のため対象外。upsert・高水位更新・開始日解決を見る。

import BlueTickerCore
import Fluent
import FluentSQLiteDriver
import Testing
import Vapor

@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore

private func withMigratedApp(_ body: (Application) async throws -> Void) async throws {
    let app = try await Application.make(.testing)
    do {
        app.databases.use(.sqlite(.testMemory), as: .sqlite)
        app.migrations.add(CreateEdinetDocument())
        app.migrations.add(AddParentDocIDToEdinetDocuments())
        app.migrations.add(CreateEdinetSyncState())
        try await app.autoMigrate()
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

private func record(
    _ docID: String, filerName: String = "テスト株式会社", secCode: String? = "72030",
    ordinanceCode: String? = "010", formCode: String? = "030000",
    docTypeCode: String = "120", docDescription: String = "有価証券報告書",
    edinetCode: String = "E00001"
) -> EdinetDocumentRecord {
    EdinetDocumentRecord(
        docID: docID, edinetCode: edinetCode, secCode: secCode, filerName: filerName,
        docTypeCode: docTypeCode, ordinanceCode: ordinanceCode, formCode: formCode,
        periodStart: "2024-04-01", periodEnd: "2025-03-31",
        submitDateTime: "2025-06-20 09:00", docDescription: docDescription)
}

@Suite struct DocumentSyncTests {
    @Test func applyDocumentsCreatesNewRows() async throws {
        try await withMigratedApp { app in
            let counts = try await applyDocuments(
                [record("S1"), record("S2")], db: app.db)
            #expect(counts.created == 2)
            #expect(counts.updated == 0)
            #expect(counts.completed)
            let total = try await EdinetDocument.query(on: app.db).count()
            #expect(total == 2)
        }
    }

    @Test func applyDocumentsUpdatesExistingByDocID() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments([record("S1", filerName: "旧名")], db: app.db)
            // 同じ docID を別の filerName で再投入 → 更新（重複行は作らない）。
            let counts = try await applyDocuments([record("S1", filerName: "新名")], db: app.db)
            #expect(counts.created == 0)
            #expect(counts.updated == 1)
            #expect(counts.completed)

            let total = try await EdinetDocument.query(on: app.db).count()
            #expect(total == 1)
            let row = try #require(try await EdinetDocument.find("S1", on: app.db))
            #expect(row.filerName == "新名")
        }
    }

    @Test func applyDocumentsStoresParentDocID() async throws {
        try await withMigratedApp { app in
            let amendment = EdinetDocumentRecord(
                docID: "S100WRZH", edinetCode: "E03614", secCode: "83160",
                filerName: "テスト株式会社", docTypeCode: "130", ordinanceCode: "010",
                formCode: "030001", periodStart: nil, periodEnd: nil,
                submitDateTime: "2025-09-30 15:38",
                docDescription: "訂正有価証券報告書－第23期(2024/04/01－2025/03/31)",
                parentDocID: "S100W0S7")
            _ = try await applyDocuments([amendment], db: app.db)
            let row = try #require(try await EdinetDocument.find("S100WRZH", on: app.db))
            #expect(row.parentDocID == "S100W0S7")
            #expect(row.toRecord().parentDocID == "S100W0S7")
        }
    }

    @Test func applyDocumentsSkipsForeignFilerInsertAndUpdate() async throws {
        try await withMigratedApp { app in
            let foreign = record("S-FOREIGN", filerName: "旧外国", secCode: "17730")
            let domestic = record("S-DOMESTIC", secCode: "72030")
            let noCode = record("S-NOCODE", secCode: nil)
            let excluded: Set<String> = ["1773"]

            let first = try await applyDocuments(
                [foreign, domestic, noCode], db: app.db, excludedCodes: excluded)
            #expect(first.created == 2)
            #expect(first.updated == 0)
            #expect(try await EdinetDocument.find("S-FOREIGN", on: app.db) == nil)
            #expect(try await EdinetDocument.find("S-DOMESTIC", on: app.db) != nil)
            #expect(try await EdinetDocument.find("S-NOCODE", on: app.db) != nil)

            _ = try await applyDocuments([record("S-FOREIGN", filerName: "既存", secCode: "17730")], db: app.db)
            let leftover = try #require(try await EdinetDocument.find("S-FOREIGN", on: app.db))
            #expect(leftover.filerName == "既存")

            let second = try await applyDocuments(
                [record("S-FOREIGN", filerName: "新外国", secCode: "17730"), domestic],
                db: app.db, excludedCodes: excluded)
            #expect(second.created == 0)
            #expect(second.updated == 1)
            let still = try #require(try await EdinetDocument.find("S-FOREIGN", on: app.db))
            #expect(still.filerName == "既存")
        }
    }

    @Test func purgeForeignFilerDocumentsRemovesLeftoversFromFilingsAndFeed() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments(
                [
                    record("S-FOREIGN", secCode: "17730"),
                    record("S-DOMESTIC", secCode: "72030"),
                ], db: app.db)

            let filingsBefore = try await loadStoredFilingRecords(code: "1773", db: app.db)
            #expect(filingsBefore.map(\.docID) == ["S-FOREIGN"])
            let feedBefore = try await loadFeedListedItemRecords(
                db: app.db, docTypes: ["120"], since: nil, limit: 10)
            #expect(Set(feedBefore.map(\.docID)) == ["S-FOREIGN", "S-DOMESTIC"])

            let purged = try await purgeForeignFilerDocuments(
                excludedCodes: ["1773"], db: app.db)
            #expect(purged == 1)
            #expect(try await EdinetDocument.find("S-FOREIGN", on: app.db) == nil)
            #expect(try await EdinetDocument.find("S-DOMESTIC", on: app.db) != nil)

            let filingsAfter = try await loadStoredFilingRecords(code: "1773", db: app.db)
            #expect(filingsAfter.isEmpty)
            let domesticFilings = try await loadStoredFilingRecords(code: "7203", db: app.db)
            #expect(domesticFilings.map(\.docID) == ["S-DOMESTIC"])
            let feedAfter = try await loadFeedListedItemRecords(
                db: app.db, docTypes: ["120"], since: nil, limit: 10)
            #expect(feedAfter.map(\.docID) == ["S-DOMESTIC"])
        }
    }

    @Test func edinetSecCodesExpandsFourthDigitAcrossFifth() {
        #expect(edinetSecCodes(forIssuerCode: "1773").contains("17730"))
        #expect(edinetSecCodes(forIssuerCode: "1773").count == 10)
        #expect(edinetSecCodes(forIssuerCode: "12").isEmpty)
    }

    @Test func upsertSyncStateInsertsThenUpdatesSingleRow() async throws {
        try await withMigratedApp { app in
            try await upsertSyncState(syncedThrough: "2025-06-01", db: app.db)
            try await upsertSyncState(syncedThrough: "2025-06-20", db: app.db)

            let total = try await EdinetSyncState.query(on: app.db).count()
            #expect(total == 1)
            let state = try #require(
                try await EdinetSyncState.find(EdinetSyncState.singletonID, on: app.db))
            #expect(state.syncedThrough == "2025-06-20")
        }
    }

    @Test func loadStoredFilingRecordsMatchesBySecCodePrefix() async throws {
        try await withMigratedApp { app in
            // 4 桁コード "8591" は 5 桁 secCode "85910" に前方一致。別銘柄 "12340" は除外。
            _ = try await applyDocuments(
                [
                    record("MATCH1", secCode: "85910"),
                    record("MATCH2", secCode: "85910"),
                    record("OTHER", secCode: "12340"),
                ], db: app.db)

            let records = try await loadStoredFilingRecords(code: "8591", db: app.db)
            #expect(Set(records.map(\.docID)) == ["MATCH1", "MATCH2"])
            // 5 桁コードを渡しても prefix(4) で正規化される。
            let viaFive = try await loadStoredFilingRecords(code: "85910", db: app.db)
            #expect(Set(viaFive.map(\.docID)) == ["MATCH1", "MATCH2"])
        }
    }

    @Test func loadStoredFilingRecordsMatchesAnyFifthDigit() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments(
                [
                    record("LISTED", secCode: "85910"),
                    record("OTHERTYPE", secCode: "85911"),
                ], db: app.db)
            let records = try await loadStoredFilingRecords(code: "8591", db: app.db)
            #expect(Set(records.map(\.docID)) == ["LISTED", "OTHERTYPE"])
        }
    }

    @Test func loadStoredFilingRecordsExcludesTrustOrdinance030() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments(
                [
                    record("S100X4JS", secCode: "82530", ordinanceCode: "010", formCode: "043A00",
                        docTypeCode: "160", docDescription: "半期報告書"),
                    record("S100XQ9U", secCode: "82530", ordinanceCode: "030", formCode: "12A000",
                        docTypeCode: "160", docDescription: "半期報告書（内国信託受益証券等）"),
                ], db: app.db)

            let records = try await loadStoredFilingRecords(code: "8253", db: app.db)
            #expect(records.map(\.docID) == ["S100X4JS"])
        }
    }

    @Test func loadStoredFilingRecordsReturnsEmptyWhenNoMatch() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments([record("S1", secCode: "85910")], db: app.db)
            // 未同期銘柄は空（呼び出し側はライブ探索へフォールバックする）。
            let records = try await loadStoredFilingRecords(code: "9999", db: app.db)
            #expect(records.isEmpty)
        }
    }

    @Test func loadStoredFilingRecordsMatchesNilSecCodeByListedEdinet() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments(
                [
                    record("S100Y5S8", secCode: nil, edinetCode: "E41361"),
                    record("OTHER", secCode: "12340", edinetCode: "E00004"),
                ], db: app.db)

            let records = try await loadStoredFilingRecords(code: "542A", db: app.db)
            #expect(records.map(\.docID) == ["S100Y5S8"])
        }
    }

    @Test func loadStoredFilingRecordsIgnoresEdinetSiblingsWithNonEmptySecCode() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments(
                [
                    record("S100Y5S8", secCode: nil, edinetCode: "E41361"),
                    record("EMPTYSTR", secCode: "", edinetCode: "E41361"),
                    record("SIBLING", secCode: "99990", edinetCode: "E41361"),
                ], db: app.db)

            let records = try await loadStoredFilingRecords(code: "542A", db: app.db)
            #expect(Set(records.map(\.docID)) == ["S100Y5S8", "EMPTYSTR"])
        }
    }

    @Test func fillMissingListedSecCodesWritesMappedTicker() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments(
                [
                    record("S100Y5S8", secCode: nil, edinetCode: "E41361"),
                    record("KEEP", secCode: "72030", edinetCode: "E00001"),
                ], db: app.db)

            let filled = try await fillMissingListedSecCodes(
                listedSecCodeByEdinetCode: ["E41361": "542A0"], db: app.db)
            #expect(filled == 1)
            let vitabrid = try #require(try await EdinetDocument.find("S100Y5S8", on: app.db))
            #expect(vitabrid.secCode == "542A0")
            let keep = try #require(try await EdinetDocument.find("KEEP", on: app.db))
            #expect(keep.secCode == "72030")
        }
    }

    @Test func fillMissingListedSecCodesFillsOnlyEmptyRowsAcrossPages() async throws {
        try await withMigratedApp { app in
            _ = try await applyDocuments(
                [
                    record("EMPTY1", secCode: nil, edinetCode: "E41361"),
                    record("EMPTY2", secCode: "", edinetCode: "E41361"),
                    record("EMPTY3", secCode: nil, edinetCode: "E41361"),
                    record("SIBLING", secCode: "99990", edinetCode: "E41361"),
                    record("KEEP", secCode: "72030", edinetCode: "E00001"),
                    record("UNMAPPED", secCode: nil, edinetCode: "E99999"),
                ], db: app.db)

            let filled = try await fillMissingListedSecCodes(
                listedSecCodeByEdinetCode: ["E41361": "542A0"], db: app.db, pageSize: 2)
            #expect(filled == 3)
            #expect(try await EdinetDocument.find("EMPTY1", on: app.db)?.secCode == "542A0")
            #expect(try await EdinetDocument.find("EMPTY2", on: app.db)?.secCode == "542A0")
            #expect(try await EdinetDocument.find("EMPTY3", on: app.db)?.secCode == "542A0")
            #expect(try await EdinetDocument.find("SIBLING", on: app.db)?.secCode == "99990")
            #expect(try await EdinetDocument.find("KEEP", on: app.db)?.secCode == "72030")
            #expect(try await EdinetDocument.find("UNMAPPED", on: app.db)?.secCode == nil)
        }
    }

    @Test func documentSyncStartDateLooksBackFromToUnlessFromIsExplicit() {
        // 高水位が to に近い → to の 7 日前から取り直す。
        #expect(
            documentSyncStartDate(resolved: "2026-12-10", explicitFrom: false, to: "2026-12-11", lookbackDays: 7)
                == "2026-12-04")
        // 高水位が再取得幅より古い（同期が止まっていた）→ 高水位から。
        #expect(
            documentSyncStartDate(resolved: "2026-11-01", explicitFrom: false, to: "2026-12-11", lookbackDays: 7)
                == "2026-11-01")
        // --from の明示指定はそのまま。
        #expect(
            documentSyncStartDate(resolved: "2026-12-10", explicitFrom: true, to: "2026-12-11", lookbackDays: 7)
                == "2026-12-10")
        // 0 日なら従来どおり。
        #expect(
            documentSyncStartDate(resolved: "2026-12-10", explicitFrom: false, to: "2026-12-11", lookbackDays: 0)
                == "2026-12-10")
    }

    @Test func resolveStartDatePrefersExplicitThenStateThenThrows() async throws {
        try await withMigratedApp { app in
            // 明示指定が最優先。
            let explicit = try await resolveStartDate(from: "2025-01-01", db: app.db)
            #expect(explicit == "2025-01-01")

            // 状態なし・未指定 → missingStartDate。
            await #expect(throws: DocumentSyncError.self) {
                _ = try await resolveStartDate(from: nil, db: app.db)
            }

            // 状態あり・未指定 → synced_through を採用。
            try await upsertSyncState(syncedThrough: "2025-05-10", db: app.db)
            let fromState = try await resolveStartDate(from: nil, db: app.db)
            #expect(fromState == "2025-05-10")
        }
    }

    @Test func computeDocumentSyncedThroughClampsOnFetchFailure() {
        let synced = computeDocumentSyncedThrough(
            from: "2025-06-01",
            to: "2025-06-20",
            previousSyncedThrough: "2025-05-31",
            applyCompleted: true,
            failedFetchDates: ["2025-06-15", "2025-06-18"]
        )
        #expect(synced == "2025-06-14")
    }

    @Test func computeDocumentSyncedThroughKeepsPreviousWhenApplyIncomplete() {
        let synced = computeDocumentSyncedThrough(
            from: "2025-06-01",
            to: "2025-06-20",
            previousSyncedThrough: "2025-05-31",
            applyCompleted: false,
            failedFetchDates: []
        )
        #expect(synced == "2025-05-31")
    }

    @Test func computeDocumentSyncedThroughAdvancesToToWhenFullySuccessful() {
        let synced = computeDocumentSyncedThrough(
            from: "2025-06-01",
            to: "2025-06-20",
            previousSyncedThrough: "2025-05-31",
            applyCompleted: true,
            failedFetchDates: []
        )
        #expect(synced == "2025-06-20")
    }
}
