/// 金額の表示単位（万・億・兆）の判定。通貨名は付けない（呼び出し側が「円」「ドル」を足す）。
///
/// - 1億未満は万、1兆未満は億、1兆以上は兆（4桁ごとの日本語の位）。
/// - 丸めたあとの値で判定する（9,999.5万 → 1億、9,999.5億 → 1兆）。桁が 1 つ溢れる表示は出さない。
/// - 同じグラフ・表で 1 つにそろえる共通単位は最大値で決め、最小の年が 1 未満（0.3兆）に潰れるときは
///   1 つ小さい単位に下げる（ただし下げた単位の最大値が 5 桁以内のときだけ）。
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
        if let minValue, unit > .man, minValue / unit.divisor < 1, maxValue / unit.divisor >= 1 {
            let lower = Unit(rawValue: unit.rawValue - 1)!
            if displayDigits(maxValue, in: lower) <= 5 { unit = lower }
        }
        let scaledMax = maxValue / unit.divisor
        var small = rounded1(scaledMax) < unit.decimalLimit
        if let minValue, minValue / unit.divisor < 1 { small = true }
        return Scale(unit: unit, fractionDigits: small ? 1 : 0)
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
