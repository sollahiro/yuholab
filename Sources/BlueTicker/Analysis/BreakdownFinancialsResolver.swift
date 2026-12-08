// financials 組立が読む値の解決（employees / rd / capex / interest_bearing_debt）。rd は breakdown 軸ではなく RDExtractor。
// ingest 順に依存せず、同一 XBRL パスで breakdown が分母に使う値を直接解決する（#10b）。
// PL の研究開発行や statement マスクは使わない。

import Foundation

enum BreakdownFinancialsResolver {
    struct CanonicalValue {
        let value: Double?
        let tag: String?
    }

    struct InterestBearingDebtCanonicalValue {
        let total: Double?
        let priorTotal: Double?
        let method: String
        let accountingStandard: String
        let warnings: [String]
        /// 銀行業（`Xbrl.isBankFiling`: statement BS に `Xbrl.bankMarkerTag`＝預金がある、または EDINET 提出者業種が銀行業。
        /// bank components へ回す判定と同じ）。
        /// 公開キーではない。派生指標（net_cash / net_de / roic 等）を null にするためだけに使う。
        var isBank: Bool = false
    }

    /// geography 軸と Summary の売上分母。正本は statement PL の連結売上（`StatementFinancialsResolver`）。
    /// 三菱商事等の本表 `Revenue2IFRS`「収益」も含む。product_service 軸は
    /// `breakdownBusinessSalesDenominatorItem`（収益認識表なら顧客契約）。
    static func financialsCanonicalSales(xbrlDir: URL) -> Double? {
        StatementFinancialsResolver.resolve(xbrlDir: xbrlDir)?.sales
    }

    /// product_service 軸の分母と由来タグ。収益認識へ swap した表は顧客契約連結（`llm_table_subtotal`）。
    /// 三菱商事: セグメント表が顧客契約ベース。PL「収益」はその他源泉込みで Summary とは分母が違う。
    /// 報告セグメント表のままなら Summary sales（`income_statement.sales`）。無ければ顧客契約、
    /// さらに無ければ未マスク FieldSet の売上相当タグ。偽の `income_statement.sales` は出さない。
    /// `tables` を渡すと `extractSegmentInfo` の再走査を避ける（ingest 経路）。
    static func breakdownBusinessSalesDenominatorItem(
        xbrlDir: URL, tables: [BreakdownTable]? = nil
    ) -> CanonicalValue {
        let sales = financialsCanonicalSales(xbrlDir: xbrlDir)
        let rrTables = tables ?? BreakdownExtractor.extractSegmentInfo(xbrlDir: xbrlDir).tables
        if rrTables.contains(where: {
            $0.heading == BreakdownExtractor.revenueRecognitionHeading
        }), let yen = BreakdownExtractor.customerContractConsolidatedYen(tables: rrTables), yen != 0
        {
            return CanonicalValue(value: yen, tag: "llm_table_subtotal")
        }
        if let sales, sales != 0 {
            return CanonicalValue(value: sales, tag: "income_statement.sales")
        }
        if let yen = BreakdownExtractor.customerContractConsolidatedYen(tables: rrTables) {
            return CanonicalValue(value: yen, tag: "llm_table_subtotal")
        }
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let salesItem = resolveNetSales(fieldSetFromDuration(allTags))
        guard let unmasked = salesItem.current, unmasked != 0 else {
            return CanonicalValue(value: nil, tag: nil)
        }
        return CanonicalValue(value: unmasked, tag: salesItem.tag)
    }

    /// financials の `employees`。正本は breakdown `employees` 軸の分母。
    static func financialsCanonicalEmployees(xbrlDir: URL) -> Double? {
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let instantFS = fieldSetFromInstant(allTags)
        return EmployeesExtractor.extract(fieldSet: instantFS, tagElements: allTags).current
    }

    /// financials の `rd`。breakdown 軸（2026-11 廃止）とは別の `RDExtractor` の値。
    static func financialsCanonicalRd(xbrlDir: URL) -> Double? {
        financialsCanonicalRdItem(xbrlDir: xbrlDir).value
    }

