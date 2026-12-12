import Foundation
import Testing

@testable import SegmentBreakdown

/// 棒をタップして選んだ年の表（`BreakdownSummary.columnRows`）。
struct ColumnRowsTests {
    private func item(_ key: String, _ value: Double, link: BreakdownLink = .none) -> BreakdownItemInput {
        BreakdownItemInput(key: key, label: key, value: value, link: link)
    }

    private func columns() -> [BreakdownColumnInput] {
        [
            BreakdownColumnInput(label: "24/03", items: [item("a", 300), item("b", 150), item("m", -100)]),
            BreakdownColumnInput(
                label: "25/03",
                items: [
                    item("a", 200, link: .connect("a")), item("b", 100, link: .connect("b")),
                    item("c", 50), item("z", 0),
                ]),
        ]
    }

    @Test func pastYearRowsUseThatYearsValuesAndShares() {
        let columns = columns()
        let layout = StackedLayout.make(columns: columns)
        let rows = BreakdownSummary.columnRows(columns: columns, layout: layout, index: 0)
        #expect(Set(rows.map(\.key)) == ["a", "b", "m"])
        #expect(rows.first { $0.key == "a" }?.value == 300)
        #expect(abs((rows.first { $0.key == "a" }?.share ?? 0) - 300.0 / 450) < 1e-9)
        // マイナスの区分は構成比を出さない。
        #expect(rows.first { $0.key == "m" }?.share == nil)
    }

    @Test func latestYearKeepsZeroSalesRowAndMatchesTheLatestTable() {
        let columns = columns()
        let layout = StackedLayout.make(columns: columns)
        let rows = BreakdownSummary.columnRows(columns: columns, layout: layout, index: 1)
        let summary = BreakdownSummary.segmentRows(columns: columns, layout: layout, profitByKey: [:])
        #expect(rows.map(\.key) == summary.map(\.key))
        #expect(rows.last?.key == "z")
        #expect(rows.last?.mark == .noSales)
        let shares = rows.compactMap(\.share).reduce(0, +)
        #expect(abs(shares - 1) < 1e-9)
    }

    @Test func outOfRangeIsEmpty() {
        let columns = columns()
        let layout = StackedLayout.make(columns: columns)
        #expect(BreakdownSummary.columnRows(columns: columns, layout: layout, index: 2).isEmpty)
        #expect(BreakdownSummary.columnRows(columns: columns, layout: layout, index: -1).isEmpty)
    }
}
