// 回帰: 6532（2021/02〜2024/02 期）。連結を作成せず、単体の日本基準本表に単体の IFRS 本表を
// 付ける提出者は、本表を IFRS だけから組む（1年の中で会計基準を混ぜない）。

import Testing
@testable import BlueTickerCore

@Suite struct IfrsReferenceFilerStatementTests {
    private let nonConsolidated = "CurrentYearInstant_NonConsolidatedMember"

    @Test func detectsNonConsolidatedIfrsBalanceSheet() {
        #expect(StatementAnalyzer.isIfrsReferenceFiler([
            "Assets": [nonConsolidated: 84_230],
            "AssetsIFRS": [nonConsolidated: 99_883],
        ]))
    }

    @Test func consolidatedFilerIsNotReferenceFiler() {
        #expect(!StatementAnalyzer.isIfrsReferenceFiler([
            "AssetsIFRS": ["CurrentYearInstant": 124_665],
            "Assets": [nonConsolidated: 80_000],
        ]))
        #expect(!StatementAnalyzer.isIfrsReferenceFiler([
            "Assets": ["CurrentYearInstant": 100, nonConsolidated: 90]
        ]))
    }

    @Test func nonConsolidatedJgaapOnlyFilerIsNotReferenceFiler() {
        #expect(!StatementAnalyzer.isIfrsReferenceFiler(["Assets": [nonConsolidated: 100]]))
    }
}
