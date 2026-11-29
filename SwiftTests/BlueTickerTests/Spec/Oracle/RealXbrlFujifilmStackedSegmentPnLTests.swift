// 富士フイルム積み上げセグメント損益（注記23 a）の実XBRL回帰。
//
// 実測（PublicDoc 本文 ixbrl / instance）:
// - S100W3XJ・S100YIBH とも米国基準（USGAAP TextBlock / RevenuesUSGAAP*）。IFRS ではない。
// - 両年とも同一の積み上げ順: 売上4行+売上高計 → 研究開発費4行+計 → その他費用4行+計
//   → 営業利益4行+計 → 全社費用等 → 連結営業利益。
// - OperatingSegmentsAxis の member 集合と Segment 系 fact localName 集合は両年で一致。
// - 差は会計基準ではなく行寄せ。S100YIBH はケミカル試薬の EL→HC 区分変更で比較年度も組替。

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct RealXbrlFujifilmStackedSegmentPnLTests {

    private static let xbrlRoot: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/blue-ticker/analysis_cache/external/edinet/xbrl")
    }()

    private static func xbrlDir(_ docID: String) -> URL {
        xbrlRoot.appendingPathComponent("\(docID)_xbrl")
    }

    private static func ensureAvailable(_ docID: String) async -> Bool {
        await SmokeCacheSupport.ensureCached([docID], cacheDir: xbrlRoot)
        guard FileManager.default.fileExists(atPath: xbrlDir(docID).path) else {
            TestVerboseLog.print("SKIP   \(docID): XBRL キャッシュなし")
            return false
        }
        return true
    }

    /// FY2025-03。格納済み profit は営業利益ブロック（HC 77,635 等）と一致する。
    // source: code=4901 fy_end=2025-03-31 doc_id=S100W3XJ page=0 field=segment.ヘルスケア.profit
    // reroute to segment axis, values unchanged, approved by BLT_Tester
    @Test func s100W3XJProfitIsSegmentOperatingProfitNotRD() async throws {
        guard await Self.ensureAvailable("S100W3XJ") else { return }

        let segments = BreakdownExtractor.extractReportableSegmentInfo(
            xbrlDir: Self.xbrlDir("S100W3XJ"))
        #expect(segments.method == "html_table")
        #expect(!segments.tables.isEmpty)

        let sales = 3_195_828 * Financial.millionYen
        let (snapshot, source, audit) = await SegmentBreakdownResolver.resolve(
            reportable: segments, consolidatedSales: sales
        )

        #expect(source == .stackedSegmentPnL)
        #expect(audit == nil)
        let snap = try #require(snapshot)
        let byLabel = Dictionary(
            uniqueKeysWithValues: snap.rows.filter { $0.rowKind == "segment" }.map {
                ($0.labelRaw, $0)
            })
        #expect(byLabel["ヘルスケア"]?.amount == 1_022_564 * Financial.millionYen)
        #expect(byLabel["ヘルスケア"]?.profit == 77_635 * Financial.millionYen)
        #expect(byLabel["エレクトロニクス"]?.amount == 432_797 * Financial.millionYen)
        #expect(byLabel["エレクトロニクス"]?.profit == 77_315 * Financial.millionYen)
        #expect(byLabel["ビジネスイノベーション"]?.amount == 1_198_494 * Financial.millionYen)
        #expect(byLabel["ビジネスイノベーション"]?.profit == 74_614 * Financial.millionYen)
        #expect(byLabel["イメージング"]?.amount == 541_973 * Financial.millionYen)
        #expect(byLabel["イメージング"]?.profit == 139_214 * Financial.millionYen)
        // 研究開発費ブロック（HC 60,698 等）ではないこと
        #expect(byLabel["ヘルスケア"]?.profit != 60_698 * Financial.millionYen)
        #expect(byLabel["エレクトロニクス"]?.profit != 25_760 * Financial.millionYen)
    }

    /// FY2026-03。誤寄せ時は研究開発費（HC 53,346 等）を segment profit に載せる。
    // source: code=4901 fy_end=2026-03-31 doc_id=S100YIBH page=0 field=segment.ヘルスケア.profit
    // reroute to segment axis, values unchanged, approved by BLT_Tester
    @Test func s100YIBHProfitIsSegmentOperatingProfitNotRD() async throws {
        guard await Self.ensureAvailable("S100YIBH") else { return }

        let dir = Self.xbrlDir("S100YIBH")
        let segments = BreakdownExtractor.extractReportableSegmentInfo(xbrlDir: dir)
        #expect(segments.method == "html_table")
        #expect(!segments.tables.isEmpty)

        let sales = 3_356_969 * Financial.millionYen
        let (snapshot, source, audit) = await SegmentBreakdownResolver.resolve(
            reportable: segments, consolidatedSales: sales
        )

        #expect(source == .stackedSegmentPnL)
        #expect(audit == nil)
        let snap = try #require(snapshot)
        #expect(snap.sourceKind == "stacked_segment_pnl")

        let byLabel = Dictionary(
            uniqueKeysWithValues: snap.rows.filter { $0.rowKind == "segment" }.map {
                ($0.labelRaw, $0)
            })
        // PDF セグメント営業利益（百万円）
        #expect(byLabel["ヘルスケア"]?.amount == 1_098_925 * Financial.millionYen)
        #expect(byLabel["ヘルスケア"]?.profit == 63_637 * Financial.millionYen)
        #expect(byLabel["エレクトロニクス"]?.amount == 456_157 * Financial.millionYen)
        #expect(byLabel["エレクトロニクス"]?.profit == 100_883 * Financial.millionYen)
        #expect(byLabel["ビジネスイノベーション"]?.amount == 1_174_800 * Financial.millionYen)
        #expect(byLabel["ビジネスイノベーション"]?.profit == 63_712 * Financial.millionYen)
        #expect(byLabel["イメージング"]?.amount == 627_087 * Financial.millionYen)
        #expect(byLabel["イメージング"]?.profit == 160_003 * Financial.millionYen)

        // 研究開発費ではないこと
        #expect(byLabel["ヘルスケア"]?.profit != 53_346 * Financial.millionYen)
        #expect(byLabel["エレクトロニクス"]?.profit != 28_209 * Financial.millionYen)
        #expect(byLabel["ビジネスイノベーション"]?.profit != 55_406 * Financial.millionYen)
        #expect(byLabel["イメージング"]?.profit != 13_366 * Financial.millionYen)

        // セグメント行の profit 合計は営業利益計（誤寄せ時の R&D 合計 150,327 ではない）
        let segmentProfitSum = byLabel.values.compactMap(\.profit).reduce(0, +)
        #expect(segmentProfitSum == 388_235 * Financial.millionYen)
        #expect(segmentProfitSum != 150_327 * Financial.millionYen)
    }

    // MARK: - 事業見出し型（売上と営業利益が別の表）

    private func assertSegmentHeadingBlocks(
        docID: String, expected: [(label: String, sales: Double, profit: Double)],
        total: (sales: Double, profit: Double)
    ) async throws {
        guard await Self.ensureAvailable(docID) else { return }

        let segments = BreakdownExtractor.extractReportableSegmentInfo(
            xbrlDir: Self.xbrlDir(docID))
        #expect(segments.method == "html_table")

        let sales = total.sales * Financial.millionYen
        let (snapshot, source, audit) = await SegmentBreakdownResolver.resolve(
            reportable: segments, consolidatedSales: sales
        )

        #expect(source == .stackedSegmentPnL)
        #expect(audit == nil)
        let snap = try #require(snapshot)
        #expect(snap.sourceKind == "stacked_segment_pnl")
        #expect(snap.needsReview == false)
        #expect(snap.warnings.isEmpty)
        #expect(snap.denominator == sales)

        let rows = snap.rows.filter { $0.rowKind == "segment" }
        #expect(rows.map(\.labelRaw) == expected.map(\.label))
        #expect(rows.map(\.amount) == expected.map { $0.sales * Financial.millionYen })
        #expect(rows.map(\.profit) == expected.map { $0.profit * Financial.millionYen })

        #expect(snap.rows.count == expected.count + 1)
        let subtotal = try #require(snap.rows.last)
        #expect(subtotal.rowKind == "subtotal")
        #expect(subtotal.labelRaw == "連結合計")
        #expect(subtotal.label == "売上高 計")
        #expect(subtotal.amount == sales)
        #expect(subtotal.profit == total.profit * Financial.millionYen)
    }

    // source: code=4901 fy_end=2021-03-31 doc_id=S100LV2D page=0 field=segment.イメージング_ソリューション.profit
    @Test func s100LV2DReadsSalesAndProfitFromSeparateTables() async throws {
        try await assertSegmentHeadingBlocks(
            docID: "S100LV2D",
            expected: [
                ("イメージング ソリューション", 285_236, 15_591),
                ("ヘルスケア＆マテリアルズ ソリューション", 1_052_593, 107_507),
                ("ドキュメント ソリューション", 854_690, 73_284),
            ],
            total: (2_192_519, 196_382))
    }

    // source: code=4901 fy_end=2022-03-31 doc_id=S100OLEH page=0 field=segment.ヘルスケア.profit
    @Test func s100OLEHReadsSalesAndProfitFromSeparateTables() async throws {
        try await assertSegmentHeadingBlocks(
            docID: "S100OLEH",
            expected: [
                ("ヘルスケア", 801_743, 100_536),
                ("マテリアルズ", 627_118, 68_386),
                ("ビジネスイノベーション", 763_549, 57_914),
                ("イメージング", 333_363, 36_977),
            ],
            total: (2_525_773, 263_813))
    }

    // source: code=4901 fy_end=2023-03-31 doc_id=S100R9YB page=0 field=segment.ヘルスケア.profit
    @Test func s100R9YBReadsSalesAndProfitFromSeparateTables() async throws {
        try await assertSegmentHeadingBlocks(
            docID: "S100R9YB",
            expected: [
                ("ヘルスケア", 917_945, 100_507),
                ("マテリアルズ", 692_723, 67_729),
                ("ビジネスイノベーション", 838_080, 69_491),
                ("イメージング", 410_293, 72_876),
            ],
            total: (2_859_041, 310_603))
    }

    // source: code=4901 fy_end=2024-03-31 doc_id=S100TWKF page=0 field=segment.ヘルスケア.profit
    @Test func s100TWKFReadsSalesAndProfitFromSeparateTables() async throws {
        try await assertSegmentHeadingBlocks(
            docID: "S100TWKF",
            expected: [
                ("ヘルスケア", 975_081, 97_378),
                ("マテリアルズ", 690_041, 42_897),
                ("ビジネスイノベーション", 826_136, 70_750),
                ("イメージング", 469_658, 101_947),
            ],
            total: (2_960_916, 312_972))
    }
}
