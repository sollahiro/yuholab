// Statement 取り込み（Statement 本体）: 単一書類の XBRL から BS/PL/CF/SS を抽出する。
// docs/statement.md 参照。IndividualAnalyzer（財務取り込み）と異なり、
// 複数年度の履歴集約（EdinetDiscovery 走査）は行わない。1書類＝1年度分の抽出のみ
// （複数年対応は StatementIngest 実装時に追加）。

import Foundation

struct StatementAnalyzer {
    let edinetClient: EdinetAPIClient

    /// 指定 docID の XBRL をダウンロードし、要求された statement type だけを抽出する。
    /// ダウンロード失敗は `.failed`。US-GAAP は連結に数値 fact が無いため HTML 経路
    /// （`USGAAPStatementHtml`）で抽出する。HTML からも取れなければ `.notApplicable`
    /// （個別 BS への silent fallback はしない。notes の borrowings は別途対象外のまま）。
    func extract(
        docID: String, statementTypes: Set<StatementSectionType>,
        correctionDocIDs: [String] = []
    ) async -> StatementDocResolveResult {
        guard let annual = await resolveAnnualXbrlDirectory(
            originalDocID: docID,
            correctionDocIDs: correctionDocIDs,
            download: { await edinetClient.downloadDocument($0) }
        ) else { return .failed }
        defer { annual.removeTemporaryCopy() }
        let xbrlDir = annual.url
        return Self.resolveFromXBRL(xbrlDir: xbrlDir, docID: docID, statementTypes: statementTypes)
    }

    /// 既に展開済みの XBRL ディレクトリから Statement を解決する（DB / ingest 順非依存）。
    /// financials 組立（`StatementFinancialsResolver`）と statement ingest が共有する。
    static func resolveFromXBRL(
        xbrlDir: URL, docID: String?, statementTypes: Set<StatementSectionType>
    ) -> StatementDocResolveResult {
        var facts = XBRLUtils.collectAllNumericFacts(in: xbrlDir)
        let tagElements = XBRLUtils.factIndexToNumericElements(facts)
        if isIfrsReferenceFiler(tagElements) {
            facts = ifrsStatementFacts(facts)
        }
        if detectAccountingStandard(tagElements) == "US-GAAP" {
            guard let extracted = USGAAPStatementHtml.extractLineItems(
                in: xbrlDir, statementTypes: statementTypes)
            else {
                return .notApplicable(reason: statementNotApplicableUSGAAP)
            }
            return .resolved(
                StatementYear(
                    fyEnd: nil, financialPeriod: nil, docId: docID,
                    balanceSheet: extracted.balanceSheet,
                    incomeStatement: extracted.incomeStatement,
                    cashFlow: extracted.cashFlow,
                    changesInEquity: extracted.changesInEquity))
        }

        let parentTagsByRoleTag = XBRLUtils.loadPresentationParents(in: xbrlDir)
        let preferredLabelByRoleTag = XBRLUtils.loadPreferredLabelRoles(in: xbrlDir)
        let labelRoleVariantsByTag = XBRLUtils.loadLabelRoleVariants(in: xbrlDir)
        let calculationComponentsByRoleTag = XBRLUtils.loadCalculationComponents(in: xbrlDir)

        var balanceSheet: [StatementLineItem] = []
        var incomeStatement: [StatementLineItem] = []
        var cashFlow: [StatementLineItem] = []
        var changesInEquity: [StatementLineItem] = []

        if statementTypes.contains(.balanceSheet) {
            balanceSheet = StatementClassifier.extractLineItems(
                from: facts, sectionType: .balanceSheet, parentTagsByRoleTag: parentTagsByRoleTag,
                preferredLabelByRoleTag: preferredLabelByRoleTag,
                labelRoleVariantsByTag: labelRoleVariantsByTag,
                calculationComponentsByRoleTag: calculationComponentsByRoleTag)
        }
        if statementTypes.contains(.incomeStatement) {
            incomeStatement = StatementClassifier.extractLineItems(
                from: facts, sectionType: .incomeStatement,
                preferredLabelByRoleTag: preferredLabelByRoleTag,
                labelRoleVariantsByTag: labelRoleVariantsByTag,
                calculationComponentsByRoleTag: calculationComponentsByRoleTag)
        }
        if statementTypes.contains(.cashFlow) {
            cashFlow = StatementClassifier.extractLineItems(
                from: facts, sectionType: .cashFlow, parentTagsByRoleTag: parentTagsByRoleTag,
                preferredLabelByRoleTag: preferredLabelByRoleTag,
                labelRoleVariantsByTag: labelRoleVariantsByTag,
                calculationComponentsByRoleTag: calculationComponentsByRoleTag)
        }
        if statementTypes.contains(.changesInEquity) {
            changesInEquity = StatementClassifier.extractLineItems(
                from: facts, sectionType: .changesInEquity, parentTagsByRoleTag: parentTagsByRoleTag,
                preferredLabelByRoleTag: preferredLabelByRoleTag,
                labelRoleVariantsByTag: labelRoleVariantsByTag,
                calculationComponentsByRoleTag: calculationComponentsByRoleTag)
        }

        return .resolved(
            StatementYear(
                fyEnd: nil, financialPeriod: nil, docId: docID,
                balanceSheet: balanceSheet, incomeStatement: incomeStatement, cashFlow: cashFlow,
                changesInEquity: changesInEquity))
    }

    /// 連結を作成せず、単体の日本基準本表に単体の IFRS 本表（参考）を付ける提出者か
    /// （6532 の 2021/02〜2024/02 期）。連結の fact が無く、IFRS の資産合計が単体にある。
    static func isIfrsReferenceFiler(_ tagElements: XbrlTagElements) -> Bool {
        let consolidated = Set(Xbrl.durationContextPatterns + Xbrl.instantContextPatterns)
        let hasConsolidated = ["Assets", "AssetsIFRS"].contains { tag in
            tagElements[tag]?.keys.contains { consolidated.contains($0) } ?? false
        }
        let hasIfrsBalanceSheet = tagElements["AssetsIFRS"]?.keys.contains {
            ContextHelpers.isPureNonConsolidatedContext($0, patterns: Xbrl.instantContextPatterns)
        } ?? false
        return !hasConsolidated && hasIfrsBalanceSheet
    }

    /// 本表を IFRS の role だけから組むための fact。1年の中で会計基準を混ぜないため、
    /// 日本基準本表の行は落とす。
    private static func ifrsStatementFacts(_ facts: XbrlFactIndex) -> XbrlFactIndex {
        facts.compactMapValues { byContext in
            let kept = byContext.compactMapValues { fact -> XbrlFact? in
                let roles = (fact.roles ?? fact.role.map { [$0] } ?? []).filter { $0.contains("IFRS") }
                guard !roles.isEmpty else { return nil }
                var fact = fact
                fact.role = roles.first
                fact.roles = roles
                return fact
            }
            return kept.isEmpty ? nil : kept
        }
    }
}
