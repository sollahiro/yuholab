import Foundation
import Testing

@testable import BlueTickerCore

@Suite struct XbrlOverlayRegressionTests {
    private let holdingTag =
        "NumberOfSharesHeldDetailsOfSpecifiedInvestmentEquitySecuritiesHeldForPurposesOtherThanPureInvestmentReportingCompany"
    private let originalDocID = "S100W0S7"

    private func rowMembers(_ count: Int, value: Double = 1) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: (1...count).map {
            ("CurrentYearInstant_Row\($0)Member", value)
        })
    }

    /// 8316: 後の訂正が ~13 行で ~70 行表を置換しようとするとレイヤ全体を捨て、70 を残す。
    @Test func smfgShapeKeepsSeventyRowsWhenLaterCorrectionHasThirteen() throws {
        let original: [String: [String: Double]] = [holdingTag: rowMembers(13)]
        let wrzh: [String: [String: Double]] = [holdingTag: rowMembers(70)]
        let x7dx: [String: [String: Double]] = [holdingTag: rowMembers(13)]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: original,
            layers: [
                (correctionDocID: "S100WRZH", facts: wrzh),
                (correctionDocID: "S100X7DX", facts: x7dx),
            ],
            originalDocID: originalDocID)
        #expect(facts[holdingTag]?.filter({ isRowMemberContext($0.key) }).count == 70)
        #expect(skipped.contains { $0.kind == xbrlOverlayRegressionKindRowLoss })
        #expect(skipped.contains { $0.correctionDocID == "S100X7DX" })
        #expect(skipped.allSatisfy { $0.correctionDocID != "S100WRZH" })
        let loss = try #require(skipped.first { $0.kind == xbrlOverlayRegressionKindRowLoss })
        #expect(loss.beforeCount == 70)
        #expect(loss.afterCount == 13)
        #expect(loss.originalDocID == originalDocID)
    }

    /// 8316 WRZH: 明示的な設備投資スケール変更と 70 行表は採用。X7DX は row_loss でレイヤごと捨て、
    /// 付随 fact（NetSales）も載せない。
    @Test func smfgShapeAppliesCapexScaleChangeAndSeventyRowTable() throws {
        let capex = "CapitalExpendituresOverviewOfCapitalExpendituresEtc"
        let original: [String: [String: Double]] = [
            holdingTag: rowMembers(13),
            capex: ["CurrentYearDuration": 3_705_000_000],
        ]
        let wrzh: [String: [String: Double]] = [
            holdingTag: rowMembers(70),
            capex: ["CurrentYearDuration": 370_500_000_000],
        ]
        let x7dx: [String: [String: Double]] = [
            holdingTag: rowMembers(13),
            capex: ["CurrentYearDuration": 3_705_000_000],
            "NetSales": ["CurrentYearDuration": 99],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: original,
            layers: [
                (correctionDocID: "S100WRZH", facts: wrzh),
                (correctionDocID: "S100X7DX", facts: x7dx),
            ],
            originalDocID: originalDocID)
        #expect(facts[holdingTag]?.filter({ isRowMemberContext($0.key) }).count == 70)
        #expect(facts[capex]?["CurrentYearDuration"] == 370_500_000_000)
        #expect(facts["NetSales"]?["CurrentYearDuration"] == nil)
        #expect(skipped.contains { $0.kind == xbrlOverlayRegressionKindRowLoss })
        #expect(skipped.contains { $0.correctionDocID == "S100X7DX" })
        #expect(
            skipped.allSatisfy {
                $0.kind != xbrlOverlayRegressionKindScaleJump
            })
        #expect(skipped.allSatisfy { $0.correctionDocID != "S100WRZH" })
    }

    /// FY2023 / FY2024 型: 良い 130 が 1 枚だけのときは行拡充も明示スケール変更も採用する。
    @Test func fyStyleSingleGoodCorrectionAppliesFully() {
        let capex = "CapitalExpendituresOverviewOfCapitalExpendituresEtc"
        let original: [String: [String: Double]] = [
            holdingTag: rowMembers(13),
            capex: ["CurrentYearDuration": 3_705_000_000],
        ]
        let correction: [String: [String: Double]] = [
            holdingTag: rowMembers(70),
            capex: ["CurrentYearDuration": 370_500_000_000],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: original, layers: [(correctionDocID: "S100WRZH", facts: correction)],
            originalDocID: originalDocID)
        #expect(facts[holdingTag]?.filter({ isRowMemberContext($0.key) }).count == 70)
        #expect(facts[capex]?["CurrentYearDuration"] == 370_500_000_000)
        #expect(skipped.isEmpty)
    }

    @Test func smallRowLossStillApplies() {
        let before: [String: [String: Double]] = [holdingTag: rowMembers(10)]
        let after: [String: [String: Double]] = [holdingTag: rowMembers(8)]
        let found = xbrlOverlayRegressions(
            before: before, after: after, originalDocID: originalDocID, correctionDocID: "S100X7DX")
        #expect(found.isEmpty)
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: before, layers: [(correctionDocID: "S100X7DX", facts: after)],
            originalDocID: originalDocID)
        #expect(skipped.isEmpty)
        #expect(facts[holdingTag]?.count == 8)
    }

    @Test func scaleJumpExplicitReplacementIsApplied() {
        let before: [String: [String: Double]] = [
            "NetSales": ["CurrentYearDuration": 100],
        ]
        let after: [String: [String: Double]] = [
            "NetSales": ["CurrentYearDuration": 1_000],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: before, layers: [(correctionDocID: "S100X7DX", facts: after)],
            originalDocID: originalDocID)
        #expect(facts["NetSales"]?["CurrentYearDuration"] == 1_000)
        #expect(skipped.isEmpty)
    }

    /// 130 が明示した売上高がおよそ 1000 倍（単位誤り）ならレイヤ全体を捨てる。
    /// 10 倍の明示置換は `scaleJumpExplicitReplacementIsApplied` で採用する。
    @Test func scaleJumpRegressionSkipsWholeLayer() {
        let before: [String: [String: Double]] = [
            "NetSales": ["CurrentYearDuration": 100, "Prior1YearDuration": 90],
            "OperatingIncome": ["CurrentYearDuration": 20],
        ]
        let overlay: [String: [String: Double]] = [
            "NetSales": ["CurrentYearDuration": 100_000, "Prior1YearDuration": 90],
            "OperatingIncome": ["CurrentYearDuration": 21],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: before, layers: [(correctionDocID: "S100X7DX", facts: overlay)],
            originalDocID: originalDocID)
        #expect(facts["NetSales"]?["CurrentYearDuration"] == 100)
        #expect(facts["NetSales"]?["Prior1YearDuration"] == 90)
        #expect(facts["OperatingIncome"]?["CurrentYearDuration"] == 20)
        #expect(skipped.contains { $0.kind == xbrlOverlayRegressionKindScaleJump })
        #expect(skipped.contains { $0.tag == "NetSales" && $0.contextRef == "CurrentYearDuration" })
        #expect(skipped.contains { $0.correctionDocID == "S100X7DX" })
    }

    /// 千円を円と取り違えた 1/1000 も同じ単位誤り。
    @Test func scaleJumpFiledHeadlineThousandthSkipsWholeLayer() {
        let before: [String: [String: Double]] = [
            "ProfitLossAttributableToOwnersOfParent": ["CurrentYearDuration": 17_493_000_000],
            "TotalAssets": ["CurrentYearInstant": 250_000_000_000],
        ]
        let overlay: [String: [String: Double]] = [
            "ProfitLossAttributableToOwnersOfParent": ["CurrentYearDuration": 17_493_000],
            "TotalAssets": ["CurrentYearInstant": 250_000_000],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: before, layers: [(correctionDocID: "S100X7DX", facts: overlay)],
            originalDocID: originalDocID)
        #expect(facts["ProfitLossAttributableToOwnersOfParent"]?["CurrentYearDuration"] == 17_493_000_000)
        #expect(facts["TotalAssets"]?["CurrentYearInstant"] == 250_000_000_000)
        #expect(skipped.contains { $0.kind == xbrlOverlayRegressionKindScaleJump })
        #expect(skipped.contains { $0.tag == "ProfitLossAttributableToOwnersOfParent" })
        #expect(skipped.contains { $0.tag == "TotalAssets" })
    }

    /// 売上・純利益・総資産以外の明示 1000 倍は単位誤りガードの対象外（設備投資 100 倍などと同じ）。
    @Test func scaleJumpFiledNonHeadlineThousandXIsApplied() {
        let before: [String: [String: Double]] = [
            "OperatingIncome": ["CurrentYearDuration": 100],
        ]
        let overlay: [String: [String: Double]] = [
            "OperatingIncome": ["CurrentYearDuration": 100_000],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: before, layers: [(correctionDocID: "S100X7DX", facts: overlay)],
            originalDocID: originalDocID)
        #expect(facts["OperatingIncome"]?["CurrentYearDuration"] == 100_000)
        #expect(skipped.isEmpty)
    }

    /// 明示した梱包運賃のおよそ 10 倍訂正は採用する（S100YBL8 → S100YD52）。
    @Test func scaleJumpFiledPackingFreightTenXIsApplied() {
        let tag = "PackingAndTransportationExpensesSGA"
        let before: [String: [String: Double]] = [
            tag: ["CurrentYearDuration": 47_441_549_000],
            "NetSales": ["CurrentYearDuration": 100],
        ]
        let overlay: [String: [String: Double]] = [
            tag: ["CurrentYearDuration": 4_746_011_000],
            "NetSales": ["CurrentYearDuration": 100],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: before, layers: [(correctionDocID: "S100YD52", facts: overlay)],
            originalDocID: "S100YBL8")
        #expect(facts[tag]?["CurrentYearDuration"] == 4_746_011_000)
        #expect(facts["NetSales"]?["CurrentYearDuration"] == 100)
        #expect(skipped.isEmpty)
    }

    @Test func headlineTotalTagSetCoversSalesProfitAssets() {
        #expect(isXbrlOverlayHeadlineTotalTag("NetSales"))
        #expect(isXbrlOverlayHeadlineTotalTag("RevenueIFRS"))
        #expect(isXbrlOverlayHeadlineTotalTag("ProfitLossAttributableToOwnersOfParent"))
        #expect(isXbrlOverlayHeadlineTotalTag("TotalAssets"))
        #expect(!isXbrlOverlayHeadlineTotalTag("PackingAndTransportationExpensesSGA"))
        #expect(!isXbrlOverlayHeadlineTotalTag("OperatingIncome"))
        #expect(!isXbrlOverlayHeadlineTotalTag("ShippingBusinessRevenueWAT"))
    }

    /// 130 が明示した OCI（32→776）と SS 変動行（65→809）がおよそ 10 倍動いても、
    /// 未変更の sibling context があるだけではレイヤを捨てない。親会社株主帰属当期純利益の
    /// 訂正が載り、売上・営業利益・経常利益は overlay に無いので原本のまま。
    @Test func explicitLayerScaleChangeAppliesDespiteUnchangedSiblingContexts() {
        let million = 1_000_000.0
        let oci = "ValuationDifferenceOnAvailableForSaleSecuritiesNetOfTaxOCI"
        let ssChange = "TotalChangesOfItemsDuringThePeriod"
        let ssOther = "NetChangesOfItemsOtherThanShareholdersEquity"
        let ociMember = "CurrentYearDuration_ValuationDifferenceOnAvailableForSaleSecuritiesMember"
        let fxMember = "CurrentYearDuration_ForeignCurrencyTranslationAdjustmentMember"
        let profit = "ProfitLossAttributableToOwnersOfParent"
        let original: [String: [String: Double]] = [
            oci: [
                "CurrentYearDuration": 32 * million,
                "Prior1YearDuration": -5_145 * million,
            ],
            ssChange: [
                ociMember: 65 * million,
                fxMember: 1_339 * million,
            ],
            ssOther: [
                ociMember: 65 * million,
                fxMember: 1_339 * million,
            ],
            profit: ["CurrentYearDuration": 18_237 * million],
            "NetSales": ["CurrentYearDuration": 269_862 * million],
            "OperatingIncome": ["CurrentYearDuration": 23_818 * million],
            "OrdinaryIncome": ["CurrentYearDuration": 24_853 * million],
        ]
        let overlay: [String: [String: Double]] = [
            oci: [
                "CurrentYearDuration": 776 * million,
                "Prior1YearDuration": -5_145 * million,
            ],
            ssChange: [
                ociMember: 809 * million,
                fxMember: 1_339 * million,
            ],
            ssOther: [
                ociMember: 809 * million,
                fxMember: 1_339 * million,
            ],
            profit: ["CurrentYearDuration": 17_493 * million],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: original,
            layers: [(correctionDocID: "S100YVHV", facts: overlay)],
            originalDocID: "S100YLI5")
        #expect(facts[oci]?["CurrentYearDuration"] == 776 * million)
        #expect(facts[ssChange]?[ociMember] == 809 * million)
        #expect(facts[ssOther]?[ociMember] == 809 * million)
        #expect(facts[profit]?["CurrentYearDuration"] == 17_493 * million)
        #expect(facts["NetSales"]?["CurrentYearDuration"] == 269_862 * million)
        #expect(facts["OperatingIncome"]?["CurrentYearDuration"] == 23_818 * million)
        #expect(facts["OrdinaryIncome"]?["CurrentYearDuration"] == 24_853 * million)
        #expect(skipped.isEmpty)
    }

    /// overlay に無い context の値がおよそ 10 倍動いたときだけ `scale_jump`。
    @Test func scaleJumpOnFactNotFiledByLayerIsRegression() {
        let before: [String: [String: Double]] = [
            "NetSales": ["CurrentYearDuration": 100, "Prior1YearDuration": 90],
            "OperatingIncome": ["CurrentYearDuration": 20],
        ]
        let after: [String: [String: Double]] = [
            "NetSales": ["CurrentYearDuration": 1_000, "Prior1YearDuration": 90],
            "OperatingIncome": ["CurrentYearDuration": 21],
        ]
        let overlay: [String: [String: Double]] = [
            "NetSales": ["Prior1YearDuration": 90],
            "OperatingIncome": ["CurrentYearDuration": 21],
        ]
        let found = xbrlOverlayRegressions(
            before: before, after: after, originalDocID: originalDocID,
            correctionDocID: "S100X7DX", overlay: overlay)
        #expect(found.contains { $0.kind == xbrlOverlayRegressionKindScaleJump })
        #expect(found.contains { $0.tag == "NetSales" && $0.contextRef == "CurrentYearDuration" })
        #expect(found.contains { $0.correctionDocID == "S100X7DX" })
    }

    @Test func brokenReconcileSkipsWholeLayer() {
        let stem = "CurrentYearInstant"
        let before: [String: [String: Double]] = [
            holdingTag: [
                stem: 60,
                "\(stem)_Row1Member": 10,
                "\(stem)_Row2Member": 20,
                "\(stem)_Row3Member": 30,
            ],
            "NetSales": ["CurrentYearDuration": 100],
        ]
        let after: [String: [String: Double]] = [
            holdingTag: [
                stem: 60,
                "\(stem)_Row1Member": 10,
                "\(stem)_Row2Member": 20,
                "\(stem)_Row3Member": 40,
            ],
            "NetSales": ["CurrentYearDuration": 105],
        ]
        let (facts, skipped) = applyGuardedXbrlOverlays(
            base: before, layers: [(correctionDocID: "S100X7DX", facts: after)],
            originalDocID: originalDocID)
        #expect(facts[holdingTag]?["\(stem)_Row3Member"] == 30)
        #expect(facts["NetSales"]?["CurrentYearDuration"] == 100)
        #expect(skipped.contains { $0.kind == xbrlOverlayRegressionKindReconcile })
    }

    @Test func recordingOverlayRegressionsMarksNoteNeedsReview() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("blt-overlay-reg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let regression = XbrlOverlayRegression(
            originalDocID: originalDocID, correctionDocID: "S100X7DX",
            kind: xbrlOverlayRegressionKindRowLoss, tag: holdingTag, beforeCount: 70,
            afterCount: 13)
        writeOverlayRegressions([regression], originalDocID: originalDocID, to: dir)
        let stamped = statementNoteByRecordingOverlayRegressions(
            .resolved(
                payload: StatementNotePayload(
                    items: [
                        StatementLineItem(
                            tag: holdingTag, label: "A", value: 1, unit: "shares", order: 0)
                    ],
                    needsReview: false),
                source: statementNoteSourceXbrlFacts, contentHash: "h"),
            xbrlDir: dir)
        guard case .resolved(let payload, _, _) = stamped else {
            Issue.record("expected resolved note")
            return
        }
        #expect(payload.needsReview)
        #expect(hasOverlayRegressionWarning(payload.warnings))
        #expect(payload.items?.count == 1)
        #expect(
            !isPubliclyServableStatementNote(
                needsReview: payload.needsReview, warnings: payload.warnings))
        let parsed = try #require(parseXbrlOverlayRegressionWarning(payload.warnings[0]))
        #expect(parsed.kind == xbrlOverlayRegressionKindRowLoss)
        #expect(parsed.correctionDocID == "S100X7DX")
        #expect(parsed.originalDocID == originalDocID)
        #expect(parsed.tag == holdingTag)
        #expect(parsed.before == "70")
        #expect(parsed.after == "13")
        #expect(
            xbrlOverlayRegressionLogMessage(
                code: "8316", fy: "2025-03-31", originalDocID: originalDocID,
                correctionDocID: "S100X7DX", reason: parsed.kind)
                .contains("code=8316"))
        let unrelated = statementNoteByRecordingOverlayRegressions(
            .resolved(
                payload: StatementNotePayload(value: 12.3, unit: "yen_per_share"),
                source: statementNoteSourceXbrlFacts, contentHash: "eps"),
            xbrlDir: dir)
        guard case .resolved(let other, _, _) = unrelated else {
            Issue.record("expected resolved unrelated note")
            return
        }
        #expect(!other.needsReview)
        #expect(!hasOverlayRegressionWarning(other.warnings))
    }

    @Test func recordingOverlayRegressionsHidesXbrlFactsBreakdown() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("blt-overlay-reg-bd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        writeOverlayRegressions(
            [
                XbrlOverlayRegression(
                    originalDocID: originalDocID, correctionDocID: "S100WRZH",
                    kind: xbrlOverlayRegressionKindScaleJump,
                    tag: "CapitalExpendituresOverviewOfCapitalExpendituresEtc",
                    contextRef: "CurrentYearDuration", beforeValue: 3_705_000_000,
                    afterValue: 370_500_000_000)
            ], originalDocID: originalDocID, to: dir)
        let stamped = breakdownByRecordingOverlayRegressions(
            .resolved(
                payload: BreakdownSnapshotPayload(
                    axis: breakdownAxisCapex, denominator: 0,
                    denominatorTag: "", rows: [], sourceKind: breakdownSourceXbrlFacts,
                    needsReview: false, warnings: [], flowMetric: nil,
                    flow: nil,
                    capitalExpendituresOverview: CapexMetricTotalsPayload(
                        denominator: 1,
                        denominatorTag: "CapitalExpendituresOverviewOfCapitalExpendituresEtc")),
                source: breakdownSourceXbrlFacts, contentHash: "h", audit: nil),
            xbrlDir: dir)
        guard case .resolved(let payload, let source, _, _) = stamped else {
            Issue.record("expected resolved breakdown")
            return
        }
        #expect(payload.needsReview)
        #expect(source == breakdownSourceXbrlFacts)
        #expect(
            !isPubliclyServableBreakdown(
                source: source, needsReview: payload.needsReview, warnings: payload.warnings))
        let unrelated = breakdownByRecordingOverlayRegressions(
            .resolved(
                payload: BreakdownSnapshotPayload(
                    axis: breakdownAxisProductService, denominator: 1, denominatorTag: "sales",
                    rows: [], sourceKind: breakdownSourceXbrlFacts, needsReview: false,
                    warnings: []),
                source: breakdownSourceXbrlFacts, contentHash: "h", audit: nil),
            xbrlDir: dir)
        guard case .resolved(let other, _, _, _) = unrelated else {
            Issue.record("expected resolved unrelated breakdown")
            return
        }
        #expect(!other.needsReview)
        #expect(!hasOverlayRegressionWarning(other.warnings))
    }

    /// 実パッケージ: 120 + 130。明示 OCI / SS のスケール変更があっても 130 を採用し、
    /// 親会社株主帰属当期純利益 17,493 百万円を載せる。
    @Test func originalPlusAmendmentAppliesExplicitNetProfitCorrection() async throws {
        let original = "S100YLI5"
        let amendment = "S100YVHV"
        await SmokeCacheSupport.ensureCached([original, amendment])
        for docID in [original, amendment] {
            guard StatementNotesOracleSupport.smokeCacheAvailable(docID) else { return }
        }
        let merged = try #require(
            await resolveAnnualXbrlDirectory(
                originalDocID: original,
                correctionDocIDs: [amendment],
                download: { StatementNotesOracleSupport.smokeXbrlDir($0) }))
        #expect(
            overlayDirectoryEntries(in: merged).compactMap(\.correctionDocID) == [amendment])
        let facts = XBRLUtils.collectAllNumericFacts(in: merged, nilAsZero: false)
        #expect(
            facts["ProfitLossAttributableToOwnersOfParent"]?["CurrentYearDuration"]?.value
                == 17_493_000_000)
        #expect(facts["NetSales"]?["CurrentYearDuration"]?.value == 269_862_000_000)
        #expect(facts["OperatingIncome"]?["CurrentYearDuration"]?.value == 23_818_000_000)
        #expect(facts["OrdinaryIncome"]?["CurrentYearDuration"]?.value == 24_853_000_000)
        #expect(readOverlayRegressions(in: merged).isEmpty)
    }

    /// 8316 FY2025 実パッケージ: 120 + WRZH + X7DX。X7DX はレイヤごと捨て、WRZH の
    /// 設備投資 370,500 百万円を残し、needs_review と X7DX の warning を付ける。
    @Test func smfgRealPackagesSkipX7DXKeepCapex() async throws {
        let original = "S100W0S7"
        let wrzh = "S100WRZH"
        let x7dx = "S100X7DX"
        await SmokeCacheSupport.ensureCached([original, wrzh, x7dx])
        for docID in [original, wrzh, x7dx] {
            guard StatementNotesOracleSupport.smokeCacheAvailable(docID) else { return }
        }
        let merged = try #require(
            await resolveAnnualXbrlDirectory(
                originalDocID: original,
                correctionDocIDs: [x7dx, wrzh],
                download: { StatementNotesOracleSupport.smokeXbrlDir($0) }))
        #expect(
            overlayDirectoryEntries(in: merged).compactMap(\.correctionDocID) == [wrzh])
        let capexFacts = XBRLUtils.collectAllNumericFacts(in: merged, nilAsZero: false)
        #expect(
            capexFacts["CapitalExpendituresOverviewOfCapitalExpendituresEtc"]?[
                "CurrentYearDuration"
            ]?.value == 370_500_000_000)
    }
}

