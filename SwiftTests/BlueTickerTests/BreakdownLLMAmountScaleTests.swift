// SPEC_INVARIANT: LLM 内訳の金額単位は表ヘッダーを正とし、LLM 申告はフォールバック。
// 千円ヘッダー × LLM million_yen は ×1000（×1e6 で約 1e12 に膨らませない）。
// ヘッダーも申告も無いとき、円 / 千円 / 百万円のどれか1つだけが分母帯に入るならそれを使う。
// どれも帯に入らないときだけ倍率 1 の unresolved。

import Foundation
import Testing
@testable import BlueTickerCore

@Suite struct BreakdownLLMAmountScaleTests {

    @Test func foreignCaptionScalesOnlyWhenItFitsSales() {
        let usd = BreakdownLLMAmountScale.resolve(
            headerToken: "千米ドル", declaredUnit: "other", rawAmounts: [2_537_789, 4_581_232],
            consolidatedSales: 4_581_232_000)
        #expect(usd.multiplier == 1_000)
        #expect(usd.unresolved == false)
        // 円建ての会社の米ドル表は桁が合わないので採らない。
        let jpyFiler = BreakdownLLMAmountScale.resolve(
            headerToken: "千米ドル", declaredUnit: "other", rawAmounts: [2_537_789, 4_581_232],
            consolidatedSales: 687_000_000_000)
        #expect(jpyFiler.unresolved == true)
    }

    @Test func millionYenDisplayAmountsScaleToYen() {
        let sales = 493_677 * Financial.millionYen
        let scale = BreakdownLLMAmountScale.yenMultiplier(
            declaredUnit: "million_yen",
            rawAmounts: [370_225, 25_295, 43_062, 49_146, 5_949, 493_677],
            consolidatedSales: sales
        )
        #expect(scale.unresolved == false)
        #expect(scale.multiplier == Financial.millionYen)
        #expect(493_677 * scale.multiplier == sales)
    }

    @Test func millionYenDeclaredButYenScaleAmountsAreNotInflatedBy1e12() {
        let sales = 493_677 * Financial.millionYen
        let yenScaleAmounts = [370_225, 25_295, 43_062, 49_146, 5_949, 493_677]
            .map { $0 * Financial.millionYen }
        let scale = BreakdownLLMAmountScale.yenMultiplier(
            declaredUnit: "million_yen",
            rawAmounts: yenScaleAmounts,
            consolidatedSales: sales
        )
        #expect(scale.unresolved == false)
        #expect(scale.multiplier == 1)
        let denominator = 493_677 * Financial.millionYen * scale.multiplier
        #expect(denominator == sales)
        #expect(denominator / sales < 10)
        #expect(abs(log10(denominator / (493_677))) < 8)
    }

    @Test func yenUnitDoesNotMultiply() {
        let scale = BreakdownLLMAmountScale.yenMultiplier(
            declaredUnit: "yen",
            rawAmounts: [493_677_000_000],
            consolidatedSales: 493_677_000_000
        )
        #expect(scale.multiplier == 1)
        #expect(scale.unresolved == false)
    }

    @Test func unknownUnitIsUnresolved() {
        let scale = BreakdownLLMAmountScale.yenMultiplier(
            declaredUnit: "other",
            rawAmounts: [100],
            consolidatedSales: 50_000_000_000
        )
        #expect(scale.unresolved == true)
        #expect(scale.multiplier == 1)
    }

