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

    @Test func commonScaleWritesSmallYearsAsDecimals() {
        // 最大 4.9兆、最小 0.1兆 → 億の 5 桁（49,450億）にせず、兆の小数にする
        let s = AmountScale.commonScale(for: [4_945_000_000_000, 300_000_000_000, -100_000_000_000])
        #expect(s?.unit == .cho)
        #expect(s?.fractionDigits == 1)
    }

    @Test func commonScaleLowersOnlyWhenAValueWouldShowAsZero() {
        // 300億 は兆だと 0.0 になるので、億にそろえる
        #expect(AmountScale.commonScale(for: [4_945_000_000_000, 30_000_000_000])?.unit == .oku)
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
        #expect(s?.unit == .oku)  // 12,000万（5 桁）にせず、0.8億・1.2億
        #expect(s?.fractionDigits == 1)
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

    @Test func smallCompanyNeverShowsZeroPointZero() {
        // 全部 1 億円未満は万のまま
        #expect(axis(0, 60_000_000) == "万/0 [0.0, 2000.0, 4000.0, 6000.0]")
        // 最大の目盛りが 1 億円に届くと億。0.1 億未満の値は凡例で値ごとの単位にする
        #expect(AmountScale.scale(for: 2_000_000, in: .oku) == nil)
        #expect(AmountScale.commonScale(for: [95_000_000, 2_000_000])?.unit == .man)
    }

    @Test func headcountTicksFitOneDecimalInMan() {
        // 39 万人 → 10 万人刻み。9,500 人は 1 万人に届くので 0.5 万人刻み（2,500 人刻みにしない）。
        #expect(axis(0, 390_927) == "万/0 [0.0, 10.0, 20.0, 30.0, 40.0]")
        #expect(axis(0, 9_500) == "万/1 [0.0, 0.5, 1.0]")
        #expect(axis(0, 48_000) == "万/0 [0.0, 2.0, 4.0, 6.0]")
    }

    /// 軸の単位と、その軸の下に書く凡例の値の単位が同じになること。
    private func legendMatchesAxis(_ values: [Double], unit: AmountScale.Unit) -> Bool {
        let a = AmountScale.axis(lower: 0, upper: values.max() ?? 0, count: 4)
        return a.scale.unit == unit
            && values.allSatisfy { AmountScale.scale(for: $0, in: a.scale.unit)?.unit == unit }
    }

    @Test func legendUsesTheAxisUnitAtTheBoundaries() {
        // 9,500 人・9,500 万円: 一番上の目盛りが 1.0 万・1.0 億になり、凡例も同じ単位
        #expect(legendMatchesAxis([9_500], unit: .man))
        #expect(legendMatchesAxis([95_000_000], unit: .oku))
        // 一番上がちょうど 1 万人・1 億円
        #expect(legendMatchesAxis([10_000], unit: .man))
        #expect(legendMatchesAxis([100_000_000], unit: .oku))
        // 最新は 1 万未満でも過去が 1 万以上
        #expect(legendMatchesAxis([48_000, 900], unit: .man))
        #expect(legendMatchesAxis([300_000_000, 6_000_000], unit: .oku))
        // 「0.0」になる値だけは軸の単位で書かない
        #expect(AmountScale.scale(for: 400, in: .man) == nil)
    }

    @Test func largeNetProfitAxisUsesCho() {
        // 三菱UFJの純利益（通期の最大 約2.4兆）。「30,000億」にせず 0・1・2・3 兆。
        let mufg = AmountScale.axis(lower: 0, upper: 2.42e12, count: 3)
        #expect(mufg.scale.unit == .cho)
        #expect(mufg.ticks == [0, 1e12, 2e12, 3e12])
        #expect(AmountScale.scale(for: 1.6e12, in: .cho)?.unit == .cho)
        // 億と兆の境目: 一番上の目盛りが 1 兆以上なら兆、1 兆未満なら億
        #expect(AmountScale.axis(lower: 0, upper: 9.5e11, count: 3).scale.unit == .cho)
        #expect(AmountScale.axis(lower: 0, upper: 1.0e12, count: 3).scale.unit == .cho)
        #expect(AmountScale.axis(lower: 0, upper: 7.5e11, count: 3).scale.unit == .oku)
        #expect(legendMatchesAxis([1.1e12, 2.3e11], unit: .cho))
    }
}
