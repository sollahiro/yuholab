import Foundation

enum Format {
    static func fy(_ raw: String?) -> String {
        guard let raw, raw.count >= 7 else { return raw ?? "—" }
        let year = raw.prefix(4)
        let month = raw.dropFirst(5).prefix(2)
        guard let y = Int(year) else { return raw }
        return String(format: "%02d/%@", y % 100, String(month))
    }

    /// 「26年2月期」のように、年度末を期の日本語表記で返す。
    static func fyJapanese(_ raw: String?) -> String {
        guard let raw, raw.count >= 7 else { return raw ?? "—" }
        guard let year = Int(raw.prefix(4)), let month = Int(raw.dropFirst(5).prefix(2)) else {
            return raw
        }
        return "\(year % 100)年\(month)月期"
    }

    /// API の金額（通貨の基本単位。円なら円）を、万・億・兆のうち 4 桁以内に収まる単位へ自動変換（小数は 1 桁まで）。
    /// `currency` は ISO 4217（`years[].currency`）。円以外は「百万ドル」のように通貨名を付ける。
    static func autoYen(_ amount: Double?, currency: String? = nil) -> String {
        guard let amount else { return "—" }
        let scale = yenScale(abs(amount), currency: currency)
        return scaledYen(amount, scale: scale) + scale.unit
    }

    /// 指定の単位で金額文字列を返す。単位サフィックスは付けない。
    static func scaledYen(_ amount: Double?, scale: YenScale) -> String {
        guard let amount else { return "—" }
        if amount == 0 { return "0" }
        let scaled = amount / scale.divisor
        return groupedNumber(scaled, fractionDigits: scale.fractionDigits)
    }

    /// 金額のグラフの軸。目盛りと単位をまとめて持ち、軸と凡例の単位をそろえる。
    struct YenAxis {
        var ticks: [Double]
        var scale: YenScale
        fileprivate var unit: AmountScale.Unit
        fileprivate var currency: String?

        /// 目盛りの文字。どの目盛りにも単位を付ける（0 も「0億円」）。
        func label(_ tick: Double) -> String {
            Format.scaledYen(tick, scale: scale) + scale.unit
        }

        /// 凡例の値。軸と同じ単位で書く（軸の単位では「0.0」に潰れる値だけ、値ごとの単位）。
        func text(_ amount: Double) -> String {
            guard let own = AmountScale.scale(for: amount, in: unit) else {
                return Format.autoYen(amount, currency: currency)
            }
            let shown = Format.yenScale(own, currency: currency)
            return Format.scaledYen(amount, scale: shown) + shown.unit
        }
    }

    static func yenAxis(_ values: [Double], count: Int = 4, currency: String? = nil) -> YenAxis {
        let axis = AmountScale.axis(lower: values.min() ?? 0, upper: values.max() ?? 0, count: count)
        // 値がすべて 0 のときも、0 のグラフを描けるように 1 万までの軸を持たせる。
        return YenAxis(
            ticks: axis.ticks.count > 1 ? axis.ticks : [0, 10_000], scale: yenScale(axis.scale, currency: currency),
            unit: axis.scale.unit, currency: currency)
    }

    /// 人数のグラフの軸。目盛りが 10 万人以上になるときは「万人」（小数 1 桁まで）、それ未満は「人」のまま。
    struct HeadcountAxis {
        var ticks: [Double]
        fileprivate var inMan: Bool
        fileprivate var fractionDigits: Int

        /// 目盛りの文字。
        func label(_ tick: Double) -> String {
            guard inMan else { return Format.groupedNumber(tick) + "人" }
            if tick == 0 { return "0万人" }
            return Format.groupedNumber(tick / 10_000, fractionDigits: fractionDigits) + "万人"
        }

        /// 凡例の値。軸と同じ単位で書く（万人では 0.0 に潰れる値だけ「人」）。
        func text(_ count: Double) -> String {
            guard inMan, let scale = AmountScale.scale(for: count, in: .man) else {
                return Format.groupedNumber(count) + "人"
            }
            return Format.groupedNumber(count / 10_000, fractionDigits: scale.fractionDigits) + "万人"
        }
    }

