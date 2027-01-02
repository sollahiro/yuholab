import Testing

@testable import SplitAdjust

/// 実在の会社の推移表（5期。yearsAgo 0 が最新）。純利益は百万円、EPS・BPS は円、株数は株。
private func points(_ rows: [(eps: Double, bps: Double, issued: Double, net: Double)]) -> [SplitAdjust.Point] {
    rows.enumerated().map { index, row in
        SplitAdjust.Point(yearsAgo: index, eps: row.eps, bps: row.bps, issuedShares: row.issued, netProfit: row.net)
    }
}

@Test func fujitsuOldestYearIsTenForOne() {
    let p = points([
        (254.8, 1167, 1_739_800_000, 449_408), (120.9, 980, 2_071_100_000, 219_807),
        (135.6, 953, 207_100_000, 254_478), (110.8, 843, 207_000_000, 215_182),
        (924.2, 8095, 207_000_000, 182_691),
    ])
    #expect(SplitAdjust.factors(points: p) == [4: 10])
}

@Test func advantestOldestYearIsFourForOne() {
    let p = points([
        (515.2, 1098, 732_000_000, 375_353), (218.7, 691, 766_141_000, 161_177),
        (84.5, 584, 766_141_000, 62_290), (174.4, 501, 191_542_000, 130_400),
        (449.6, 1552, 199_542_000, 87_301),
    ])
    #expect(SplitAdjust.factors(points: p) == [4: 4])
}

@Test func olderThreeYearsAccumulate() {
    // 東邦ガス：古い3年が未補正の4分割。
    let p = points([
        (83.8, 1312, 91_600_000, 31_449), (63.0, 1149, 98_200_000, 25_454),
        (259.7, 4345, 105_300_000, 27_304), (320.8, 3829, 105_300_000, 33_721),
        (146.7, 3642, 105_300_000, 15_459),
    ])
    #expect(SplitAdjust.factors(points: p) == [2: 4, 3: 4, 4: 4])
}

@Test func twoSuccessiveSplitsMultiply() {
    // 1793：2倍と3倍が別の境界にある（古い年度ほど倍率が累積する）。BPS・株数は倍率に合わせた値。
    let p = points([
        (71.33, 1000, 2_000_000, 1813), (63.47, 900, 2_000_000, 1788), (35.75, 800, 2_000_000, 1021),
        (35.09, 1560, 1_000_000, 516), (352.31, 4586, 1_000_000, 1784),
    ])
    let factors = SplitAdjust.factors(points: p)
    #expect(factors == [3: 2, 4: 6])
}

@Test func missingBpsLeavesEverythingAlone() {
    let p = points([(100, 0, 0, 1000), (400, 0, 0, 1000)])
    #expect(SplitAdjust.factors(points: p).isEmpty)
}

@Test func reverseSplitMultipliesOlderEps() {
    // 5940：10併合。古い EPS は掛けて直す（係数は 1/10）。
    let p = points([
        (161.65, 1380, 12_626_000, 2032), (176.43, 1290, 12_626_000, 2225),
        (135.84, 1190, 12_626_000, 1714), (2.68, 119, 126_260_000, 338),
        (-26.36, 100, 126_260_000, -3326),
    ])
    let factors = SplitAdjust.factors(points: p)
    #expect(factors.keys.sorted() == [3, 4])
    #expect(abs(factors[3]! - 0.1) < 1e-9)
}

@Test func shareExchangeIsNotASplit() {
    // 3695：株式交換による増資。比が整数倍に寄らず、発行済株式数も一緒に増えている。
    let p = points([
        (41.83, 100, 26_500_000, 155.6), (112.1, 232, 10_000_000, 183.1),
    ])
    #expect(SplitAdjust.factors(points: p).isEmpty)
}

@Test func equityIssueWithMatchingBpsFlatIsNotASplit() {
    // 株数が2倍になったが、BPS は動かず発行済株式数も同じだけ増えた（増資）。
    let p = points([(50, 500, 20_000_000, 1000), (100, 500, 10_000_000, 1000)])
    #expect(SplitAdjust.factors(points: p).isEmpty)
}