    /// 千円表の数値に百万円ヘッダーが付いても、分母が一意に千円なら ×1000（×1e6 しない）。
    @Test func millionYenHeaderOnThousandYenAmountsUsesThousandScale() {
        let sales = 38_720.538 * Financial.millionYen
        let raw = [31_033_122.0, 7_687_415.0, 38_720_538.0]
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "百万円",
            declaredUnit: "million_yen",
            rawAmounts: raw,
            consolidatedSales: sales
        )
        #expect(resolved.unresolved == false)
        #expect(resolved.multiplier == BreakdownLLMAmountScale.thousandYen)
        #expect(abs(38_720_538 * resolved.multiplier - sales) < 1)
    }

    /// ヘッダーも申告も無い千円表は、分母帯に千円だけ入るとき unresolved にしない。
    @Test func thousandYenInferredWhenNoHeaderOrDeclaredUnit() {
        let sales = 38_720.538 * Financial.millionYen
        let raw = [31_033_122.0, 7_687_415.0, 38_720_538.0]
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: nil,
            declaredUnit: "other",
            rawAmounts: raw,
            consolidatedSales: sales
        )
        #expect(resolved.unresolved == false)
        #expect(resolved.multiplier == BreakdownLLMAmountScale.thousandYen)
    }

    /// 332A / S100YKM2 型: 表は「単位：千円」、LLM は million_yen。ヘッダーが勝ち ×1000。
    @Test func senYenHeaderBeatsMillionYenLLM() {
        let sales = 5_120_400 * BreakdownLLMAmountScale.thousandYen
        let raw = [5_120_400.0, 1_234_000.0]
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "千円",
            declaredUnit: "million_yen",
            rawAmounts: raw,
            consolidatedSales: sales
        )
        #expect(resolved.unresolved == false)
        #expect(resolved.headerLlmMismatch == true)
        #expect(resolved.multiplier == BreakdownLLMAmountScale.thousandYen)
        #expect(5_120_400 * resolved.multiplier == sales)
        let legacy = BreakdownLLMAmountScale.legacyYenMultiplier(
            declaredUnit: "million_yen", rawAmounts: raw, consolidatedSales: sales)
        #expect(legacy.multiplier == Financial.millionYen)
        #expect(resolved.multiplier / legacy.multiplier == 0.001)
    }

    @Test func millionYenHeaderKeepsMillionScale() {
        let sales = 493_677 * Financial.millionYen
        let raw = [370_225.0, 493_677.0]
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "百万円",
            declaredUnit: "million_yen",
            rawAmounts: raw,
            consolidatedSales: sales
        )
        #expect(resolved.unresolved == false)
        #expect(resolved.headerLlmMismatch == false)
        #expect(resolved.multiplier == Financial.millionYen)
    }

    @Test func yenHeaderDoesNotMultiply() {
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "円",
            declaredUnit: "yen",
            rawAmounts: [5_120_400_000],
            consolidatedSales: 5_120_400_000
        )
        #expect(resolved.multiplier == 1)
        #expect(resolved.unresolved == false)
        #expect(resolved.headerLlmMismatch == false)
    }

    @Test func noHeaderFallsBackToLLMDeclaredUnit() {
        let sales = 493_677 * Financial.millionYen
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: nil,
            declaredUnit: "million_yen",
            rawAmounts: [370_225, 493_677],
            consolidatedSales: sales
        )
        #expect(resolved.headerToken == nil)
        #expect(resolved.unresolved == false)
        #expect(resolved.headerLlmMismatch == false)
        #expect(resolved.multiplier == Financial.millionYen)
    }

    /// ヘッダーは千円だが LLM が既に百万円へ換算して million_yen と申告したとき
    /// （7567 S100R2JY 等）。ヘッダー ×1000 を再適用すると 1000 倍小さい。分母一致する百万円を選ぶ。
    @Test func senYenHeaderButLLMAlreadyConvertedToMillionYenUsesMillionScale() {
        let sales = 5_120.0 * Financial.millionYen
        let raw = [4_000.0, 1_120.0, 5_120.0]
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "千円",
            declaredUnit: "million_yen",
            rawAmounts: raw,
            consolidatedSales: sales
        )
        #expect(resolved.unresolved == false)
        #expect(resolved.headerLlmMismatch == true)
        #expect(resolved.multiplier == Financial.millionYen)
        #expect(5_120 * resolved.multiplier == sales)
    }

    /// 分母が無い食い違いはヘッダー単位のまま（候補を推測しない）。
    @Test func mismatchWithoutDenominatorKeepsHeaderScale() {
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "千円",
            declaredUnit: "million_yen",
            rawAmounts: [4_000, 1_120, 5_120],
            consolidatedSales: nil
        )
        #expect(resolved.headerLlmMismatch == true)
        #expect(resolved.multiplier == BreakdownLLMAmountScale.thousandYen)
        #expect(resolved.unresolved == false)
    }

    /// ヘッダー・LLM・×1 のどれも分母比 0.90...1.10 に入らないときはヘッダー単位。
    @Test func mismatchWhenNoCandidateInBandKeepsHeaderScale() {
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "千円",
            declaredUnit: "million_yen",
            rawAmounts: [5_120],
            consolidatedSales: 50_000_000_000
        )
        #expect(resolved.headerLlmMismatch == true)
        #expect(resolved.multiplier == BreakdownLLMAmountScale.thousandYen)
        #expect(resolved.unresolved == false)
        let headerRatio = 5_120 * BreakdownLLMAmountScale.thousandYen / 50_000_000_000
        let llmRatio = 5_120 * Financial.millionYen / 50_000_000_000
        #expect(!BreakdownLLMAmountScale.denominatorRatioTolerance.contains(headerRatio))
        #expect(!BreakdownLLMAmountScale.denominatorRatioTolerance.contains(llmRatio))
    }

    @Test func senYenHeaderScalesEvenWhenLLMSaysOther() {
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "千円",
            declaredUnit: "other",
            rawAmounts: [5_120_400],
            consolidatedSales: 5_120_400_000
        )
        #expect(resolved.multiplier == BreakdownLLMAmountScale.thousandYen)
        #expect(resolved.unresolved == false)
        #expect(resolved.headerLlmMismatch == false)
    }

    @Test func senYenHeaderDoesNotRescaleAlreadyYenAmounts() {
        let sales = 5_120_400 * BreakdownLLMAmountScale.thousandYen
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "千円",
            declaredUnit: "yen",
            rawAmounts: [sales],
            consolidatedSales: sales
        )
        #expect(resolved.multiplier == 1)
        #expect(resolved.headerLlmMismatch == true)
        #expect(resolved.unresolved == false)
    }

    @Test func mismatchIsFlaggedWhenYenHeaderAndMillionYenLLMDisagree() {
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "円",
            declaredUnit: "million_yen",
            rawAmounts: [100],
            consolidatedSales: 100
        )
        #expect(resolved.multiplier == 1)
        #expect(resolved.headerLlmMismatch == true)
        #expect(resolved.unresolved == false)
    }

    @Test func unmappedHeaderUnitFailsClosed() {
        let resolved = BreakdownLLMAmountScale.resolve(
            headerToken: "百万ユーロ",
            declaredUnit: "million_yen",
            rawAmounts: [100],
            consolidatedSales: 100 * Financial.millionYen
        )
        #expect(resolved.unresolved == true)
        #expect(resolved.multiplier == 1)
        #expect(resolved.headerLlmMismatch == true)
    }

    @Test func headerUnitTokenPrefersCaptionThenMarkdown() {
        let table = BreakdownTable(
            heading: "収益認識関係",
            markdown: "| 区分 | 当期 |\n| MVNEサービス | 5,120,400 |\n",
            period: "当期",
            unitCaption: "千円"
        )
        #expect(BreakdownLLMAmountScale.headerUnitToken(from: table) == "千円")
        let fromMarkdown = BreakdownTable(
            heading: "収益認識関係",
            markdown: "（単位：百万円）\n| 区分 | 当期 |\n| 製品A | 10,000 |\n",
            period: "当期"
        )
        #expect(BreakdownLLMAmountScale.headerUnitToken(from: fromMarkdown) == "百万円")
    }

    @Test func scalingUsesSourceTableIndexCaption() {
        let tables = [
            BreakdownTable(
                heading: "前期", markdown: "| a | 1 |", period: "前期", unitCaption: "百万円"),
            BreakdownTable(
                heading: "当期", markdown: "| MVNEサービス | 5,120,400 |", period: "当期",
                unitCaption: "千円"),
        ]
        let resolved = BreakdownLLMAmountScale.scaling(
            declaredUnit: "million_yen",
            tables: tables,
            sourceTableIndex: 1,
            rawAmounts: [5_120_400],
            consolidatedSales: 5_120_400_000
        )
        #expect(resolved.headerToken == "千円")
        #expect(resolved.multiplier == BreakdownLLMAmountScale.thousandYen)
        #expect(resolved.headerLlmMismatch == true)
        #expect(resolved.headerBorrowed == false)
    }

    @Test func uniqueSiblingHeaderUnitFillsMissingSourceTable() {
        let tables = [
            BreakdownTable(
                heading: "契約資産", markdown: "| a | 1 |", period: "当期", unitCaption: "千円"),
            BreakdownTable(
                heading: "収益分解", markdown: "| MVNEサービス | 5,120,400 |", period: "当期"),
        ]
        let lookup = BreakdownLLMAmountScale.headerUnitLookup(tables: tables, sourceTableIndex: 1)
        #expect(lookup.token == "千円")
        #expect(lookup.borrowed == true)
        #expect(BreakdownLLMAmountScale.headerUnitToken(tables: tables, sourceTableIndex: 1) == "千円")
    }

    @Test func precedingCaptionOnSourceTableIsOwn() {
        let tables = [
            BreakdownTable(
                heading: "収益分解", markdown: "| MVNEサービス | 5,120,400 |", period: "当期",
                unitCaption: "千円", unitCaptionOrigin: .preceding),
        ]
        let lookup = BreakdownLLMAmountScale.headerUnitLookup(tables: tables, sourceTableIndex: 0)
        #expect(lookup.token == "千円")
        #expect(lookup.borrowed == false)
        let resolved = BreakdownLLMAmountScale.scaling(
            declaredUnit: "million_yen",
            tables: tables,
            sourceTableIndex: 0,
            rawAmounts: [5_120_400],
            consolidatedSales: 5_120_400_000
        )
        #expect(resolved.headerBorrowed == false)
        #expect(resolved.headerLlmMismatch == true)
        var needsReview = false
        var warnings: [String] = []
        BreakdownLLMAmountScale.applyPublicFlags(
            resolved, needsReview: &needsReview, warnings: &warnings)
        #expect(needsReview == false)
        #expect(warnings.contains(BreakdownLLMAmountScale.headerLlmMismatchWarning))
        #expect(
            isPubliclyServableBreakdown(
                source: breakdownSourceRevenueRecognitionLLM,
                needsReview: needsReview,
                warnings: warnings) == true)
    }

    @Test func ownTableMismatchDoesNotSetNeedsReview() {
        let tables = [
            BreakdownTable(
                heading: "当期", markdown: "| MVNEサービス | 5,120,400 |", period: "当期",
                unitCaption: "千円", unitCaptionOrigin: .table),
        ]
        let resolved = BreakdownLLMAmountScale.scaling(
            declaredUnit: "million_yen",
            tables: tables,
            sourceTableIndex: 0,
            rawAmounts: [5_120_400],
            consolidatedSales: 5_120_400_000
        )
        #expect(resolved.headerBorrowed == false)
        #expect(resolved.headerLlmMismatch == true)
        var needsReview = false
        var warnings: [String] = []
        BreakdownLLMAmountScale.applyPublicFlags(
            resolved, needsReview: &needsReview, warnings: &warnings)
        #expect(needsReview == false)
        #expect(warnings.contains(BreakdownLLMAmountScale.headerLlmMismatchWarning))
        #expect(
            isPubliclyServableBreakdown(
                source: breakdownSourceRevenueRecognitionLLM,
                needsReview: needsReview,
                warnings: warnings) == true)
    }

    @Test func mixedSiblingHeaderUnitsDoNotStealFirstTable() {
        let tables = [
            BreakdownTable(
                heading: "a", markdown: "| a | 1 |", period: "当期", unitCaption: "百万円"),
            BreakdownTable(
                heading: "b", markdown: "| b | 2 |", period: "当期", unitCaption: "千円"),
            BreakdownTable(
                heading: "c", markdown: "| c | 3 |", period: "当期"),
        ]
        #expect(BreakdownLLMAmountScale.headerUnitToken(tables: tables, sourceTableIndex: 2) == nil)
        let resolved = BreakdownLLMAmountScale.scaling(
            declaredUnit: "million_yen",
            tables: tables,
            sourceTableIndex: 2,
            rawAmounts: [100],
            consolidatedSales: 100 * Financial.millionYen
        )
        #expect(resolved.headerToken == nil)
        #expect(resolved.multiplier == Financial.millionYen)
        #expect(resolved.headerLlmMismatch == false)
    }
}
