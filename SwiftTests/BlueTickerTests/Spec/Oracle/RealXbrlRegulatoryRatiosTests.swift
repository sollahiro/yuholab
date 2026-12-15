// 実 EDINET XBRL での自己資本比率（主要な経営指標等の推移の当期）と銀行の規制比率（MD&A の表）golden。
// 期待値の一次資料は各有報の「自己資本比率」（経営指標等）と「連結普通株式等Tier1比率」「連結自己資本比率（国内基準）」。2026-03 期。
// `BLT_EDINET_API_KEY` または R2 があれば不足キャッシュを取得し、無ければ SKIP。
// CI の unit-tests はこのファイルを golden-filter で skip する。

import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct RealXbrlRegulatoryRatiosTests {
    private static let xbrlRoot: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/blue-ticker/analysis_cache/external/edinet/xbrl")
    }()

    struct EquityCase: Sendable {
        let name: String
        let docID: String
        let percent: Double
    }

    struct BankCase: Sendable {
        let name: String
        let docID: String
        let cet1: Double?
        let domestic: Double?
    }

    static let equityCases: [EquityCase] = [
        // source: code=7203 fy_end=2026-03-31 doc_id=S100Y8NY page=0 field=equity_ratio
        .init(name: "トヨタ（IFRS。`EquityToAssetRatioIFRS…` は 1 株当たり純資産なので使わない）", docID: "S100Y8NY", percent: 37.8),
        // source: code=4502 fy_end=2026-03-31 doc_id=S100YB5L page=0 field=equity_ratio
        .init(name: "武田薬品（IFRS）", docID: "S100YB5L", percent: 47.9),
        // source: code=6758 fy_end=2026-03-31 doc_id=S100YE2C page=0 field=equity_ratio
        .init(name: "ソニーG（IFRS。金融子会社の分離で前期から大きく動く）", docID: "S100YE2C", percent: 51.8),
        // source: code=8306 fy_end=2026-03-31 doc_id=S100YJQO page=0 field=equity_ratio
        .init(name: "三菱UFJ（銀行は純資産ベース。規制比率ではない）", docID: "S100YJQO", percent: 5.15),
        // source: code=7167 fy_end=2026-03-31 doc_id=S100YAVM page=0 field=equity_ratio
        .init(name: "めぶきFG（連結。単体は 87.61%）", docID: "S100YAVM", percent: 5.08),
    ]

    static let bankCases: [BankCase] = [
        // source: code=8306 fy_end=2026-03-31 doc_id=S100YJQO page=0 field=bank.cet1_ratio
        .init(name: "三菱UFJ（1 列）", docID: "S100YJQO", cet1: 12.47, domestic: nil),
        // source: code=8316 fy_end=2026-03-31 doc_id=S100YERK page=0 field=bank.cet1_ratio
        .init(name: "三井住友FG（前期・当期の 2 列）", docID: "S100YERK", cet1: 12.41, domestic: nil),
        // source: code=8411 fy_end=2026-03-31 doc_id=S100YF8Y page=90 field=bank.cet1_ratio
        .init(name: "みずほFG（丸数字・％が別セル・右端が比較）", docID: "S100YF8Y", cet1: 13.16, domestic: nil),
        // source: code=8331 fy_end=2026-03-31 doc_id=S100YDSE page=0 field=bank.cet1_ratio
        .init(name: "千葉銀行（全角のＴｉｅｒ）", docID: "S100YDSE", cet1: 15.02, domestic: nil),
        // source: code=7186 fy_end=2026-03-31 doc_id=S100YA32 page=0 field=bank.cet1_ratio
        .init(name: "7186（項目番号にピリオド無し・2 列）", docID: "S100YA32", cet1: 14.42, domestic: nil),
        // source: code=7167 fy_end=2026-03-31 doc_id=S100YAVM page=0 field=bank.domestic_capital_ratio
        .init(name: "めぶきFG（国内基準）", docID: "S100YAVM", cet1: nil, domestic: 12.30),
        // source: code=5838 fy_end=2026-03-31 doc_id=S100YGME page=0 field=bank.domestic_capital_ratio
        .init(name: "楽天銀行（国内基準・連結が先）", docID: "S100YGME", cet1: nil, domestic: 10.74),
        // source: code=8381 fy_end=2026-03-31 doc_id=S100YBU8 page=0 field=bank.domestic_capital_ratio
        .init(name: "8381（単位の列・右端が増減）", docID: "S100YBU8", cet1: nil, domestic: 11.85),
        // source: code=8308 fy_end=2026-03-31 doc_id=S100YDP3 page=0 field=bank.domestic_capital_ratio
        .init(name: "りそな（国内基準）", docID: "S100YDP3", cet1: nil, domestic: 12.54),
        // source: code=8559 fy_end=2026-03-31 doc_id=S100YF85 page=0 field=bank.domestic_capital_ratio
        .init(name: "豊和銀行（連結なし・2 列）", docID: "S100YF85", cet1: nil, domestic: 8.36),
    ]

    private func directory(_ docID: String) async -> URL? {
        await SmokeCacheSupport.ensureCached([docID], cacheDir: Self.xbrlRoot)
        let dir = Self.xbrlRoot.appendingPathComponent("\(docID)_xbrl")
        guard FileManager.default.fileExists(atPath: dir.path) else {
            print("SKIP   \(docID): XBRL キャッシュなし（BLT_EDINET_API_KEY 未設定または取得失敗）")
            return nil
        }
        return dir
    }

    @Test(arguments: equityCases)
    func equityRatio(_ item: EquityCase) async throws {
        guard let dir = await directory(item.docID) else { return }
        #expect(EquityRatioResolver.resolve(xbrlDir: dir) == item.percent)
    }

    @Test(arguments: bankCases)
    func bankRegulatoryRatios(_ bank: BankCase) async throws {
        guard let dir = await directory(bank.docID) else { return }
        let capital = BankRiskWeightedAssets.capital(xbrlDir: dir)
        #expect(capital?.cet1Ratio == bank.cet1)
        #expect(capital?.domesticCapitalRatio == bank.domestic)
    }
}