@Test func smallRatiosAreLeftAlone() {
    // 1.5 倍は通常の株数の増減と区別できない。
    let p = points([(60, 600, 15_000_000, 900), (90, 900, 10_000_000, 900)])
    #expect(SplitAdjust.factors(points: p).isEmpty)
}

@Test func lossYearsBothNegativeStillWork() {
    let p = points([(-10, 100, 10_000_000, -100), (-50, 500, 2_000_000, -100)])
    #expect(SplitAdjust.factors(points: p) == [1: 5])
}

// MARK: - 期の並びの対応（決算期変更）

@Test func periodMatchNormalYears() {
    let m = PeriodMatch.assign(periodEnds: ["2026-03-31", "2025-03-31", "2024-03-31", "2023-03-31", "2022-03-31"])
    #expect(m == [0: "2026-03-31", 1: "2025-03-31", 2: "2024-03-31", 3: "2023-03-31", 4: "2022-03-31"])
}

/// トーシンHD（9444）: 4月期から5月期への変更で、26/05 は8日間の短い期。
@Test func periodMatchShortPeriodAfterFiscalYearChange() {
    let m = PeriodMatch.assign(periodEnds: ["2023-04-30", "2024-04-30", "2025-04-30", "2026-04-30", "2026-05-08"])
    #expect(m == [0: "2026-05-08", 1: "2026-04-30", 2: "2025-04-30", 3: "2024-04-30", 4: "2023-04-30"])
}

@Test func periodMatchStopsAtMissingYear() {
    let m = PeriodMatch.assign(periodEnds: ["2026-03-31", "2025-03-31", "2023-03-31", "2022-03-31"])
    #expect(m == [0: "2026-03-31", 1: "2025-03-31"])
}

@Test func periodMatchDeduplicates() {
    let m = PeriodMatch.assign(periodEnds: ["2026-03-31", "2026-03-31", "2025-03-31"])
    #expect(m == [0: "2026-03-31", 1: "2025-03-31"])
}

/// SBI新生銀行（8303）の推移表（S100YDBB）。23/03・24/03 は1400万分割の前の株数、22/03 は併合の前の株数のまま。
private let sbiShinsei = points([
    (137.66, 1381.19, 895_500_000, 113_415), (112.70, 1151.40, 48, 84_499),
    (990_851_470.11, 17_828_740_928.75, 60, 57_924), (712_851_750.13, 16_033_315_142.95, 205_034_689, 42_771),
    (96.78, 4484.01, 259_034_689, 20_385),
])

@Test func confirmedFactorsBringSbiShinseiToOneBasis() {
    let factors = SplitAdjust.factors(code: "8303", points: sbiShinsei)
    #expect(factors == [2: 14_000_000, 3: 14_000_000, 4: 4.2])
    #expect(SplitAdjust.incomparableYears(code: "8303", points: sbiShinsei).isEmpty)
    let eps = sbiShinsei.map { (($0.eps! / (factors[$0.yearsAgo] ?? 1)) * 100).rounded() / 100 }
    #expect(eps == [137.66, 112.70, 70.78, 50.92, 23.04])
}

@Test func unexplainedHugeJumpHidesThatYearAndOlder() {
    // 倍率を確かめていない会社なら、桁が飛ぶ年度より古い年度は出さない。
    #expect(SplitAdjust.factors(points: sbiShinsei).isEmpty)
    #expect(SplitAdjust.incomparableYears(points: sbiShinsei) == [2, 3, 4])
}

@Test func profitSwingIsNotIncomparable() {
    // 利益が大きく落ちても、株数が同じなら比べられる。
    let p = points([(4, 1000, 1_000_000, 4), (4000, 1000, 1_000_000, 4000)])
    #expect(SplitAdjust.incomparableYears(points: p).isEmpty)
}
