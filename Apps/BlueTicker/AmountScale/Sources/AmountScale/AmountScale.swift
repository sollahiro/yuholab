import Foundation

/// 金額の表示単位（万・億・兆）の判定。通貨名は付けない（呼び出し側が「円」「ドル」を足す）。
///
/// - 1億未満は万、1兆未満は億、1兆以上は兆（4桁ごとの日本語の位）。
/// - 丸めたあとの値で判定する（9,999.5万 → 1億、9,999.5億 → 1兆）。桁が 1 つ溢れる表示は出さない。
/// - 同じグラフ・表で 1 つにそろえる共通単位は最大値で決め、小さい値は小数 1 桁で書く（下の単位の 5 桁にしない）。
///   0 でない値が「0.0」に潰れるときだけ、1 つ小さい単位に下げる（下げた単位の最大値が 5 桁以内のとき）。
///   グラフの軸（`axis`）は下げない。最大の目盛りで単位を決め、「10,000万」は「1.0億」にする。
/// - 小数は 1 桁まで。兆は 10 未満、万・億は 100 未満のときだけ小数 1 桁を出す。
/// - 負の値は絶対値で単位を決める。0 は単位に影響しない。
enum AmountScale {
    enum Unit: Int, CaseIterable, Comparable {
        case man, oku, cho

        var divisor: Double {
            switch self {
            case .man: return 10_000
            case .oku: return 100_000_000
            case .cho: return 1_000_000_000_000
            }
        }

        var name: String {
            switch self {
            case .man: return "万"
            case .oku: return "億"
            case .cho: return "兆"
            }
        }

        /// 小数 1 桁を出す上限（これ未満なら小数 1 桁）。
        var decimalLimit: Double { self == .cho ? 10 : 100 }

        static func < (lhs: Unit, rhs: Unit) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct Scale: Equatable {
        var unit: Unit
        var fractionDigits: Int
        var divisor: Double { unit.divisor }
    }

    /// 小数 1 桁へ丸めた値。
    private static func rounded1(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    /// 1 つの値の単位。丸めて桁が溢れるなら 1 つ上の単位にする。
    static func scale(for amount: Double) -> Scale {
        scale(forMax: abs(amount), min: nil)
    }

    /// 値の集まりの共通単位。全部 0 か空なら nil。
    static func commonScale(for amounts: [Double]) -> Scale? {
        let magnitudes = amounts.map(abs).filter { $0.isFinite && $0 > 0 }
        guard let maxValue = magnitudes.max(), let minValue = magnitudes.min() else { return nil }
        return scale(forMax: maxValue, min: minValue)
    }

    private static func scale(forMax maxValue: Double, min minValue: Double?) -> Scale {
        var unit = fittingUnit(maxValue)
        if let minValue, unit > .man, rounded1(minValue / unit.divisor) == 0, maxValue / unit.divisor >= 1 {
            let lower = Unit(rawValue: unit.rawValue - 1)!
            if displayDigits(maxValue, in: lower) <= 5 { unit = lower }
        }
        let scaledMax = maxValue / unit.divisor
        var small = rounded1(scaledMax) < unit.decimalLimit
        if let minValue, minValue / unit.divisor < 1 { small = true }
        return Scale(unit: unit, fractionDigits: small ? 1 : 0)
    }

    /// グラフの軸の目盛り（0 を含む。値は元の通貨単位）と、その表示単位。
    ///
    /// 単位は最大の目盛りで決め、表の `commonScale` と違って下げない（「10,000万」を出さず「1.0億」にする）。
    /// 目盛りの刻みは、単位あたりの小数が 1 桁で書けるものにする。
    static func axis(lower: Double, upper: Double, count: Int) -> (ticks: [Double], scale: Scale) {
        let low = min(lower, 0)
        let high = max(upper, 0)
        guard high > low, (high - low).isFinite else { return ([0], Scale(unit: .man, fractionDigits: 0)) }
        var unit = fittingUnit(max(-low, high))
        while true {
            let ticks = niceTicks(lower: low / unit.divisor, upper: high / unit.divisor, count: count)
            let largest = ticks.map(abs).max() ?? 0
            if largest >= 10_000, let upperUnit = Unit(rawValue: unit.rawValue + 1) {
                unit = upperUnit
                continue
            }
            let isInteger = ticks.allSatisfy { abs($0 - $0.rounded()) < 1e-6 }
            return (ticks.map { $0 * unit.divisor }, Scale(unit: unit, fractionDigits: isInteger ? 0 : 1))
        }
    }

    /// 軸と同じ単位で 1 つの値を書くときの桁。「0.0」に潰れる値だけ nil（値ごとの単位で書く）。
    static func scale(for amount: Double, in unit: Unit) -> Scale? {
        let scaled = abs(amount) / unit.divisor
        guard scaled == 0 || rounded1(scaled) > 0 else { return nil }
        return Scale(unit: unit, fractionDigits: rounded1(scaled) < unit.decimalLimit ? 1 : 0)
    }

    private static func niceTicks(lower: Double, upper: Double, count: Int) -> [Double] {
        let raw = max((upper - lower) / Double(max(count, 1)), 0.1)
        let magnitude = pow(10, floor(log10(raw)))
        // 0.25 のように小数 2 桁になる刻みは使わない。
        let factors: [Double] = [1, 2, 2.5, 5, 10]
        var step: Double = 10 * magnitude
        for factor in factors {
            let candidate: Double = factor * magnitude
            let tenths: Double = candidate * 10
            if candidate >= raw * 0.999999999 && abs(tenths - tenths.rounded()) < 0.000001 {
                step = candidate
                break
            }
        }
        let first = (lower / step).rounded(.down)
        let last = (upper / step).rounded(.up)
        return (Int(first)...Int(last)).map { Double($0) * step }
    }

    /// 丸めても 4 桁に収まる最小の単位。兆は上限なし。
    private static func fittingUnit(_ absValue: Double) -> Unit {
        for unit in [Unit.man, .oku] {
            let scaled = absValue / unit.divisor
            let rounded = scaled < unit.decimalLimit ? rounded1(scaled) : scaled.rounded()
            if rounded < 10_000 { return unit }
        }
        return .cho
    }

    private static func displayDigits(_ absValue: Double, in unit: Unit) -> Int {
        String(Int((absValue / unit.divisor).rounded())).count
    }
}
