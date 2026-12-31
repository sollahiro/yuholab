// 回帰: 7162 S100YHVT。事業ごとの地域表から全社の地域別を組む。

import Testing
@testable import BlueTickerCore

@Suite struct PerSegmentGeographyComposerTests {
    private let section = """
        地域ごとの情報
        (1) 営業収益
        ① ディーリング事業における営業収益
        ② 再生可能エネルギー関連事業における営業収益
        本邦以外の外部顧客への営業収益がないため、該当事項はありません。
        ③ 電力取引関連事業における営業収益
        ④ 小売事業における営業収益
        本邦以外の外部顧客への営業収益がないため、該当事項はありません。
        """

    private func table(_ domestic: String, _ overseas: String, _ total: String) -> BreakdownTable {
        BreakdownTable(
            heading: "地域ごとの情報",
            markdown: """
                |  |  | (単位：千円) |
                |----|----|----|
                | 日本 | 海外 | 合計 |
                | \(domestic) | \(overseas) | \(total) |
                """,
            period: "当期")
    }

    @Test func sumsOverseasAndTakesDomesticFromCompanySales() throws {
        let snapshot = try #require(
            PerSegmentGeographyComposer.compose(
                tables: [
                    table("7,372", "126,508", "133,880"),
                    table("16,616,098", "2,054,589", "18,670,688"),
                ], section: section, sales: 25_258_346_000))
        #expect(snapshot.rows.map(\.label) == ["日本", "海外"])
        #expect(snapshot.rows.map(\.amount) == [23_077_249_000, 2_181_097_000])
        #expect(!snapshot.needsReview)
    }

    @Test func missingSegmentTableIsNotComposed() {
        #expect(
            PerSegmentGeographyComposer.compose(
                tables: [table("7,372", "126,508", "133,880")], section: section,
                sales: 25_258_346_000) == nil)
    }

    @Test func rowNotAddingUpIsNotComposed() {
        #expect(
            PerSegmentGeographyComposer.compose(
                tables: [table("7,372", "126,508", "999,999"), table("1", "1", "2")],
                section: section, sales: 25_258_346_000) == nil)
    }
}
