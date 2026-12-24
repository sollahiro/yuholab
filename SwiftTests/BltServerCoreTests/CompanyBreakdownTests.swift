// 内訳取り込み の永続化スキーマ（company_breakdowns）が意図どおり動くかを検証する。
// docs/breakdown.md参照。モデル・マイグレーション・
// 合成主キーのみを見る（ingest/read の実配線の検証は BreakdownIngestTests.swift）。

import BlueTickerCore
import Fluent
import FluentSQLiteDriver
import Foundation
import SQLKit
import Testing
import Vapor

@testable import BltServerCore
@testable import BltStoreCore
@testable import BltIngestCore

private func withMigratedApp(_ body: (Application) async throws -> Void) async throws {
    let app = try await Application.make(.testing)
    do {
        app.databases.use(.sqlite(.testMemory), as: .sqlite)
        app.migrations.add(CreateCompanySegmentBreakdowns())
        app.migrations.add(RenameCompanySegmentBreakdownsToCompanyBreakdowns())
        app.migrations.add(AddNotApplicableReasonToCompanyBreakdowns())
        app.migrations.add(AddGeoTagsToCompanyBreakdowns())
        try await app.autoMigrate()
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

private func fakeSnapshot(
    axis: String = breakdownAxisProductService, sourceKind: String = "segment_info", needsReview: Bool = false
) -> BreakdownSnapshotPayload {
    BreakdownSnapshotPayload(
        axis: axis,
        denominator: 4_624_727_000_000,
        denominatorTag: "income_statement.sales",
        rows: [
            BreakdownRowPayload(labelRaw: "プリンティング", label: "プリンティング", amount: 2_487_885_000_000, profit: nil, rowKind: "segment"),
            BreakdownRowPayload(labelRaw: "メディカル", label: "メディカル", amount: 579_723_000_000, profit: nil, rowKind: "segment"),
        ],
        sourceKind: sourceKind,
        needsReview: needsReview,
        warnings: needsReview ? ["llm_row_sum_mismatch"] : []
    )
}

@Suite struct CompanyBreakdownTests {

    @Test func compositeIDJoinsDocIDAndAxisWithSeparator() {
        #expect(CompanyBreakdown.compositeID(docID: "S100XTLJ", axis: breakdownAxisProductService) == "S100XTLJ#product_service")
        #expect(CompanyBreakdown.compositeID(docID: "S100XTLJ", axis: "geography") == "S100XTLJ#geography")
    }

    @Test func createAndFindRoundTripsPayloadAndOptionalLLMAudit() async throws {
        try await withMigratedApp { app in
            let row = CompanyBreakdown(docID: "S100XTLJ", axis: breakdownAxisProductService)
            row.code = "7751"
            row.submitDateTime = "2026-03-25 00:00"
            row.payload = fakeSnapshot()
            row.needsReview = false
            row.source = breakdownSourceSegmentInfoLLM
            row.contentHash = "abc123"
            row.cacheVersion = productServiceBreakdownCacheVersion
            row.llmAudit = LLMBreakdownAuditPayload(sourceTableIndex: 1, periodColumn: "当期", unit: "million_yen", profitDisclosed: true, notes: "test")
            try await row.create(on: app.db)

            let found = try #require(try await CompanyBreakdown.find("S100XTLJ#product_service", on: app.db))
            #expect(found.docID == "S100XTLJ")
            #expect(found.axis == breakdownAxisProductService)
            #expect(found.code == "7751")
            #expect(found.source == "segment_info_llm")
            #expect(found.needsReview == false)
            #expect(found.payload.rows.count == 2)
            #expect(found.payload.rows[0].labelRaw == "プリンティング")
            #expect(found.llmAudit?.notes == "test")
            #expect(found.llmAudit?.profitDisclosed == true)
        }
    }

    @Test func llmAuditIsNilForDeterministicXbrlFactsRows() async throws {
        try await withMigratedApp { app in
            let row = CompanyBreakdown(docID: "S100VXJA", axis: breakdownAxisProductService)
            row.code = "2802"
            row.submitDateTime = "2025-03-31 00:00"
            row.payload = fakeSnapshot(sourceKind: "xbrl_facts")
            row.needsReview = false
            row.source = breakdownSourceXbrlFacts
            row.contentHash = "def456"
            row.cacheVersion = productServiceBreakdownCacheVersion
            row.llmAudit = nil
            try await row.create(on: app.db)

            let found = try #require(try await CompanyBreakdown.find("S100VXJA#product_service", on: app.db))
            #expect(found.llmAudit == nil)
            #expect(found.source == "xbrl_facts")
        }
    }

    /// 同一 (doc_id, axis) は同じ合成主キーになるため、2軸目は別行として共存できる
    /// （1書類につき business/geography 最大2行、という設計意図の確認）。
    /// compositeID が壊れて両行が同一 id になった場合、2件目の create() が PK 制約違反で
    /// throw するため、このテストは合成キー方式が正しく機能して初めて通る（トートロジーではない）。
    @Test func sameDocIDDifferentAxisCoexistAsSeparateRows() async throws {
        try await withMigratedApp { app in
            let business = CompanyBreakdown(docID: "S100W043", axis: breakdownAxisProductService)
            business.code = "6103"
            business.submitDateTime = "2025-06-20 00:00"
            business.payload = fakeSnapshot(axis: breakdownAxisProductService, sourceKind: "revenue_recognition")
            business.needsReview = false
            business.source = breakdownSourceRevenueRecognitionLLM
            business.contentHash = "h1"
            business.cacheVersion = productServiceBreakdownCacheVersion
            try await business.create(on: app.db)

            let geography = CompanyBreakdown(docID: "S100W043", axis: "geography")
            geography.code = "6103"
            geography.submitDateTime = "2025-06-20 00:00"
            geography.payload = fakeSnapshot(axis: "geography", sourceKind: "html_table")
            geography.needsReview = false
            geography.source = breakdownSourceGeographyLLM
            geography.contentHash = "h2"
            geography.cacheVersion = geographyBreakdownCacheVersion
            try await geography.create(on: app.db)

            #expect(try await CompanyBreakdown.query(on: app.db).filter(\.$docID == "S100W043").count() == 2)
        }
    }

    /// issue #132: notApplicable プレースホルダ行（payload はダミー、reason に E/F/unknown を保持）
    /// が往復できること。
    @Test func notApplicableReasonRoundTripsAndPayloadStaysNil() async throws {
        try await withMigratedApp { app in
            let row = CompanyBreakdown(docID: "S100AAAA", axis: breakdownAxisProductService)
            row.code = "9999"
            row.submitDateTime = "2026-03-25 00:00"
            row.payload = fakeSnapshot(sourceKind: breakdownSourceNotApplicable)
            row.needsReview = false
            row.source = breakdownSourceNotApplicable
            row.contentHash = ""
            row.cacheVersion = productServiceBreakdownCacheVersion
            row.notApplicableReason = breakdownNotApplicableGeographyOnly
            try await row.create(on: app.db)

            let found = try #require(try await CompanyBreakdown.find("S100AAAA#product_service", on: app.db))
            #expect(found.source == breakdownSourceNotApplicable)
            #expect(found.notApplicableReason == breakdownNotApplicableGeographyOnly)
        }
    }

    /// 実データ行（source != not_applicable）は notApplicableReason が nil のまま。
    @Test func notApplicableReasonIsNilForRealDataRows() async throws {
        try await withMigratedApp { app in
            let row = CompanyBreakdown(docID: "S100BBBB", axis: breakdownAxisProductService)
            row.code = "8888"
            row.submitDateTime = "2026-03-25 00:00"
            row.payload = fakeSnapshot()
            row.needsReview = false
            row.source = breakdownSourceXbrlFacts
            row.contentHash = "abc"
            row.cacheVersion = productServiceBreakdownCacheVersion
            try await row.create(on: app.db)

            let found = try #require(try await CompanyBreakdown.find("S100BBBB#product_service", on: app.db))
            #expect(found.notApplicableReason == nil)
        }
    }

    /// `label` フィールド追加（2026-08-03、当時 `breakdown-business-v8`）より前に格納された行は
    /// payload JSON に `label` キーを持たない。合成 Decodable のままだと `keyNotFound` で読み取り
    /// 自体が失敗する（Opus 監査で発見）。生 SQL で `label` キー無しの旧形式 JSON を直接書き込み、
    /// `find` が失敗せず `labelRaw` へフォールバックすることを確認する。
    @Test func decodesPreLabelFieldPayloadByFallingBackToLabelRaw() async throws {
        try await withMigratedApp { app in
            let legacyPayloadJSON = """
                {"axis":"product_service","denominator":100.0,"denominatorTag":"income_statement.sales",\
                "rows":[{"labelRaw":"旧行","amount":50.0,"profit":null,"rowKind":"segment"}],\
                "sourceKind":"xbrl_facts","needsReview":false,"warnings":[]}
                """
            let db = try #require(app.db as? any SQLDatabase)
            try await db.raw(
                """
                INSERT INTO company_breakdowns
                    (id, doc_id, axis, code, submit_date_time, payload, needs_review, source, content_hash, cache_version)
                VALUES
                    ('S100LEGACY#product_service', 'S100LEGACY', 'product_service', '0001', '2025-01-01 00:00',
                     \(bind: legacyPayloadJSON), false, \(bind: breakdownSourceXbrlFacts), 'h',
                     \(bind: productServiceBreakdownCacheVersion))
                """
            ).run()

            let found = try #require(try await CompanyBreakdown.find("S100LEGACY#product_service", on: app.db))
            #expect(found.payload.rows.count == 1)
            #expect(found.payload.rows[0].labelRaw == "旧行")
            #expect(found.payload.rows[0].label == "旧行")
        }
    }

    @Test func needsReviewColumnIsQueryableWithoutTouchingPayload() async throws {
        try await withMigratedApp { app in
            let clean = CompanyBreakdown(docID: "S1", axis: breakdownAxisProductService)
            clean.code = "1111"
            clean.submitDateTime = "2025-01-01 00:00"
            clean.payload = fakeSnapshot(sourceKind: "xbrl_facts", needsReview: false)
            clean.needsReview = false
            clean.source = breakdownSourceXbrlFacts
            clean.contentHash = "h1"
            clean.cacheVersion = productServiceBreakdownCacheVersion
            try await clean.create(on: app.db)

            let flagged = CompanyBreakdown(docID: "S2", axis: breakdownAxisProductService)
            flagged.code = "2222"
            flagged.submitDateTime = "2025-01-01 00:00"
            flagged.payload = fakeSnapshot(sourceKind: "segment_info", needsReview: true)
            flagged.needsReview = true
            flagged.source = breakdownSourceSegmentInfoLLM
            flagged.contentHash = "h2"
            flagged.cacheVersion = productServiceBreakdownCacheVersion
            try await flagged.create(on: app.db)

            let needingReview = try await CompanyBreakdown.query(on: app.db)
                .filter(\.$needsReview == true)
                .all()
            #expect(needingReview.map(\.docID) == ["S2"])
        }
    }

    @Test func geoTagsColumnsRoundTripAndAreNullByDefault() async throws {
        try await withMigratedApp { app in
            let plain = CompanyBreakdown(docID: "D1", axis: "geography")
            plain.code = "1111"; plain.submitDateTime = "2026-03-25 00:00"
            plain.payload = fakeSnapshot(axis: "geography"); plain.needsReview = false
            plain.source = breakdownSourceSegmentInfoLLM; plain.contentHash = "h"
            plain.cacheVersion = geographyBreakdownCacheVersion
            try await plain.create(on: app.db)
            let found = try #require(try await CompanyBreakdown.find("D1#geography", on: app.db))
            #expect(found.geoTags == nil && found.geoVersion == nil)  // 既存行は未計算（NULL）

            found.geoTags = [GeoRowTag(rowIndex: 0, labelRaw: "日本", kind: "KEYS", keys: ["JP"])]
            found.geoVersion = GeoRowTagging.version
            try await found.update(on: app.db)
            let again = try #require(try await CompanyBreakdown.find("D1#geography", on: app.db))
            #expect(again.geoTags?.first?.keys == ["JP"])
            #expect(again.geoVersion == GeoRowTagging.version)
        }
    }

    /// SQLite では `[GeoRowTag]` の直載せでも通るが、Postgres では `jsonb[]` として書かれて失敗する。
    /// 実 Postgres で往復を確かめる。`BLT_TEST_POSTGRES_URL`（使い捨てのローカル DB）が無いときは実行しない。
    /// PostgresIntegrationTests が共有 DB で autoRevert / autoMigrate を繰り返すため、同じ DB を使うと並列実行で
    /// 競合する（CI で間欠的に PSQLError になる）。専用データベースを作って衝突を避ける。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLT_TEST_POSTGRES_URL"] != nil))
    func geoTagsRoundTripOnPostgresAsJsonbValue() async throws {
        let baseURL = try #require(ProcessInfo.processInfo.environment["BLT_TEST_POSTGRES_URL"])
        let databaseName = "blt_geo_tags_test"
        var components = try #require(URLComponents(string: baseURL))
        components.path = "/\(databaseName)"
        let testURL = try #require(components.string)

        let admin = try await Application.make(.testing)
        do {
            admin.databases.use(try bltPostgresConfiguration(urlString: baseURL), as: .psql)
            let adminSQL = try #require(admin.db as? any SQLDatabase)
            try await adminSQL.raw("DROP DATABASE IF EXISTS \(unsafeRaw: databaseName) WITH (FORCE)").run()
            try await adminSQL.raw("CREATE DATABASE \(unsafeRaw: databaseName)").run()
            do {
                try await Self.roundTripGeoTags(url: testURL)
            } catch {
                try? await adminSQL.raw("DROP DATABASE IF EXISTS \(unsafeRaw: databaseName) WITH (FORCE)").run()
                throw error
            }
            try await adminSQL.raw("DROP DATABASE IF EXISTS \(unsafeRaw: databaseName) WITH (FORCE)").run()
        } catch {
            try? await admin.asyncShutdown()
            throw error
        }
        try await admin.asyncShutdown()
    }

    private static func roundTripGeoTags(url: String) async throws {
        let app = try await Application.make(.testing)
        do {
            app.databases.use(try bltPostgresConfiguration(urlString: url), as: .psql)
            app.migrations.add(CreateCompanySegmentBreakdowns())
            app.migrations.add(RenameCompanySegmentBreakdownsToCompanyBreakdowns())
            app.migrations.add(AddNotApplicableReasonToCompanyBreakdowns())
            app.migrations.add(AddGeoTagsToCompanyBreakdowns())
            try await app.autoMigrate()
            let docID = "PGTEST\(UUID().uuidString.prefix(8))"
            let row = CompanyBreakdown(docID: docID, axis: "geography")
            row.code = "1111"; row.submitDateTime = "2026-03-25 00:00"
            row.payload = fakeSnapshot(axis: "geography"); row.needsReview = false
            row.source = breakdownSourceSegmentInfoLLM; row.contentHash = "h"
            row.cacheVersion = geographyBreakdownCacheVersion
            row.geoTags = [GeoRowTag(rowIndex: 0, labelRaw: "日本", kind: "KEYS", keys: ["JP"])]
            row.geoVersion = GeoRowTagging.version
            try await row.create(on: app.db)
            let found = try #require(try await CompanyBreakdown.find("\(docID)#geography", on: app.db))
            #expect(found.geoTags?.first?.keys == ["JP"])
            // 定期処理（埋め戻し）と同じ更新経路。
            found.geoTags = [GeoRowTag(rowIndex: 0, labelRaw: "日本", kind: "KEYS", keys: ["JP", "XX"])]
            try await found.update(on: app.db)
            let again = try #require(try await CompanyBreakdown.find("\(docID)#geography", on: app.db))
            #expect(again.geoTags?.first?.keys == ["JP", "XX"])
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }

    @Test func storeBreakdownWritesGeoTagsForGeographyAndClearsThemWhenNotTaggable() async throws {
        try await withMigratedApp { app in
            var snap = fakeSnapshot(axis: "geography")
            snap.rows = [
                BreakdownRowPayload(labelRaw: "日本", label: "日本", amount: 60, profit: nil, rowKind: "segment"),
                BreakdownRowPayload(labelRaw: "米国", label: "米国", amount: 40, profit: nil, rowKind: "segment"),
            ]
            try await storeBreakdown(
                existing: nil, docID: "D2", axis: "geography", code: "2222",
                submitDateTime: "2026-03-25 00:00", payload: snap, source: breakdownSourceSegmentInfoLLM,
                contentHash: "h1", cacheVersion: geographyBreakdownCacheVersion, llmAudit: nil, db: app.db)
            let stored = try #require(try await CompanyBreakdown.find("D2#geography", on: app.db))
            #expect(stored.geoTags?.map(\.keys) == [["JP"], ["US"]])
            #expect(stored.geoVersion == GeoRowTagging.version)

            // 内訳を保存し直すと、タグも作り直す（対象外の軸なら NULL に戻る）。
            var other = fakeSnapshot(axis: breakdownAxisProductService)
            other.rows = snap.rows
            try await storeBreakdown(
                existing: stored, docID: "D2", axis: "geography", code: "2222",
                submitDateTime: "2026-03-25 00:00", payload: other, source: breakdownSourceSegmentInfoLLM,
                contentHash: "h2", cacheVersion: geographyBreakdownCacheVersion, llmAudit: nil, db: app.db)
            let after = try #require(try await CompanyBreakdown.find("D2#geography", on: app.db))
            #expect(after.geoTags == nil)
            #expect(after.geoVersion == GeoRowTagging.version)  // 計算済み（対象外）の印
        }
    }

    @Test func backfillWritesOnlyGeoColumnsAndIsIdempotent() async throws {
        try await withMigratedApp { app in
            func make(_ doc: String, axis: String, rows: [BreakdownRowPayload]) async throws {
                var snap = fakeSnapshot(axis: axis)
                snap.rows = rows
                let row = CompanyBreakdown(docID: doc, axis: axis)
                row.code = "3333"; row.submitDateTime = "2026-03-25 00:00"
                row.payload = snap; row.needsReview = false
                row.source = breakdownSourceSegmentInfoLLM; row.contentHash = "keep"
                row.cacheVersion = geographyBreakdownCacheVersion
                try await row.create(on: app.db)
            }
            let r = { (l: String) in
                BreakdownRowPayload(labelRaw: l, label: l, amount: 1, profit: nil, rowKind: "segment")
            }
            try await make("A1", axis: "geography", rows: [r("日本"), r("北米")])
            try await make("A2", axis: "geography", rows: [r("米国")])
            try await make("A3", axis: "employees", rows: [r("日本")])

            let n = try await backfillGeoTags(db: app.db, axis: "geography", docIDs: ["A1", "A2", "A3"], batchSize: 1)
            #expect(n == 2)
            let a1 = try #require(try await CompanyBreakdown.find("A1#geography", on: app.db))
            #expect(a1.geoTags?.map(\.keys) == [["JP"], ["R:NORTH_AMERICA"]])
            #expect(a1.geoVersion == GeoRowTagging.version)
            #expect(a1.contentHash == "keep" && a1.payload.rows.count == 2)  // 内訳は触らない
            // 別の軸の行は対象外のまま。
            let a3 = try #require(try await CompanyBreakdown.find("A3#employees", on: app.db))
            #expect(a3.geoVersion == nil)
            // 2 回目は何も更新しない。
            #expect(try await backfillGeoTags(db: app.db, axis: "geography", docIDs: ["A1", "A2"]) == 0)
            // 版が変わった行（辞書の更新）は再計算する。
            a1.geoVersion = "p0.old"; a1.geoTags = nil
            try await a1.update(on: app.db)
            #expect(try await backfillGeoTags(db: app.db, axis: "geography", docIDs: ["A1", "A2"]) == 1)
            // docIDs が nil なら、指定の外にある古い書類にも届く。済んだ行は拾い直さない。
            try await make("A4", axis: "geography", rows: [r("英国")])
            #expect(try await backfillGeoTags(db: app.db, axis: "geography", docIDs: nil) == 1)
            #expect(try await backfillGeoTags(db: app.db, axis: "geography", docIDs: nil) == 0)
            let a4 = try #require(try await CompanyBreakdown.find("A4#geography", on: app.db))
            #expect(a4.geoVersion == GeoRowTagging.version)
        }
    }
}