    static func headcountAxis(_ values: [Double]) -> HeadcountAxis {
        let top = values.max() ?? 0
        // 金額と同じ刻みの決め方を使う（万の単位で小数 1 桁に収まる目盛り）。
        let man = AmountScale.axis(lower: 0, upper: top, count: 4)
        // 軸と凡例がずれないよう、単位は「人」の目盛りが 10 万に届くかだけで決める。
        // `AmountScale` の最小の単位は万なので、ここの判定には使えない。
        let persons = NiceTicks.make(lower: 0, upper: top, count: 4)
        guard (persons.last ?? 0) >= 100_000 else {
            return HeadcountAxis(ticks: persons, inMan: false, fractionDigits: 0)
        }
        return HeadcountAxis(ticks: man.ticks, inMan: true, fractionDigits: man.scale.fractionDigits)
    }

    /// 指定した値群から最適な共通の金額単位を返す。
    static func commonScale(for values: [Double?], currency: String? = nil) -> YenScale? {
        guard let scale = AmountScale.commonScale(for: values.compactMap { $0 }) else { return nil }
        return yenScale(scale, currency: currency)
    }

    /// 円 → 億円。サフィックス付き。
    static func okuYen(_ yen: Double?) -> String {
        guard let yen else { return "—" }
        return groupedNumber(yen / 100_000_000) + "億円"
    }

    /// 応答の通貨のうち、全年度で同じものの表示名（円・ドル・ユーロ。ほかは通貨コード）。
    static func currencyName(_ currency: String?) -> String {
        switch currency ?? "JPY" {
        case "JPY": return "円"
        case "USD": return "ドル"
        case "EUR": return "ユーロ"
        case let other: return other
        }
    }

    static func chronological(_ years: [FinancialsYear]) -> [FinancialsYear] {
        years.sorted { ($0.fyEnd ?? "") < ($1.fyEnd ?? "") }
    }

    /// `fy_end` が空でない年度のうち、文字列最大（最新 FY）。
    static func latestYear(_ years: [FinancialsYear]) -> FinancialsYear? {
        years
            .filter { !($0.fyEnd ?? "").isEmpty }
            .max { $0.fyEnd! < $1.fyEnd! }
    }

    /// 1 万%以上の比率は、金額と同じ万・億・兆で書く（-40,758,261,600% → -408億%）。
    static func percent(_ value: Double?, digits: Int = 1, includeUnit: Bool = true) -> String {
        guard let value else { return "—" }
        let number: String
        if abs(value) >= 10_000 {
            let scale = AmountScale.scale(for: value)
            number = groupedNumber(value / scale.divisor, fractionDigits: scale.fractionDigits) + scale.unit.name
        } else {
            number = String(format: "%.\(digits)f", value)
        }
        return includeUnit ? number + "%" : number
    }

    /// 1 株あたり金額がこの大きさ以上なら、金額と同じ万・億・兆で書く（通常の EPS は小数 2 桁のまま）。
    static let largePerShare: Double = 1_000_000

    /// 1 株あたり金額。`includeUnit` が false なら通貨名を付けない（単位を見出しに出す表）。
    static func perShare(_ value: Double, currency: String? = nil, includeUnit: Bool = true) -> String {
        let name = includeUnit ? currencyName(currency) : ""
        guard abs(value) >= largePerShare else { return groupedNumber(value, fractionDigits: 2) + name }
        let scale = AmountScale.scale(for: value)
        return groupedNumber(value / scale.divisor, fractionDigits: scale.fractionDigits) + scale.unit.name + name
    }

    /// 株数を億株・万株で短く表す（例: 157.9億株、1,250万株）。
    static func sharesCount(_ value: Double) -> String {
        let absValue = abs(value)
        if absValue >= 100_000_000 {
            return groupedNumber(value / 100_000_000, fractionDigits: absValue >= 10_000_000_000 ? 1 : 2) + "億株"
        }
        if absValue >= 10_000 {
            return groupedNumber(value / 10_000) + "万株"
        }
        return groupedNumber(value) + "株"
    }

    static func times(_ value: Double?, includeUnit: Bool = true) -> String {
        guard let value else { return "—" }
        let number = String(format: "%.2f", value)
        return includeUnit ? number + "倍" : number
    }

    static func percentPoints(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%+.2f", value) + "%"
    }

