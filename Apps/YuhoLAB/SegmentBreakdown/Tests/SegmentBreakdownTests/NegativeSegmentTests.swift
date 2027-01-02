import Foundation
import Testing

@testable import SegmentBreakdown

/// マイナスの区分（あおぞら銀行 8304 の 24/03 のマーケットグループ）と、売上 0 の区分（ソフトバンクグループ 9984）。
struct NegativeSegmentTests {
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
                    item("m", 50, link: .connect("m")), item("z", 0, link: .none),
                ]),
        ]
    }

    @Test func negativeSegmentsStackDownFromZero() {
        let layout = StackedLayout.make(columns: columns())
        let m = layout.bars[0].first { $0.key == "m" }!
        let a = layout.bars[0].first { $0.key == "a" }!
        // マイナスの棒は 0 の線から下向き、正の棒は 0 の線から上向き。
        #expect(abs(m.y - layout.zeroY) < 1e-9)
        #expect(a.y + a.height <= layout.zeroY + 1e-9)
        #expect(m.y + m.height <= 1 + 1e-9)
        #expect(layout.hasNegative)
        #expect(layout.columnTotals == [450, 350])
        #expect(layout.columnNets == [350, 350])
        #expect(layout.axisMax == 450)
        #expect(layout.axisMin == -100)
    }

    @Test func netLinePositionMatchesBars() {
        let layout = StackedLayout.make(columns: columns())
        // 区分合計 350 の y は、同じ縮尺で正の棒の積み上げ 350 の高さに一致する。
        let tops = layout.bars[1].filter { $0.value > 0 }.map(\.y).min()!
        #expect(abs(layout.y(forValue: 350) - tops) < 1e-9)
        #expect(layout.y(forValue: 0) == layout.zeroY)
    }

    @Test func noNegativeKeepsBaselineAtBottom() {
        let layout = StackedLayout.make(columns: [BreakdownColumnInput(label: "x", items: [item("a", 10), item("b", 5)])])
        #expect(layout.zeroY == 1)
        #expect(!layout.hasNegative)
    }

    @Test func zeroSalesSegmentStaysInTheTable() {
        let columns = columns()
        let layout = StackedLayout.make(columns: columns)
        #expect(layout.bars[1].allSatisfy { $0.key != "z" })
        let rows = BreakdownSummary.segmentRows(columns: columns, layout: layout, profitByKey: ["z": -42])
        let z = rows.first { $0.key == "z" }
        #expect(z?.profit == -42)
        #expect(z?.mark == .noSales)
        #expect(z?.margin == nil)
    }
}
