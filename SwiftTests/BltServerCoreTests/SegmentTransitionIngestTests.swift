// つなぎの ingest（company_segment_transitions）と年次応答が、同じ「前年」を見ること。
// 同じ決算期の書類が 2 つある会社でも、前年とのつなぎを消さない。

import Fluent
import FluentSQLiteDriver
import Foundation
import Testing
import Vapor

@testable import BltIngestCore
@testable import BltStoreCore
@testable import BlueTickerCore

private func withMigratedApp(_ body: (Application) async throws -> Void) async throws {
    let app = try await Application.make(.testing)
    do {
        app.databases.use(.sqlite(.memory), as: .sqlite)
        app.migrations.add(CreateEdinetDocument())
        app.migrations.add(AddParentDocIDToEdinetDocuments())
        app.migrations.add(CreateCompanySegmentBreakdowns())
        app.migrations.add(RenameCompanySegmentBreakdownsToCompanyBreakdowns())
        app.migrations.add(AddNotApplicableReasonToCompanyBreakdowns())
        app.migrations.add(CreateCompanySegmentTransitions())
        try await app.autoMigrate()
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

private func segmentRow(_ local: String, value: Double) -> BreakdownRowPayload {
    var row = BreakdownRowPayload(
        labelRaw: local, label: local, amount: value, profit: nil, rowKind: "segment")
    row.segmentKey = "E00001:ext:\(local)"
    row.externalSales = BreakdownMetricCellPayload(
        value: value, basis: breakdownSourceXbrlFacts, source: "NetSales", decimals: -6)
    return row
}

private func seedYear(
    docID: String, periodEnd: String, submit: String, rows: [BreakdownRowPayload], db: Database
) async throws {
    let doc = EdinetDocument()
    doc.id = docID
    doc.edinetCode = "E00001"
    doc.secCode = "12340"
    doc.filerName = "テスト株式会社"
    doc.docTypeCode = Api.docTypeAnnualReport
    doc.ordinanceCode = Api.ordinanceCompanyDisclosure
    doc.formCode = "030000"
    doc.submitDateTime = submit
    doc.periodEnd = periodEnd
    try await doc.create(on: db)

    let row = CompanyBreakdown(docID: docID, axis: breakdownAxisSegment)
    row.code = "1234"
    row.submitDateTime = submit
    row.payload = BreakdownSnapshotPayload(
        axis: breakdownAxisSegment, denominator: 1, denominatorTag: "NetSales", rows: rows,
        sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])
    row.needsReview = false
    row.source = breakdownSourceXbrlFacts
    row.contentHash = "h"
    row.cacheVersion = segmentBreakdownCacheVersion
    try await row.create(on: db)
}

@Suite struct SegmentTransitionIngestTests {
    @Test func periodicRunPicksOnlyRecentlyWrittenListedCompanies() async throws {
        try await withMigratedApp { app in
            let db = app.db
            try await seedYear(
                docID: "S2025", periodEnd: "2025-03-31", submit: "2025-06-20 09:00",
                rows: [segmentRow("AMember", value: 10_000_000)], db: db)
            let hourAgo = Date().addingTimeInterval(-3600)
            #expect(
                try await segmentTransitionUpdatedCodes(db: db, listedCodes: ["1234"], since: hourAgo)
                    == ["1234"])
            #expect(
                try await segmentTransitionUpdatedCodes(db: db, listedCodes: ["9999"], since: hourAgo)
                    .isEmpty)
            let later = Date().addingTimeInterval(3600)
            #expect(
                try await segmentTransitionUpdatedCodes(db: db, listedCodes: ["1234"], since: later)
                    .isEmpty)
            // 行を書き直すと、対象に戻る。
            let row = try #require(try await CompanyBreakdown.query(on: db).first())
            try await Task.sleep(for: .milliseconds(20))
            let beforeUpdate = Date()
            try await Task.sleep(for: .milliseconds(20))
            row.contentHash = "h2"
            try await row.update(on: db)
            #expect(
                try await segmentTransitionUpdatedCodes(db: db, listedCodes: ["1234"], since: beforeUpdate)
                    == ["1234"])
        }
    }

    @Test func goodwillAndFixedAssetsNeedAnExplicitAxis() {
        #expect(!isBreakdownAxisSelected(breakdownAxisGoodwill, axes: nil))
        #expect(!isBreakdownAxisSelected(breakdownAxisFixedAssets, axes: nil))
        #expect(isBreakdownAxisSelected(breakdownAxisSegment, axes: nil))
        #expect(isBreakdownAxisSelected(breakdownAxisInterestBearingDebt, axes: nil))
        #expect(isBreakdownAxisSelected(breakdownAxisGoodwill, axes: [breakdownAxisGoodwill]))
        #expect(!isBreakdownAxisSelected(breakdownAxisSegment, axes: [breakdownAxisGoodwill]))
    }

    @Test func twoFilingsForOnePeriodKeepThePriorYearLink() async throws {
        try await withMigratedApp { app in
            let db = app.db
            // 2025/3 期: A と Old。2026/3 期: A と New（Old が消えて New が出た）。
            // 2026/3 期は同じ決算期で 2 書類（後から出した方が採用される）。
            try await seedYear(
                docID: "S2025", periodEnd: "2025-03-31", submit: "2025-06-20 09:00",
                rows: [segmentRow("AMember", value: 10_000_000), segmentRow("OldMember", value: 5_000_000)], db: db)
            try await seedYear(
                docID: "S2026a", periodEnd: "2026-03-31", submit: "2026-06-20 09:00",
                rows: [segmentRow("AMember", value: 11_000_000), segmentRow("NewMember", value: 6_000_000)], db: db)
            try await seedYear(
                docID: "S2026b", periodEnd: "2026-03-31", submit: "2026-07-01 09:00",
                rows: [segmentRow("AMember", value: 12_000_000), segmentRow("NewMember", value: 6_000_000)], db: db)

            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"])

            let stored = try await CompanySegmentTransition.query(on: db)
                .filter(\.$code == "1234")
                .all()
            #expect(Set(stored.map(\.fyEnd)) == ["2026-03-31"])
            #expect(
                Set(stored.map { "\($0.oldKey ?? "-")>\($0.newKey ?? "-")" }) == [
                    "E00001:ext:OldMember>-", "->E00001:ext:NewMember",
                ])

            guard
                case .found(let object) = try await loadStoredSegmentWaterfall(
                    code: "1234", metric: segmentWaterfallMetricExternalSales, key: nil, years: 5,
                    fiscalYear: nil, db: db)
            else {
                Issue.record("年次応答が無い")
                return
            }
            let years = try #require(object["years"] as? [[String: Any]])
            #expect(years.map { $0["doc_id"] as? String } == ["S2026b", "S2025"])
            // Old が消えて New が出たので、この年は折れ線を切る。
            #expect(years[0][segmentWaterfallLineCutKey] as? Bool == true)

            // 同じ内容でもう一度回しても行は書き直さない（id と件数が同じ）。
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"])
            let again = try await CompanySegmentTransition.query(on: db)
                .filter(\.$code == "1234")
                .all()
            #expect(again.count == stored.count)
        }
    }

    @Test func reorgJudgementsAreStoredOnceAndServedAsLinks() async throws {
        try await withMigratedApp { app in
            let db = app.db
            try await seedYear(
                docID: "S2025", periodEnd: "2025-03-31", submit: "2025-06-20 09:00",
                rows: [segmentRow("AlphaMember", value: 10_000_000), segmentRow("BetaMember", value: 5_000_000)],
                db: db)
            try await seedYear(
                docID: "S2026", periodEnd: "2026-03-31", submit: "2026-06-20 09:00",
                rows: [segmentRow("GammaMember", value: 9_000_000), segmentRow("DeltaMember", value: 8_000_000)],
                db: db)
            let calls = JudgeCalls()
            let judge: SegmentReorgJudge = { question, previousDocID, docID in
                await calls.record([previousDocID, docID])
                return SegmentReorgJudgement(verdicts: question.old.map { old in
                    old.key.hasSuffix("AlphaMember")
                        ? SegmentReorgVerdict(
                            oldKey: old.key,
                            newKey: question.new.first { $0.key.hasSuffix("GammaMember") }?.key,
                            decision: segmentTransitionDecisionSuccessor)
                        : SegmentReorgVerdict(
                            oldKey: old.key, newKey: nil,
                            decision: segmentTransitionDecisionSuccessorReview, classified: true)
                }, basis: question.asksBasis ? segmentTransitionDecisionBasisUnchanged : nil)
            }
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"], judge: judge)
            let first = try await CompanySegmentTransition.query(on: db).filter(\.$code == "1234").all()
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"], judge: judge)
            let second = try await CompanySegmentTransition.query(on: db).filter(\.$code == "1234").all()

            #expect(await calls.values == [["S2025", "S2026"]])

            // 古い版の「決められない」は聞き直す。決まった行と今の版の行は聞き直さない。
            for row in second where row.decision == segmentTransitionDecisionSuccessorReview {
                row.matched = segmentTransitionMatchedReorg
                try await row.update(on: db)
            }
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"], judge: judge)
            #expect(await calls.values.count == 2)
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"], judge: judge)
            #expect(await calls.values.count == 2)
            #expect(Set(first.compactMap(\.id)) == Set(second.compactMap(\.id)))
            // 移り先の判定 2 行と、切り方の変更の 1 行。
            #expect(second.filter { segmentTransitionSuccessorDecisions.contains($0.decision) }.count == 3)

            guard
                case .found(let object) = try await loadStoredSegmentWaterfall(
                    code: "1234", metric: segmentWaterfallMetricExternalSales, key: nil, years: 5,
                    fiscalYear: nil, db: db)
            else {
                Issue.record("年次応答が無い")
                return
            }
            let year = try #require((object["years"] as? [[String: Any]])?.first)
            #expect(
                year[segmentWaterfallReorgLinksKey] as? [[String: String]] == [
                    ["from": "E00001:ext:AlphaMember", "to": "E00001:ext:GammaMember", "basis": "jev"]
                ])
        }
    }

    @Test func undecidedRowsAreClassifiedOnceAndSplitsAreStoredPerDestination() async throws {
        try await withMigratedApp { app in
            let db = app.db
            try await seedYear(
                docID: "S2025", periodEnd: "2025-03-31", submit: "2025-06-20 09:00",
                rows: [segmentRow("AlphaMember", value: 10_000_000), segmentRow("BetaMember", value: 5_000_000)],
                db: db)
            try await seedYear(
                docID: "S2026", periodEnd: "2026-03-31", submit: "2026-06-20 09:00",
                rows: [segmentRow("GammaMember", value: 9_000_000), segmentRow("DeltaMember", value: 8_000_000)],
                db: db)
            // 分類を持たない版の判定: どちらも決められない。
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"]) { question, _, _ in
                SegmentReorgJudgement(verdicts: question.old.map {
                    SegmentReorgVerdict(
                        oldKey: $0.key, newKey: nil, decision: segmentTransitionDecisionSuccessorReview)
                })
            }
            let calls = JudgeCalls()
            let classify: SegmentReorgJudge = { question, _, _ in
                await calls.record(
                    ["\(question.old.count)", "\(question.classifyOnly.count)", "\(question.asksBasis)"])
                return SegmentReorgJudgement(
                    verdicts: question.classifyOnly.map { old in
                        old.key.hasSuffix("AlphaMember")
                            ? SegmentReorgVerdict(
                                oldKey: old.key, newKey: nil,
                                decision: segmentTransitionDecisionSuccessorSplit,
                                splitKeys: question.new.map(\.key), classified: true)
                            : SegmentReorgVerdict(
                                oldKey: old.key, newKey: nil,
                                decision: segmentTransitionDecisionSuccessorNone, classified: true)
                    },
                    basis: segmentTransitionDecisionBasisChanged)
            }
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"], judge: classify)
            let first = try await CompanySegmentTransition.query(on: db).filter(\.$code == "1234").all()
            try await runSegmentTransitionIngest(db: db, listedCodes: ["1234"], judge: classify)
            let second = try await CompanySegmentTransition.query(on: db).filter(\.$code == "1234").all()

            // 移り先は聞き直さず、分類だけを 1 回聞く。
            #expect(await calls.values == [["0", "2", "true"]])
            #expect(Set(first.compactMap(\.id)) == Set(second.compactMap(\.id)))
            // 分割の行き先 2 行、終了 1 行、切り方 1 行。
            #expect(second.filter { segmentTransitionSuccessorDecisions.contains($0.decision) }.count == 4)

            guard
                case .found(let object) = try await loadStoredSegmentWaterfall(
                    code: "1234", metric: segmentWaterfallMetricExternalSales, key: nil, years: 5,
                    fiscalYear: nil, db: db)
            else {
                Issue.record("年次応答が無い")
                return
            }
            let year = try #require((object["years"] as? [[String: Any]])?.first)
            #expect((year[segmentWaterfallReorgSplitsKey] as? [[String: Any]])?.count == 1)
            #expect((year[segmentWaterfallReorgEndsKey] as? [[String: String]])?.count == 1)
            #expect(year[segmentWaterfallReorgBasisChangedKey] as? Bool == true)
            let segments = try #require(year[segmentWaterfallSegmentsKey] as? [[String: Any]])
            #expect(segments.allSatisfy {
                ($0[segmentWaterfallPriorKey] as? [String: Any])?["basis"] as? String != segmentTransitionBasisJev
            })
        }
    }
}

private actor JudgeCalls {
    private(set) var values: [[String]] = []
    func record(_ value: [String]) { values.append(value) }
}
