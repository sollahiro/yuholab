// 訂正 overlay の一時コピー（`blt-xbrl-overlay-<UUID>`）が利用後に残らず、原本が残ること。
// `$TMPDIR` は並列テストや別プロセスも使うので、専用ルートか、自分の書類を指すマニフェストだけを見る。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct XbrlOverlayTemporaryCopyTests {
    private let originalID = "S100AAAA"
    private let correctionID = "S100BBBB"

    // MARK: - materialize

    @Test func removingTemporaryCopyKeepsOriginalAndCorrection() throws {
        try withFixture { fixture in
            let before = try snapshot(fixture.original)
            let annual = materializeOverlaidXbrlDirectory(
                original: fixture.original, overlayDirs: [fixture.correction],
                temporaryRoot: fixture.temporaryRoot)
            #expect(annual.url != fixture.original)
            #expect(overlayDirectories(in: annual.url).map(\.path) == [fixture.correction.path])
            #expect(try contents(fixture.temporaryRoot).count == 1)

            annual.removeTemporaryCopy()
            annual.removeTemporaryCopy()  // 二重に呼んでも害がない
            #expect(try contents(fixture.temporaryRoot).isEmpty)
            #expect(try snapshot(fixture.original) == before)
            #expect(FileManager.default.fileExists(atPath: fixture.correction.path))
        }
    }

    @Test func noCorrectionReturnsOriginalWhichIsNeverRemoved() throws {
        try withFixture { fixture in
            let before = try snapshot(fixture.original)
            let annual = materializeOverlaidXbrlDirectory(
                original: fixture.original, overlayDirs: [], temporaryRoot: fixture.temporaryRoot)
            #expect(annual == AnnualXbrlDirectory(url: fixture.original))
            annual.removeTemporaryCopy()
            #expect(try snapshot(fixture.original) == before)
            #expect(try contents(fixture.temporaryRoot).isEmpty)
        }
    }

    /// コピーは済んだがマニフェストを書けない（同名の空でないディレクトリがある）。
    @Test func manifestWriteFailureRemovesPartialCopyAndFallsBackToOriginal() throws {
        try withFixture { fixture in
            let blocker = fixture.original.appendingPathComponent(xbrlOverlayManifestFileName)
            try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: blocker.appendingPathComponent("keep"))
            try expectFailureLeavesNothing(fixture)
        }
    }

    /// コピーの途中で読めないファイルに当たる。
    @Test func copyFailureRemovesPartialCopyAndFallsBackToOriginal() throws {
        try withFixture { fixture in
            let unreadable = fixture.original.appendingPathComponent("zz-unreadable")
            try Data("x".utf8).write(to: unreadable)
            let fm = FileManager.default
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
            guard !fm.isReadableFile(atPath: unreadable.path) else { return }  // root では再現できない
            try expectFailureLeavesNothing(fixture)
        }
    }

    // MARK: - 呼び出し元

    @Test func statementExtractRemovesCopy() async throws {
        try await withFixture { fixture in
            let before = try snapshot(fixture.original)
            let analyzer = StatementAnalyzer(edinetClient: fixture.context.edinetClient)
            let result = await analyzer.extract(
                docID: originalID, statementTypes: [.incomeStatement],
                correctionDocIDs: [correctionID])
            guard case .resolved = result else {
                Issue.record("expected .resolved")
                return
            }
            #expect(try leftovers(fixture).isEmpty)
            #expect(try snapshot(fixture.original) == before)
        }
    }

    @Test func processDocumentRemovesCopy() async throws {
        try await withFixture { fixture in
            let analyzer = IndividualAnalyzer(
                edinetClient: fixture.context.edinetClient, cacheManager: fixture.context.cacheManager)
            let entry = await analyzer.processDocument(
                ["docID": originalID, "edinet_fy_end": "2024-03-31"],
                correctionDocIDs: [correctionID])
            #expect(entry != nil)
            let left = try leftovers(fixture)
            #expect(left.isEmpty)
        }
    }

    @Test func contextResolversRemoveCopy() async throws {
        try await withFixture { fixture in
            let context = fixture.context
            let ids = [correctionID]

            // 前提: この書類は訂正が重なり、消さなければ残る。
            let annual = try #require(
                await context.downloadAnnualFilingXbrl(docID: originalID, correctionDocIDs: ids))
            let created = try leftovers(fixture)
            #expect(created == [annual.url.lastPathComponent])
            let facts = XBRLUtils.collectAllNumericFacts(in: annual.url, nilAsZero: false)
            #expect(facts["NetSales"]?["CurrentYearDuration"]?.value == 120)
            annual.removeTemporaryCopy()
            #expect(try leftovers(fixture).isEmpty)

            _ = await context.resolvePerShareInformationNote(docID: originalID, correctionDocIDs: ids)
            #expect(try leftovers(fixture).isEmpty, "per_share_information")
            _ = await context.resolveIssuedSharesAndCapitalNote(docID: originalID, correctionDocIDs: ids)
            #expect(try leftovers(fixture).isEmpty, "issued_shares_and_capital")
            _ = await context.generateCompanyOverview(
                docID: originalID, code: "0000", name: "", sector: "", correctionDocIDs: ids)
            #expect(try leftovers(fixture).isEmpty, "overview")
            _ = await context.resolveSegmentBreakdown(docID: originalID, correctionDocIDs: ids)
            #expect(try leftovers(fixture).isEmpty, "segment")
            _ = await context.resolveGeographyBreakdown(docID: originalID, correctionDocIDs: ids)
            #expect(try leftovers(fixture).isEmpty, "geography")
            _ = await context.resolveInterestBearingDebtBreakdown(
                docID: originalID, correctionDocIDs: ids)
            #expect(try leftovers(fixture).isEmpty, "interest_bearing_debt")
        }
    }

    @Test func segmentMemberRolesRemovesCopyBeforeBody() async throws {
        try await withFixture { fixture in
            let result = await fixture.context.withSegmentMemberRoles(
                docID: originalID, correctionDocIDs: [correctionID]
            ) {
                let names = (try? leftovers(fixture)) ?? ["unreadable"]
                return .notApplicable(reason: names.joined(separator: ","))
            }
            guard case .notApplicable(let leftInBody, _) = result else {
                Issue.record("body が呼ばれていない")
                return
            }
            #expect(leftInBody.isEmpty)
        }
    }

    // MARK: - 補助

    private struct Fixture: Sendable {
        let original: URL
        let correction: URL
        let temporaryRoot: URL
        let context: BltServerContext
    }

    private struct NoReconcilingMemberDecider: SegmentMemberRoleDeciding {
        func chooseReconcilingMember(
            candidates: [SegmentMemberRoleCandidate], docID: String
        ) async -> JevChoiceAggregate.Sample {
            JevChoiceAggregate.Sample(
                selected: nil, probability: nil,
                options: candidates.map(\.key) + [JevDecision.noneOfThese], model: "m")
        }
    }

    private func makeFixture(in root: URL) throws -> Fixture {
        let context = BltServerContext(
            apiKey: "", cacheDir: root.appendingPathComponent("cache", isDirectory: true),
            segmentMemberRoleDecider: NoReconcilingMemberDecider())
        let store = EdinetCacheStore(cacheDir: edinetCacheDir(context.cacheDir))
        let temporaryRoot = root.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        func package(_ docID: String, sales: Int) throws -> URL {
            let dir = store.xbrlDir(docID)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let xml = XBRLTestSupport.makeXbrlDuration(
                """
                <jppfs_cor:NetSales contextRef="CurrentYearDuration" unitRef="JPY" decimals="0">\(sales)</jppfs_cor:NetSales>
                """)
            try Data(xml.utf8).write(to: dir.appendingPathComponent("instance.xml"))
            try Data().write(to: dir.appendingPathComponent(EdinetCacheStore.xbrlExtractCompleteMarker))
            return dir
        }
        return Fixture(
            original: try package(originalID, sales: 100),
            correction: try package(correctionID, sales: 120),
            temporaryRoot: temporaryRoot, context: context)
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let root = try ServiceTestSupport.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        try body(makeFixture(in: root))
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let root = try ServiceTestSupport.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(makeFixture(in: root))
    }

    private func expectFailureLeavesNothing(_ fixture: Fixture) throws {
        let names = try contents(fixture.original)
        let annual = materializeOverlaidXbrlDirectory(
            original: fixture.original, overlayDirs: [fixture.correction],
            temporaryRoot: fixture.temporaryRoot)
        #expect(annual == AnnualXbrlDirectory(url: fixture.original))
        annual.removeTemporaryCopy()
        #expect(try contents(fixture.temporaryRoot).isEmpty)
        #expect(try contents(fixture.original) == names)
    }

    /// `$TMPDIR` に残った overlay のうち、この fixture の訂正を指すもの。
    private func leftovers(_ fixture: Fixture) throws -> [String] {
        let tmp = FileManager.default.temporaryDirectory
        return try contents(tmp).filter { name in
            name.hasPrefix("blt-xbrl-overlay-")
                && overlayDirectories(in: tmp.appendingPathComponent(name))
                    .contains { $0.path == fixture.correction.path }
        }
    }

    private func contents(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    private func snapshot(_ dir: URL) throws -> [String: Data] {
        try Dictionary(
            uniqueKeysWithValues: contents(dir).map {
                ($0, try Data(contentsOf: dir.appendingPathComponent($0)))
            })
    }
}
