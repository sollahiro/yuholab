// 実 EDINET XBRL：当期の報告セグメント売上 member が 2 以上なら専用タグを信じない。
// 7063 S100P97P / 1711 S100RADQ / 2321 S100YNI3 は 2 セグメント。
// 5125 S100UGFD は当期タグ＋当期 member 0 で単一。9853 S100LST1 は Prior タグ＋当期 member 0 で単一。
// 4167 S100OFB9 は製品・サービス別表が前期だけ（当期は 90％超で省略）なので単一。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct RealXbrlCurrentYearSingleSegmentTests {

    private static let xbrlRoot: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/blue-ticker/analysis_cache/external/edinet/xbrl")
    }()

    private static func xbrlDir(_ docID: String) -> URL {
        xbrlRoot.appendingPathComponent("\(docID)_xbrl")
    }

    private static func cacheAvailable(_ docID: String) -> Bool {
        FileManager.default.fileExists(atPath: xbrlDir(docID).path)
    }

    private static func ensureAvailable(_ docID: String) async -> Bool {
        await SmokeCacheSupport.ensureCached([docID], cacheDir: xbrlRoot)
        guard cacheAvailable(docID) else {
            TestVerboseLog.print("SKIP   \(docID): XBRL キャッシュなし（BLT_EDINET_API_KEY 未設定または取得失敗）")
            return false
        }
        return true
    }

    private static func segmentLabels(_ snapshot: BreakdownSnapshot) -> Set<String> {
        Set(
            snapshot.rows.filter { $0.rowKind == "segment" }.flatMap { row -> [String] in
                [row.labelRaw, row.label].compactMap { $0 }
            })
    }

    private func noteContext() -> BltServerContext {
        BltServerContext(
            apiKey: "test", cacheDir: URL(fileURLWithPath: NSTemporaryDirectory()))
    }

    /// 7063 S100P97P: Prior 専用タグの定型文が残るが、当期は MX / EX の 2 報告セグメント。
    // source: code=7063 fy_end=2022-06-30 doc_id=S100P97P page=0 field=segment.MX
    // reroute to segment axis, values unchanged, approved by BLT_Tester

    /// 1711 S100RADQ: 当期の報告セグメントが 2 以上。専用タグがあっても single_segment_disclosed にしない。
    @Test func code1711S100RADQBuildsTwoSegmentsNotSingleSegmentDisclosed() async throws {
        try await expectTwoCurrentYearReportableSegments(docID: "S100RADQ")
    }

    /// 2321 S100YNI3: 当期の報告セグメントが 2 以上。顧客表があっても公開内訳は 2 セグメント。
    @Test func code2321S100YNI3BuildsTwoSegmentsNotSingleSegmentDisclosed() async throws {
        try await expectTwoCurrentYearReportableSegments(docID: "S100YNI3")
    }

    /// 5125 S100UGFD: 当期コンテキストの専用タグがあり、当期の報告セグメント売上 member は 0。
    @Test func code5125S100UGFDStaysSingleSegmentFromCurrentYearTag() async throws {
        guard await Self.ensureAvailable("S100UGFD") else { return }
        let dir = Self.xbrlDir("S100UGFD")
        #expect(
            BreakdownExtractor.currentYearReportableOperatingSegmentSalesMemberCount(xbrlDir: dir)
                == 0)
        let current = try #require(
            BreakdownExtractor.dedicatedSingleSegmentDisclosureTexts(xbrlDir: dir).currentYear)
        #expect(!current.isEmpty)
        #expect(BreakdownExtractor.dedicatedSingleSegmentTagTrustedForOmission(xbrlDir: dir) == current)
        let extracted = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
        let gate = await noteContext().segmentsAfterNoteDecision(
            axis: .business, docID: "S100UGFD", extracted: extracted, xbrlDir: dir,
            consolidatedSales: nil, labelsByTag: [:])
        #expect(gate.extracted == nil)
        #expect(gate.outcome.omissionReason == breakdownNotApplicableSingleSegmentDisclosed)
    }

    /// 9853 S100LST1: 専用タグは Prior のみ。当期 member は 0 なので省略のまま。
    @Test func code9853S100LST1StaysSingleSegmentFromPriorTag() async throws {
        guard await Self.ensureAvailable("S100LST1") else { return }
        let dir = Self.xbrlDir("S100LST1")
        let texts = BreakdownExtractor.dedicatedSingleSegmentDisclosureTexts(xbrlDir: dir)
        #expect(texts.currentYear == nil)
        #expect(texts.any != nil)
        #expect(
            BreakdownExtractor.currentYearReportableOperatingSegmentSalesMemberCount(xbrlDir: dir)
                == 0)
        #expect(BreakdownExtractor.dedicatedSingleSegmentTagTrustedForOmission(xbrlDir: dir) == texts.any)
        let extracted = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
        let gate = await noteContext().segmentsAfterNoteDecision(
            axis: .business, docID: "S100LST1", extracted: extracted, xbrlDir: dir,
            consolidatedSales: nil, labelsByTag: [:])
        #expect(gate.extracted == nil)
        #expect(gate.outcome.omissionReason == breakdownNotApplicableSingleSegmentDisclosed)
    }

    /// 4167 S100OFB9: 製品・サービス別表は前期だけ。前期の表で単一セグメントの省略を止めない。
    @Test func code4167S100OFB9PriorOnlyProductTableStaysSingleSegment() async throws {
        // source: code=4167 fy_end=2022-03-31 doc_id=S100OFB9 page=85 field=product_service single_segment_disclosed
        guard await Self.ensureAvailable("S100OFB9") else { return }
        let dir = Self.xbrlDir("S100OFB9")
        let extracted = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
        #expect(extracted.tables.contains { BreakdownExtractor.isPriorOnlyProductOrServiceTable($0) })
        #expect(BreakdownExtractor.dedicatedSingleSegmentTagTrustedForOmission(xbrlDir: dir) != nil)
        let gate = await noteContext().segmentsAfterNoteDecision(
            axis: .business, docID: "S100OFB9", extracted: extracted, xbrlDir: dir,
            consolidatedSales: nil, labelsByTag: [:])
        #expect(gate.extracted == nil)
        #expect(gate.outcome.omissionReason == breakdownNotApplicableSingleSegmentDisclosed)
    }

    private func expectTwoCurrentYearReportableSegments(docID: String) async throws {
        guard await Self.ensureAvailable(docID) else { return }
        let dir = Self.xbrlDir(docID)
        let count = BreakdownExtractor.currentYearReportableOperatingSegmentSalesMemberCount(
            xbrlDir: dir)
        #expect(count >= 2)
        #expect(BreakdownExtractor.dedicatedSingleSegmentTagTrustedForOmission(xbrlDir: dir) == nil)

        let extracted = BreakdownExtractor.extractSegmentInfo(xbrlDir: dir)
        let sales = BreakdownFinancialsResolver.breakdownBusinessSalesDenominatorItem(
            xbrlDir: dir, tables: extracted.tables).value
        let gate = await noteContext().segmentsAfterNoteDecision(
            axis: .business, docID: docID, extracted: extracted, xbrlDir: dir,
            consolidatedSales: sales, labelsByTag: [:])
        let kept = try #require(gate.extracted)
        #expect(gate.outcome.omissionReason != breakdownNotApplicableSingleSegmentDisclosed)
    }
}
