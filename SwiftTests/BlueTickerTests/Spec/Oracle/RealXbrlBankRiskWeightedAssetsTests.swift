// 実 EDINET XBRL での銀行 RWA（MD&A 自己資本比率表）golden。
// 期待値の一次資料は各有報の「リスク・アセットの額」（連結。連結なしは単体）。2026-03 期。
// `BLT_EDINET_API_KEY` または R2 があれば不足キャッシュを取得し、無ければ SKIP。
// CI の unit-tests はこのファイルを golden-filter で skip する。

import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct RealXbrlBankRiskWeightedAssetsTests {
    private static let xbrlRoot: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/blue-ticker/analysis_cache/external/edinet/xbrl")
    }()

    struct Case: Sendable {
        let name: String
        let docID: String
        let rwaYen: Double
    }

    private static let oku = 100_000_000.0
    private static let million = 1_000_000.0

    static let cases: [Case] = [
        // source: code=8306 fy_end=2026-03-31 doc_id=S100YJQO page=0 field=bank.risk_weighted_assets
        .init(name: "三菱UFJ（国際統一基準・見出しに「連結」なし）", docID: "S100YJQO", rwaYen: 1_202_817 * oku),
        // source: code=8316 fy_end=2026-03-31 doc_id=S100YERK page=0 field=bank.risk_weighted_assets
        .init(name: "三井住友FG（国際統一基準・前期と当期の2列）", docID: "S100YERK", rwaYen: 1_010_782 * oku),
        // source: code=8411 fy_end=2026-03-31 doc_id=S100YF8Y page=90 field=bank.risk_weighted_assets
        .init(name: "みずほFG（丸数字の項目番号・右端が比較・内訳の信用RWA）", docID: "S100YF8Y", rwaYen: 809_253 * oku),
        // source: code=8331 fy_end=2026-03-31 doc_id=S100YDSE page=0 field=bank.risk_weighted_assets
        .init(name: "千葉銀行（国際統一基準・億円）", docID: "S100YDSE", rwaYen: 77_808 * oku),
        // source: code=7167 fy_end=2026-03-31 doc_id=S100YAVM page=0 field=bank.risk_weighted_assets
        .init(name: "めぶきFG（国内基準・億円）", docID: "S100YAVM", rwaYen: 70_889 * oku),
        // source: code=7182 fy_end=2026-03-31 doc_id=S100Y9G1 page=0 field=bank.risk_weighted_assets
        .init(name: "ゆうちょ銀行（国内基準・「リスク・アセット等の額」）", docID: "S100Y9G1", rwaYen: 640_728 * oku),
        // source: code=5838 fy_end=2026-03-31 doc_id=S100YGME page=0 field=bank.risk_weighted_assets
        .init(name: "楽天銀行（国内基準・百万円）", docID: "S100YGME", rwaYen: 3_503_366 * million),
        // source: code=8381 fy_end=2026-03-31 doc_id=S100YBU8 page=0 field=bank.risk_weighted_assets
        .init(name: "8381（単位は行の中・右端が増減）", docID: "S100YBU8", rwaYen: 3_192_816 * million),
        // source: code=8308 fy_end=2026-03-31 doc_id=S100YDP3 page=0 field=bank.risk_weighted_assets
        .init(name: "りそな（国内基準でも総所要は8%）", docID: "S100YDP3", rwaYen: 187_569 * oku),
        // source: code=7186 fy_end=2026-03-31 doc_id=S100YA32 page=0 field=bank.risk_weighted_assets
        .init(name: "7186（項目番号にピリオド無し・2列）", docID: "S100YA32", rwaYen: 89_908 * oku),
        // source: code=8559 fy_end=2026-03-31 doc_id=S100YF85 page=0 field=bank.risk_weighted_assets
        .init(name: "豊和銀行（国内基準・連結なし・2列）", docID: "S100YF85", rwaYen: 3_446 * oku),
    ]

    @Test(arguments: cases)
    func consolidatedRiskWeightedAssets(_ bank: Case) async throws {
        await SmokeCacheSupport.ensureCached([bank.docID], cacheDir: Self.xbrlRoot)
        let dir = Self.xbrlRoot.appendingPathComponent("\(bank.docID)_xbrl")
        guard FileManager.default.fileExists(atPath: dir.path) else {
            print("SKIP   \(bank.docID): XBRL キャッシュなし（BLT_EDINET_API_KEY 未設定または取得失敗）")
            return
        }
        #expect(BankRiskWeightedAssets.resolve(xbrlDir: dir) == bank.rwaYen)
    }
}