    /// financials の `rd` 分母と、その由来タグを返す。
    /// 活動タグの全社合計が無く販管費タグに落ち、研究開発活動の本文総額が
    /// 製造費用込みの注記と一致するときは、その注記を分母にする。
    /// 活動・販管費・費用タグの無 dimension 全社合計が無く、member 付きの活動タグの当期値が
    /// 製造費用込みの注記と一致するときもその注記を使う。
    static func financialsCanonicalRdItem(xbrlDir: URL) -> CanonicalValue {
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let fieldSet = fieldSetFromDuration(allTags)
        let result = RDExtractor.extract(
            fieldSet: fieldSet,
            accountingStandard: detectAccountingStandard(allTags)
        )
        let noteTag = Xbrl.rdExpenseIncludedInGaAndManufacturingCostTag
        if let text = ResearchAndDevelopmentProseTotalDecision.activityPlainText(in: xbrlDir),
            ResearchAndDevelopmentProseTotalDecision.confirmsManufacturingNote(
                extractedTag: result.tag, extractedYen: result.current,
                noteYen: fieldSet[noteTag]?.current, plainText: text)
        {
            return CanonicalValue(value: fieldSet[noteTag]?.current, tag: noteTag)
        }
        if result.current == nil, let note = fieldSet[noteTag]?.current, note > 0,
            activityMemberFactConfirms(note, allTags: allTags)
        {
            return CanonicalValue(value: note, tag: noteTag)
        }
        if let activity = result.current, let tag = result.tag,
            Xbrl.rdExpenseCommonTags.contains(tag),
            let exact = exactSgaRd(fieldSet: fieldSet, matchingRoundedActivity: activity)
        {
            return exact
        }
        return CanonicalValue(value: result.current, tag: result.tag)
    }

    /// 活動タグが百万円に丸めた値（環境管理センター 19,000,000 ↔ 19,470,000）、または百万円の値を
    /// 千円スケールで付けた誤り（ユビテック 17,000 ↔ 17,723,000）のとき、連結損益計算書の
    /// 販管費の研究開発費タグ（千円開示の正確値）を使う。百万円へ丸めて一致しなければ替えない
    /// （製造費用込みの活動タグが販管費より大きい書類は対象外）。
    private static func exactSgaRd(
        fieldSet: FieldSet, matchingRoundedActivity activity: Double
    ) -> CanonicalValue? {
        let million = 1_000_000.0
        for tag in Xbrl.rdExpenseJGAAPTags {
            guard let sga = fieldSet[tag]?.current, sga > 0, sga != activity else { continue }
            // 切り捨て・四捨五入のどちらの百万円表記でも、差は1百万円未満。
            func sameMillion(_ yen: Double) -> Bool {
                yen > 0 && yen.truncatingRemainder(dividingBy: million) == 0
                    && abs(yen - sga) < million
            }
            if sameMillion(activity) || sameMillion(activity * 1_000) {
                return CanonicalValue(value: sga, tag: tag)
            }
        }
        return nil
    }

    /// 活動タグの当期 fact が member 付き（報告セグメント・報告セグメント計）だけにあり、
    /// その金額が製造費用込みの注記の連結合計と一致するか。一致すれば注記は全社合計と確かめられる。
    private static func activityMemberFactConfirms(_ note: Double, allTags: XbrlTagElements) -> Bool {
        Xbrl.rdExpenseCommonTags.contains { tag in
            (allTags[tag] ?? [:]).contains { ctx, value in
                ContextHelpers.isConsolidatedDurationMember(ctx) && abs(value - note) < 1
            }
        }
    }

    /// financials の `interest_bearing_debt`。正本は breakdown `interest_bearing_debt` 軸の合計。
    /// 軸が needs_review / 解決不能のときは公開 JSON キーを増やさず旧 Extractor 値へ戻し、
    /// canonical value の method/warnings に印を残す（会社が null へ退行しないため）。
    static func financialsCanonicalInterestBearingDebt(
        xbrlDir: URL, edinetIndustry: String? = nil
    ) async -> InterestBearingDebtCanonicalValue {
        let inputs = InterestBearingDebtBreakdown.inputs(xbrlDir: xbrlDir, edinetIndustry: edinetIndustry)
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let accountingStandard = detectAccountingStandard(allTags)
        let resolution = await InterestBearingDebtBreakdown.resolve(inputs: inputs, decider: nil)
        return canonicalInterestBearingDebt(
            resolution: resolution,
            inputs: inputs,
            accountingStandard: accountingStandard,
            legacy: { IBDExtractor.extractCanonical(xbrlDir: xbrlDir) })
    }

    /// `financialsCanonicalInterestBearingDebt` の純粋な写像部分（unit test 用）。
    static func canonicalInterestBearingDebt(
        resolution: IBDResolution,
        inputs: IBDInputs,
        accountingStandard: String,
        legacy: () -> IBDResult
    ) -> InterestBearingDebtCanonicalValue {
        var value = canonicalInterestBearingDebtValue(
            resolution: resolution, inputs: inputs, accountingStandard: accountingStandard,
            legacy: legacy)
        value.isBank = inputs.isBank
        return value
    }