/// capex 軸の回帰判定は、capex が実際に読むタグとの完全一致だけにする。
/// 4751 S100UXZA: 営業CFの `DecreaseIncreaseInAccountsReceivableTradeAndContractAssetsOpeCF` が
/// 部分一致("Assets")で capex を要確認にしていた。
@Suite struct CapexOverlayRegressionTagMatchTests {
    private func regression(_ tag: String) -> XbrlOverlayRegression {
        XbrlOverlayRegression(
            originalDocID: "S100UXZA", correctionDocID: "S100VRC4",
            kind: xbrlOverlayRegressionKindScaleJump, tag: tag)
    }

    private let capexPayload = BreakdownSnapshotPayload(
        axis: breakdownAxisCapex, denominator: 0, denominatorTag: "CapitalExpendituresIFRS",
        rows: [], sourceKind: breakdownSourceXbrlFacts, needsReview: false, warnings: [])

    @Test func unrelatedOperatingCashFlowTagDoesNotAffectCapex() {
        let tag = "DecreaseIncreaseInAccountsReceivableTradeAndContractAssetsOpeCF"
        #expect(!overlayRegressionAffectsBreakdown(regression(tag), payload: capexPayload))
    }

    @Test func tagsCapexReadsStillAffectCapex() {
        for tag in Xbrl.segmentCapitalExpenditureTags
            + Xbrl.segmentNoncurrentAssetAdditionTags + Xbrl.capexOverviewTags
        {
            #expect(overlayRegressionAffectsBreakdown(regression(tag), payload: capexPayload), "\(tag)")
        }
    }
}
