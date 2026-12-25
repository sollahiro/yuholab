import Testing

@testable import AmountScale

@Suite struct AmountScaleTests {
    private func single(_ yen: Double) -> String {
        let s = AmountScale.scale(for: yen)
        return "\(s.unit.name)/\(s.fractionDigits)"
    }

    @Test func ladderBoundaries() {
        #expect(single(80_000_000) == "万/0")  // 8,000万
        #expect(single(99_994_999) == "万/0")  // 9,999万
        #expect(single(99_995_000) == "億/1")  // 9,999.5万 → 1.0億
        #expect(single(100_000_000) == "億/1")
        #expect(single(615_900_000_000) == "億/0")  // 6,159億
        #expect(single(999_940_000_000) == "億/0")  // 9,999.4億
        #expect(single(999_950_000_000) == "兆/1")  // 9,999.5億 → 1.0兆
        #expect(single(1_000_000_000_000) == "兆/1")
        #expect(single(4_945_000_000_000) == "兆/1")  // 4.9兆
        #expect(single(48_000_000_000_000) == "兆/0")  // 48兆
        #expect(single(9_960_000_000_000) == "兆/0")  // 9.96兆 → 10兆（整数）
    }

    @Test func smallAmountsStayInMan() {
        #expect(single(5_000) == "万/1")  // 0.5万
        #expect(single(0) == "万/1")
    }

    @Test func negativeUsesMagnitude() {
        #expect(single(-615_900_000_000) == "億/0")
        #expect(single(-99_995_000) == "億/1")
    }

    @Test func commonScaleUsesMaxAndKeepsSmallYearsReadable() {
        // トヨタ型: 最大 4.9兆、最小 0.3兆 → 億にそろえる（49,450億 と 3,000億）
        let s = AmountScale.commonScale(for: [4_945_000_000_000, 300_000_000_000, -100_000_000_000])
        #expect(s?.unit == .oku)
        #expect(s?.fractionDigits == 0)
    }

    @Test func commonScaleDoesNotLowerPastFiveDigits() {
        // 最大 48兆 は億にすると 480,000億 と 6 桁になるので兆のまま。小さい年は小数 1 桁。
        let s = AmountScale.commonScale(for: [48_000_000_000_000, 300_000_000_000])
        #expect(s?.unit == .cho)
        #expect(s?.fractionDigits == 1)
    }

    @Test func commonScaleHitsRoundingCarry() {
        // 1つだけなら 9,999.5億 は 1兆 に繰り上がる。
        #expect(AmountScale.commonScale(for: [999_950_000_000])?.unit == .cho)
        // 繰り上がりで兆になった最大値は下げない（1.0兆 と 0.5兆）。
        #expect(AmountScale.commonScale(for: [999_950_000_000, 500_000_000_000])?.unit == .cho)
    }

    @Test func commonScaleZeroAndEmpty() {
        #expect(AmountScale.commonScale(for: []) == nil)
        #expect(AmountScale.commonScale(for: [0, 0]) == nil)
    }

    @Test func perEmployeeSales() {
        // 1人あたり売上 8,000万円 → 万円、整数
        #expect(single(80_000_000) == "万/0")
        let s = AmountScale.commonScale(for: [80_000_000, 95_000_000, 120_000_000])
        #expect(s?.unit == .man)  // 最大 1.2億 → 億だが、最小 0.8億 < 1 なので万に下げる（12,000万）
    }

    private func axis(_ lower: Double, _ upper: Double, count: Int = 4) -> String {
        let a = AmountScale.axis(lower: lower, upper: upper, count: count)
        let ticks = a.ticks.map { ($0 / a.scale.divisor * 10).rounded() / 10 }
        return "\(a.scale.unit.name)/\(a.scale.fractionDigits) \(ticks)"
    }

    @Test func axisDoesNotLowerToManAroundOneOku() {
        // トヨタの 1 人あたり売上高: 8,600万〜1.36億 → 億
        #expect(axis(86_000_000, 136_000_000) == "億/1 [0.0, 0.5, 1.0, 1.5]")
    }

    @Test func axisCarriesWhenTopTickReachesTenThousand() {
        #expect(axis(0, 90_000_000) == "億/1 [0.0, 0.5, 1.0]")
        #expect(axis(0, 900_000_000_000) == "兆/1 [0.0, 0.5, 1.0]")
    }

    @Test func axisKeepsOneDecimalAndNegatives() {
        #expect(axis(-90_000_000_000, 270_000_000_000) == "億/0 [-1000.0, 0.0, 1000.0, 2000.0, 3000.0]")
        #expect(axis(0, 4_900_000_000_000, count: 3) == "兆/0 [0.0, 2.0, 4.0, 6.0]")
        #expect(axis(0, 0) == "万/0 [0.0]")
    }

    @Test func valueInAxisUnit() {
        #expect(AmountScale.scale(for: 86_000_000, in: .oku) == .init(unit: .oku, fractionDigits: 1))
        #expect(AmountScale.scale(for: 500_000_000_000, in: .cho) == .init(unit: .cho, fractionDigits: 1))
        #expect(AmountScale.scale(for: 3_000_000_000, in: .cho) == nil)
    }
}
