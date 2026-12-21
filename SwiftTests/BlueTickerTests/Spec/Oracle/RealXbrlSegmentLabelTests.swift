// 実 EDINET XBRL キャッシュ（analysis_cache）での内訳回帰（SPEC_ORACLE の L1 実行器）。
// 対象企業は各 @Test にハードコード。共有モックは RealXbrlBreakdownSupport.swift。
// 成功時 SKIP ログは BLT_TEST_VERBOSE=1 のときだけ（TestVerboseLog）。

import Testing
import Foundation
@testable import BlueTickerCore

@Suite struct RealXbrlSegmentLabelTests {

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

    /// product_service 軸（`normalizeSalesBasis` 経路）でも同じラベル解決が効くこと。
    /// メンバー名は事業年度で変わりうるため固定文字列にせず、
    /// 「少なくとも1行は生member名と異なる日本語ラベルに解決される」ことだけを検証する。
    @Test func kyoceraBusinessAxisResolvesJapaneseLabels() async throws {
        guard await Self.ensureAvailable("S100TSIJ") else { return }
        let xbrlDir = Self.xbrlDir("S100TSIJ")
        let segments = BreakdownExtractor.extractSegmentInfo(xbrlDir: xbrlDir)
        #expect(segments.method == "xbrl_facts")
        let labelsByTag = XBRLUtils.loadLabelsByTag(in: xbrlDir)

        let snapshot = try #require(
            BreakdownNormalizer.normalize(
                segments, consolidatedSales: 1_069_763_000_000, labelsByTag: labelsByTag))
        #expect(snapshot.axis == breakdownAxisProductService)
        #expect(snapshot.rows.contains { $0.label != nil && $0.label != $0.labelRaw })
    }
}