    private static func canonicalInterestBearingDebtValue(
        resolution: IBDResolution,
        inputs: IBDInputs,
        accountingStandard: String,
        legacy: () -> IBDResult
    ) -> InterestBearingDebtCanonicalValue {
        func legacyFallback(reason: String, extra: [String] = []) -> InterestBearingDebtCanonicalValue {
            let result = legacy()
            let warning = (["legacy_ibd_extractor_fallback", "reason=\(reason)"] + extra)
            return InterestBearingDebtCanonicalValue(
                total: result.total,
                priorTotal: result.priorTotal,
                method: "legacy_ibd_extractor_fallback",
                accountingStandard: result.accountingStandard,
                warnings: warning)
        }
        switch resolution {
        case .resolved(let payload, let audit):
            // 警告が「網羅性の分母を作れない」だけで、債務行がすべて BS 本表由来なら採用する。
            // 旧 Extractor は US-GAAP の「短期借入債務 / 長期借入債務」を拾えず 0 になる（オリックス 8591）。
            let balanceSheetOnly = !payload.rows.isEmpty
                && payload.warnings == [breakdownWarningIBDCoverageUnavailable]
                && payload.rows.filter { $0.rowKind != "subtotal" }
                    .allSatisfy { $0.debtSource == ibdRowSourceBalanceSheet }
                // リース負債だけの内訳は借入金・社債の取りこぼしを疑う（小松 6301・オムロン 6645）。
                && payload.rows.contains {
                    $0.rowKind != "subtotal" && !$0.label.contains("リース")
                }
            guard !payload.needsReview || balanceSheetOnly else {
                let unclassified = audit.sentences.filter { $0.hasPrefix("unclassified ") }
                return legacyFallback(reason: "needs_review", extra: payload.warnings + unclassified)
            }
            guard let total = payload.rows.last(where: { $0.rowKind == "subtotal" && $0.label == "合計" }) else {
                return legacyFallback(reason: "missing_total_row")
            }
            let bank = payload.rows.contains { $0.debtSource == ibdRowSourceFinancialsBankComponents }
            return InterestBearingDebtCanonicalValue(
                total: total.closing,
                priorTotal: total.opening,
                method: bank
                    ? "breakdown.interest_bearing_debt.bank_components"
                    : "breakdown.interest_bearing_debt",
                accountingStandard: accountingStandard,
                warnings: payload.warnings)
        case .notApplicable(let reason):
            // 軸が債務行を見つけられないときも旧 Extractor をそのまま使う。軸の not_found は
            // 旧 Extractor より狭く（会社独自タグ・TextBlock 等）、ここで 0 にすると実在する
            // 債務が消える。無借金の判定（大きなインスタンスに IBD タグが皆無 → 0）は旧
            // Extractor 自身の zero_debt に任せ、その場合は従来どおり印を付けない。
            let result = legacy()
            if result.method == "zero_debt" {
                return InterestBearingDebtCanonicalValue(
                    total: result.total, priorTotal: result.priorTotal, method: "zero_debt",
                    accountingStandard: result.accountingStandard, warnings: [])
            }
            return legacyFallback(reason: reason)
        case .unavailable:
            return legacyFallback(reason: "unavailable")
        }
    }

    /// financials の `capex`。正本は breakdown の `capital_expenditures_overview`（設備投資の総額）。
    /// 同じ Overview XBRL タグだけを解決する。CF の取得支出は使わず、タグが無ければ null。
    /// 概要が本文のみの書類は、ingest が格納済み capex 軸の本文由来の総額で置き換える。
    /// company_breakdowns の格納順には依存せず、financials と breakdown が同じ低レベル
    /// XBRL解決経路を共有する。
    static func financialsCanonicalCapex(
        xbrlDir: URL, accountingStandard: String
    ) -> CanonicalValue {
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let result = CapexExtractor.extract(
            fieldSet: fieldSetFromDuration(allTags), accountingStandard: accountingStandard)
        return CanonicalValue(value: result.current, tag: result.tag)
    }

    /// breakdown `capital_expenditures_overview` の会社全体総額。
    /// Overviewタグだけを解決する（セグメントdimensionが無い企業のdenominator-only用）。
    static func breakdownCanonicalCapexOverviewItem(xbrlDir: URL) -> CanonicalValue {
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let item = resolveItem(
            fieldSetFromDuration(allTags), tags: Xbrl.capexOverviewTags)
        return CanonicalValue(value: item.current, tag: item.tag)
    }

    /// financials の `goodwill`。正本は breakdown `goodwill` 軸の分母。
    /// `Xbrl.goodwillSegmentTags` の無dimension fact から決定論で解決する。
    static func financialsCanonicalGoodwillItem(xbrlDir: URL) -> CanonicalValue {
        let allTags = XBRLUtils.collectAllNumericElements(in: xbrlDir, nilAsZero: false)
        let instantFS = fieldSetFromInstant(allTags)
        let item = resolveItem(instantFS, tags: Xbrl.goodwillSegmentTags)
        return CanonicalValue(value: item.current, tag: item.tag)
    }
}
