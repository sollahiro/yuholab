// 実 EDINET XBRL（analysis_cache）での売上総利益 golden。
//
// イオンフィナンシャルサービス 8570 / S100QTUM（23/02 有報）:
// 本表は 営業収益 − 営業費用 = 営業利益 で売上総利益行が無い。役務タグ
// （FeesAndCommissionsOIBNK）だけでは銀行の連結業務粗利益に落ちてはいけない。
// 期待値は原本 CurrentYearDuration / Prior1YearDuration の円単位:
//   営業収益 451,767 / 470,657 百万円
//   営業費用 392,907 / 411,804 百万円
//   販管費   342,034 / 347,766 百万円
//   構成粗利 = 営業収益 − 営業費用 + 販管費 → 400,894 / 406,619 百万円
//
// イオン 8267 / S100Y5VH（26/02 有報）:
// 売上総利益（売上高 − 売上原価）2,649,178 と営業総利益（営業収益合計 − 営業原価合計）
// 3,910,376 が両方ある。販管費 3,639,916 は営業総利益から落ち、営業利益 270,459。
// Waterfall 事業利益 = GP − 販管費 なので GP は営業総利益。事業利益＝営業利益。
//
// NTT 9432 / S100YCP3（26/03 有報）:
// 本表は営業収益 / 営業費用 / 営業利益。売上総利益行も GrossProfit タグも無い。
// 営業収益を GP にコピーして粗利率 100% にしてはいけない。
//
// エアトリ 6191 / S100V0TI（24/09 有報）:
// 提出者拡張 InsuranceRevenueIFRS が前期（69 百万円）だけ値を持ち当期は nil。保険扱いにせず、
// 売上総利益 15,530 百万円・営業利益 2,368 百万円を取る。
//
// `BLT_EDINET_API_KEY` があれば不足キャッシュを取得し、無ければ SKIP。

import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct RealXbrlGrossProfitExtractorTests {
    private static let xbrlRoot: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/blue-ticker/analysis_cache/external/edinet/xbrl")
    }()

    /// エアトリ 6191 / S100V0TI（24/09 有報）:
// 提出者拡張 InsuranceRevenueIFRS が前期（69 百万円）だけ値を持ち当期は nil。保険扱いにせず、
// 売上総利益 15,530 百万円・営業利益 2,368 百万円を取る。
//
// `BLT_EDINET_API_KEY` があれば不足キャッシュを取得し、それでも無ければ SKIP する。
    /// 展開途中ディレクトリに `.extract_complete` を書かない。`ensureCached` は
    /// マーカー無しなら再取得し、壊れたキャッシュを信頼しない。
    private static func ensureAvailable(_ docID: String) async -> URL? {
        await SmokeCacheSupport.ensureCached([docID], cacheDir: xbrlRoot)
        let dir = xbrlRoot.appendingPathComponent("\(docID)_xbrl")
        guard FileManager.default.fileExists(atPath: dir.path) else {
            print("SKIP   \(docID): XBRL キャッシュなし（BLT_EDINET_API_KEY 未設定または取得失敗）")
            return nil
        }
        return dir
    }

    @Test func airtripS100V0TIPriorOnlyInsuranceRevenueKeepsProfits() async throws {
        // source: code=6191 fy_end=2024-09-30 doc_id=S100V0TI page=60 field=gross_profit,operating_profit,sga
        guard let dir = await Self.ensureAvailable("S100V0TI") else { return }

        let values = try #require(StatementFinancialsResolver.resolve(xbrlDir: dir))
        #expect(values.grossProfit == 15_530_000_000)
        #expect(values.operatingProfit == 2_368_000_000)
        #expect(values.sga == 12_000_000_000)
    }

    @Test func aeonFinancialServiceS100QTUMConstructsGrossProfitFromOpexPlusSga() async throws {
        guard let dir = await Self.ensureAvailable("S100QTUM") else { return }

        let (fs, std) = XBRLTestSupport.durationFieldSet(in: dir)
        let result = GrossProfitExtractor.extract(
            fieldSet: fs, accountingStandard: std, xbrlDir: dir)

        #expect(result.method == "operating_revenue_minus_opex_plus_sga")
        #expect(result.grossProfitLabel == "販管費控除前営業利益")
        #expect(result.grossProfit == 400_894_000_000)
        #expect(result.grossProfitPrior == 406_619_000_000)

        let values = try #require(StatementFinancialsResolver.resolve(xbrlDir: dir))
        #expect(values.grossProfit == 400_894_000_000)
        #expect(values.grossProfitLabel == "販管費控除前営業利益")
        #expect(values.operatingProfit == 58_859_000_000)
        #expect(values.sga == 342_034_000_000)
        #expect(values.sales == 451_767_000_000)
    }

    @Test func aeonS100Y5VHUsesOperatingGrossProfitSoBusinessProfitEqualsOP() async throws {
        guard let dir = await Self.ensureAvailable("S100Y5VH") else { return }

        let (fs, std) = XBRLTestSupport.durationFieldSet(in: dir)
        let result = GrossProfitExtractor.extract(
            fieldSet: fs, accountingStandard: std, xbrlDir: dir)

        #expect(result.method == "operating_gross_profit")
        #expect(result.grossProfitLabel == "営業総利益")
        #expect(result.grossProfit == 3_910_376_000_000)

        let values = try #require(StatementFinancialsResolver.resolve(xbrlDir: dir))
        #expect(values.grossProfit == 3_910_376_000_000)
        #expect(values.grossProfitLabel == "営業総利益")
        #expect(values.operatingProfit == 270_459_000_000)
        #expect(values.sga == 3_639_916_000_000)
        let gp = try #require(values.grossProfit)
        let sga = try #require(values.sga)
        let op = try #require(values.operatingProfit)
        #expect(abs((gp - sga) - op) < 2_000_000)
    }

    @Test func nttS100YCP3LeavesGrossProfitNilWhenUndisclosed() async throws {
        // NTT 26/03。本表は営業収益 / 営業費用 / 営業利益。売上総利益行も GrossProfit タグも無い。
        // 営業収益を GP にコピーして粗利率 100% にしてはいけない。
        guard let dir = await Self.ensureAvailable("S100YCP3") else { return }

        let (fs, std) = XBRLTestSupport.durationFieldSet(in: dir)
        let result = GrossProfitExtractor.extract(
            fieldSet: fs, accountingStandard: std, xbrlDir: dir)

        #expect(std == "IFRS")
        #expect(result.method == "not_found")
        #expect(result.grossProfit == nil)
        #expect(result.grossProfitPrior == nil)

        let values = try #require(StatementFinancialsResolver.resolve(xbrlDir: dir))
        #expect(values.sales == 14_409_121_000_000)
        #expect(values.operatingProfit == 1_706_221_000_000)
        #expect(values.grossProfit == nil)
    }
}
