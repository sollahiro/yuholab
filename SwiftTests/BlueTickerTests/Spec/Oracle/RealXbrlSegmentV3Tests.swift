// segment-v3 の実 XBRL 回帰。トヨタ S100Y8NY は設備投資セルと資産セルの生円。
// 丸め幅の差額は差額行に出さない。キャッシュが無いときは SKIP。

import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct RealXbrlSegmentV3Tests {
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
            TestVerboseLog.print("SKIP   \(docID): XBRL キャッシュなし（BLT_EDINET_API_KEY 未設定または取得失敗）")
            return false
        }
        return true
    }

    private static func payload(from snapshot: BreakdownSnapshot) -> BreakdownSnapshotPayload {
        BreakdownSnapshotPayload(
            axis: snapshot.axis, denominator: snapshot.denominator,
            denominatorTag: snapshot.denominatorTag,
            rows: snapshot.rows.map {
                var row = BreakdownRowPayload(
                    labelRaw: $0.labelRaw, label: $0.label ?? $0.labelRaw, amount: $0.amount,
                    profit: $0.profit, rowKind: $0.rowKind, segmentBasis: $0.segmentBasis,
                    disclosureBasis: $0.disclosureBasis)
                if let profit = $0.profit {
                    row.profitCell = BreakdownMetricCellPayload(
                        value: profit, basis: snapshot.sourceKind, source: "profit",
                        decimals: $0.decimals)
                }
                return row
            },
            sourceKind: snapshot.sourceKind, needsReview: snapshot.needsReview,
            warnings: snapshot.warnings)
    }

    private static func assemble(_ docID: String) -> BreakdownSnapshotPayload? {
        let dir = xbrlDir(docID)
        let reportable = BreakdownExtractor.extractReportableSegmentInfo(xbrlDir: dir)
        let labels = XBRLUtils.breakdownMemberLabels(in: dir)
        let memberParents = XBRLUtils.operatingSegmentMemberParents(in: dir)
        guard let normalized = BreakdownNormalizer.normalize(
            reportable, consolidatedSales: nil, labelsByTag: labels, reportableSegmentAxis: true)
        else { return nil }
        let segment = BreakdownNormalizer.publishingAsSegment(normalized)
        let facts = reportable.facts
        let capitalExpenditures = BreakdownNormalizer.normalizeCapitalExpenditures(
            facts: facts, labelsByTag: labels, memberParents: memberParents)
        let noncurrent = BreakdownNormalizer.normalizeNoncurrentAssetAdditions(
            facts: facts, labelsByTag: labels, memberParents: memberParents)
        let overview = BreakdownNormalizer.normalizeCapitalExpendituresOverview(
            facts: facts, labelsByTag: labels, memberParents: memberParents)
        let externalResolution = SegmentExternalSales.resolve(
            facts: facts,
            consolidatedSales: BreakdownFinancialsResolver.financialsCanonicalSales(xbrlDir: dir),
            labelsByTag: labels, memberParents: memberParents)
        let external = externalResolution?.snapshot
        var memberPrefixes: [String: String] = [:]
        for fact in facts {
            guard let member = XBRLUtils.primaryBreakdownMember(fact.dimensions),
                let prefix = fact.memberPrefix
            else { continue }
            if memberPrefixes[member] == nil { memberPrefixes[member] = prefix }
        }
        let edinetCode = XBRLUtils.extractTextblockHtml(
            in: dir, textblockTag: Xbrl.edinetCodeDEITag)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return SegmentV3.assemble(
            segment: payload(from: segment),
            capitalExpenditures: capitalExpenditures, noncurrentAssetAdditions: noncurrent,
            overview: overview, overviewTotal: nil,
            external: external, externalSalesBasis: externalResolution?.salesBasis,
            edinetCode: edinetCode, memberPrefixes: memberPrefixes,
            labelsByTag: labels)
    }

    private static func externalSales(
        _ payload: BreakdownSnapshotPayload, member: String
    ) -> Double? {
        payload.rows.first { $0.labelRaw == member }?.externalSales?.value
    }

    /// デジタルグリッド: セグメント表に「外部顧客への売上高」と、その他の収益を含む「計」がある。
    /// 連結売上高 7,113,916千円に一致するのは計なので、external_sales は計を採る。
    // source: code=350A fy_end=2026-07-31 doc_id=S100ZAEK page=108 field=segment.external_sales
    @Test func digitalGridUsesSegmentTotalIncludingOtherRevenue() async throws {
        guard await Self.ensureAvailable("S100ZAEK") else { return }
        let assembled = try #require(Self.assemble("S100ZAEK"))
        #expect(assembled.salesBasis == segmentSalesBasisExternalIncludingOtherRevenue)
        #expect(
            Self.externalSales(assembled, member: "PowerPFBusinessReportableSegmentMember")
                == 5_884_409_000)
        #expect(
            Self.externalSales(assembled, member: "REPFBusinessReportableSegmentMember")
                == 711_496_000)
        #expect(
            Self.externalSales(assembled, member: "OtherReportableSegmentsMember") == 518_010_000)
        #expect(Self.externalSales(assembled, member: Xbrl.entityTotalMemberName) == 7_113_916_000)
        #expect(assembled.rows.contains { $0.rowKind == breakdownRowKindDifference } == false
            || assembled.rows.first { $0.rowKind == breakdownRowKindDifference }?.externalSales == nil)
    }

    /// インテグラル（IFRS）: セグメント表は「投資収益総額」+「顧客との契約から生じる収益」= 合計。
    /// 連結の収益 13,655百万円に一致するのは合計なので、external_sales は合計を採る。
    // source: code=5842 fy_end=2025-12-31 doc_id=S100XOZ3 page=122 field=segment.external_sales
    @Test func integralUsesSegmentTotalIncludingInvestmentIncome() async throws {
        guard await Self.ensureAvailable("S100XOZ3") else { return }
        let assembled = try #require(Self.assemble("S100XOZ3"))
        #expect(assembled.salesBasis == segmentSalesBasisExternalIncludingOtherRevenue)
        #expect(
            Self.externalSales(assembled, member: "PEInvestmentBusinessReportableSegmentMember")
                == 13_335_000_000)
        #expect(
            Self.externalSales(
                assembled, member: "RealEstateInvestmentBusinessReportableSegmentMember")
                == 258_000_000)
        #expect(
            Self.externalSales(
                assembled,
                member:
                    "OperatingSegmentsNotIncludedInReportableSegmentsAndOtherRevenueGeneratingBusinessActivitiesMember"
            ) == 62_000_000)
        #expect(Self.externalSales(assembled, member: Xbrl.entityTotalMemberName) == 13_655_000_000)
    }

    /// 3909: 情報通信関連事業（1,379,904 / △10,495 千円）は報告セグメント。リユース関連事業
    /// 1,358,553 とその他の事業 21,350 はその売上の分解の列で、利益は「−」（注4）。
    /// 子の和が親に一致しても、子の利益が無いので親ではなく子を合計から外し、利益 0 を出さない。
    // source: code=3909 fy_end=2026-03-31 doc_id=S100YMC0 page=79 field=segment.profit
    @Test func telecomSegmentKeepsItsRevenueDecompositionOutOfTotal() async throws {
        guard await Self.ensureAvailable("S100YMC0") else { return }
        let assembled = try #require(Self.assemble("S100YMC0"))
        let dump = assembled.rows.map {
            "\($0.labelRaw) kind=\($0.rowKind) sales=\($0.externalSales?.value ?? $0.amount) profit=\($0.profit.map { String(format: "%.0f", $0) } ?? "nil")"
        }.joined(separator: "\n")
        func row(_ member: String) -> BreakdownRowPayload? {
            assembled.rows.first { $0.labelRaw == member }
        }
        let telecom = row("TelecommunicationsReportableSegmentMember")
        #expect(telecom?.rowKind == "segment", "\(dump)")
        #expect(telecom?.profit == -10_495_000, "\(dump)")
        for member in ["ReuseMobileRelatedBusinessReportableSegmentMember", "OtherBusinessReportableSegmentMember"] {
            #expect(row(member)?.rowKind != "segment", "\(member)\n\(dump)")
            #expect(row(member)?.profit == nil, "\(member)\n\(dump)")
        }
        let segmentProfits = assembled.rows.filter { $0.rowKind == "segment" }.map { $0.profit }
        #expect(!segmentProfits.contains(0), "\(dump)")
        let difference = assembled.rows.first { $0.rowKind == breakdownRowKindDifference }
        #expect(difference?.profit == nil, "\(dump)")
    }

    /// トヨタ: 自動車の設備投資は tagged 円。丸め幅の差額は差額行に出さない。
    // source: code=7203 fy_end=2026-03-31 doc_id=S100Y8NY page=146 field=segment.capital_expenditures
    @Test func toyotaKeepsRawYenAndOmitsRoundingDifference() async throws {
        guard await Self.ensureAvailable("S100Y8NY") else { return }
        let assembled = try #require(Self.assemble("S100Y8NY"))
        let automotive = try #require(
            assembled.rows.first { $0.labelRaw == "AutomotiveReportableSegmentMember" })
        #expect(automotive.capitalExpenditures?.value == 2_453_641_000_000)
        // source: code=7203 fy_end=2026-03-31 doc_id=S100Y8NY page=146 field=segment_assets（期待値を削除。2026-12 にセグメント資産を廃止したため。設備投資の期待値は不変）
        #expect(automotive.segmentKey?.contains(":ext:AutomotiveReportableSegmentMember") == true
            || automotive.segmentKey?.contains(":std:AutomotiveReportableSegmentMember") == true)
        #expect(automotive.externalSales?.decimals != nil || automotive.capitalExpenditures?.decimals != nil)
        #expect(assembled.salesBasis == segmentSalesBasisExternal)
        if let difference = assembled.rows.first(where: { $0.rowKind == breakdownRowKindDifference }) {
            for (key, cell) in [
                (segmentCellExternalSales, difference.externalSales),
                (segmentCellCapitalExpenditures, difference.capitalExpenditures),
            ] {
                guard let cell else { continue }
                let additive = assembled.rows
                    .filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
                    .compactMap { row -> (Double, Int?)? in
                        switch key {
                        case segmentCellExternalSales:
                            return row.externalSales.map { ($0.value, $0.decimals) }
                        case segmentCellCapitalExpenditures:
                            return row.capitalExpenditures.map { ($0.value, $0.decimals) }
                        default:
                            return nil
                        }
                    }
                #expect(
                    isSegmentRoundingGap(
                        gap: cell.value, decimals: cell.decimals ?? additive.compactMap(\.1).min(),
                        summedRowCount: additive.count) == false)
                _ = key
            }
        }
        if let gaps = assembled.roundingGaps {
            for (key, gap) in gaps {
                let additive = assembled.rows
                    .filter { $0.rowKind == "segment" || $0.rowKind == "reconciling" }
                    .compactMap { row -> (Double, Int?)? in
                        switch key {
                        case segmentCellExternalSales:
                            return row.externalSales.map { ($0.value, $0.decimals) }
                        case segmentCellCapitalExpenditures:
                            return row.capitalExpenditures.map { ($0.value, $0.decimals) }
                        default:
                            return nil
                        }
                    }
                #expect(
                    isSegmentRoundingGap(
                        gap: gap, decimals: additive.compactMap(\.1).min(),
                        summedRowCount: max(additive.count, 1)))
            }
        }
        let json = assembled.jsonObject()
        #expect(json["amount"] == nil)
        let rows = try #require(json["rows"] as? [[String: Any]])
        #expect(rows.first?["amount"] == nil)
        let autoJSON = try #require(
            rows.first { $0["label_raw"] as? String == "AutomotiveReportableSegmentMember" })
        let ce = try #require(autoJSON[segmentCellCapitalExpenditures] as? [String: Any])
        #expect((ce["value"] as? NSNumber)?.int64Value == 2_453_641_000_000)
    }

    /// 銀行（sales_basis=bank）: セグメント表の業務粗利益を external_sales のセルに載せる。
    /// りそな S100YDP3 は 法人部門（CorporateBanking）が本社勘定ではなく報告セグメント。
    // source: code=8308 fy_end=2026-03-31 doc_id=S100YDP3 page=223 field=segment.external_sales
    @Test func resonaShowsSegmentGrossOperatingProfit() async throws {
        guard await Self.ensureAvailable("S100YDP3") else { return }
        let assembled = try #require(Self.assemble("S100YDP3"))
        #expect(assembled.salesBasis == segmentSalesBasisBank)
        #expect(Self.externalSales(assembled, member: "ConsumerBankingReportableSegmentMember") == 410_576_000_000)
        #expect(Self.externalSales(assembled, member: "CorporateBankingReportableSegmentMember") == 485_453_000_000)
        #expect(Self.externalSales(assembled, member: "MarketTradingReportableSegmentMember") == -82_804_000_000)
        #expect(
            assembled.rows.first { $0.labelRaw == "CorporateBankingReportableSegmentMember" }?.rowKind
                == "segment")
    }

    /// 三菱UFJ S100YJQO: 8 事業本部の業務粗利益の和は合計 5,991,251 百万円と 3 百万円のずれ（丸め）。
    // source: code=8306 fy_end=2026-03-31 doc_id=S100YJQO page=290 field=segment.external_sales
    @Test func mufgShowsSegmentNetRevenueAndKeepsRoundingOffDifferenceRow() async throws {
        guard await Self.ensureAvailable("S100YJQO") else { return }
        let assembled = try #require(Self.assemble("S100YJQO"))
        #expect(assembled.salesBasis == segmentSalesBasisBank)
        #expect(
            Self.externalSales(
                assembled, member: "JapaneseCorporateAndInvestmentBankingBusinessGroupMember")
                == 1_125_924_000_000)
        #expect(
            Self.externalSales(assembled, member: "GlobalMarketsBusinessGroupMember")
                == 306_905_000_000)
        #expect(assembled.rows.contains { $0.rowKind == breakdownRowKindDifference } == false)
    }

    /// 三井住友FG S100YERK: 本社管理等はマイナスの調整行。報告セグメント計 4,844,693 百万円。
    // source: code=8316 fy_end=2026-03-31 doc_id=S100YERK page=253 field=segment.external_sales
    @Test func smfgShowsConsolidatedGrossProfitByBusinessUnit() async throws {
        guard await Self.ensureAvailable("S100YERK") else { return }
        let assembled = try #require(Self.assemble("S100YERK"))
        #expect(assembled.salesBasis == segmentSalesBasisBank)
        #expect(
            Self.externalSales(assembled, member: "RetailBusinessUnitReportableSegmentMember")
                == 1_555_600_000_000)
        #expect(
            Self.externalSales(assembled, member: "HeadOfficeAccountsEtcReportableSegmentMember")
                == -213_007_000_000)
    }
}