    static func groupedNumber(_ value: Double, fractionDigits: Int = 0) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = fractionDigits
        formatter.maximumFractionDigits = fractionDigits
        let number = fractionDigits == 0 ? value.rounded() : value
        return formatter.string(from: NSNumber(value: number)) ?? "\(Int(value.rounded()))"
    }

    /// 自己資本比率 = 純資産 ÷ 総資産 × 100
    static func equityRatio(_ year: FinancialsYear) -> Double? {
        ratio(year.netAssets, dividedBy: year.totalAssets)
    }

    /// 流動比率 = 流動資産 ÷ 流動負債 × 100
    static func currentRatio(_ year: FinancialsYear) -> Double? {
        ratio(year.currentAssets, dividedBy: year.currentLiabilities)
    }

    /// 固定比率 = 固定資産 ÷ 自己資本 × 100
    static func fixedRatio(_ year: FinancialsYear) -> Double? {
        ratio(year.nonCurrentAssets, dividedBy: year.netAssets)
    }

    /// 純利益率 = 純利益 ÷ 売上高 × 100
    static func netProfitMargin(_ year: FinancialsYear) -> Double? {
        ratio(year.netProfit, dividedBy: year.sales)
    }

    /// 営業利益率。応答の値がなければ営業利益 ÷ 売上高で出す。
    static func operatingProfitMargin(_ year: FinancialsYear) -> Double? {
        year.operatingMargin ?? ratio(year.operatingProfit, dividedBy: year.sales)
    }

    /// フリーCF = 営業CF + 投資CF
    static func freeCashFlow(_ year: FinancialsYear) -> Double? {
        guard let cfo = year.cfo, let cfi = year.cfi else { return nil }
        return cfo + cfi
    }

    /// 検索結果・銘柄ヘッダ用。法人格の「株式会社」は出さない。
    /// 「ホールディングス」で言い切るときだけ HD。直前の「・」は残さない。
    /// 途中の「ホールディングス・アンド…」は触らない。
    static func displayName(_ name: String, fallback: String = "") -> String {
        var stripped = halfwidthASCII(name)
            .replacingOccurrences(of: "(?<![A-Za-z])Holdings(?![A-Za-z])", with: "HD", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "株式会社", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.hasSuffix("・ホールディングス") || stripped.hasSuffix("･ホールディングス") {
            stripped.removeLast("・ホールディングス".count)
            stripped += "HD"
        } else if stripped.hasSuffix("ホールディングス") {
            stripped.removeLast("ホールディングス".count)
            stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            stripped += "HD"
        }
        if stripped.isEmpty {
            return fallback.isEmpty ? name : fallback
        }
        return stripped
    }

    /// 全角の英数字・記号（U+FF01〜FF5E）と全角スペース（U+3000）だけを半角にする。全角カナは変えない。
    static func halfwidthASCII(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            if scalar.value == 0x3000 { return " " }
            return (0xFF01...0xFF5E).contains(scalar.value)
                ? Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar : scalar
        }))
    }

    /// Feed の提出日時（JST の `YYYY-MM-DD HH:mm`。RSS の `pubDate` から作る）を公開日として出す。
    static func submittedDate(_ raw: String) -> String {
        let prefix = String(raw.prefix(10))
        guard prefix.count == 10 else { return raw }
        return prefix.replacingOccurrences(of: "-", with: "/")
    }

    private static func ratio(_ numerator: Double?, dividedBy denominator: Double?) -> Double? {
        guard let numerator, let denominator, denominator != 0 else { return nil }
        return numerator / denominator * 100
    }

    struct YenScale {
        var divisor: Double
        var unit: String
        var fractionDigits: Int
    }

    /// 金額 1 つの単位。万・億・兆の 4 桁ごと（判定は `AmountScale`）。
    private static func yenScale(_ absAmount: Double, currency: String? = nil) -> YenScale {
        yenScale(AmountScale.scale(for: absAmount), currency: currency)
    }

    fileprivate static func yenScale(_ scale: AmountScale.Scale, currency: String? = nil) -> YenScale {
        YenScale(
            divisor: scale.divisor,
            unit: scale.unit.name + currencyName(currency),
            fractionDigits: scale.fractionDigits
        )
    }
}
