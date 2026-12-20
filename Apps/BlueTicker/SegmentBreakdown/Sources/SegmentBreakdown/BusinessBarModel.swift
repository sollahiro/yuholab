import Foundation

/// 収益構造カードの事業別。最新年度の外部売上を横棒 1 本で塗り分け、一覧に金額・構成比・前年値・前年比を出す。
/// 入力は最新の有報の `breakdown?axis=segment` の行（前期列の `prior_year_external_sales` つき）。

enum BusinessPrior: Equatable {
    /// 前年値あり。
    case value(Double)
    /// 前期列は読めているが、この区分は前年に無い（新設・再編）。「前年なし」と出す。
    case newSegment
    /// 前期列がまだ取れていない（古い行）。前年は何も出さない。
    case unavailable
}

struct BusinessSlice: Equatable, Identifiable {
    var key: String
    var label: String
    var colorIndex: Int
    var value: Double
    /// 棒の長さ（0...1）。区分の外部売上の和に対する割合。
    var share: Double
    var prior: BusinessPrior
    /// 区分の利益（`breakdown?axis=segment` の利益セル）。取れていないときは nil。
    var profit: Double?
    /// 利益率（利益 ÷ 外部売上）。利益が取れていないときは nil。
    var margin: Double? {
        guard let profit, value > 0 else { return nil }
        return profit / value
    }

    /// 前年比（倍率 - 1）。前年値が正のときだけ。
    var yoy: Double? {
        if case .value(let prior) = prior, prior > 0 { return value / prior - 1 }
        return nil
    }

    var id: String { key }
}

struct BusinessBarModel: Equatable {
    var slices: [BusinessSlice]
    var total: Double
}

enum BusinessBar {
    /// 報告セグメントの行（`row_kind=segment`、事業別）から作る。外部売上が正の区分が 2 つ未満なら nil
    /// （1 つだけでは構成が見えない。単一セグメントは呼び出し側が別に出す）。大きい順。
    static func build(rows: [BreakdownResponse.Row]) -> BusinessBarModel? {
        let segments = rows.filter {
            $0.rowKind == "segment" && $0.segmentBasis != "geographic"
                && ($0.externalSales?.value ?? 0) > 0
        }
        guard segments.count >= 2 else { return nil }
        // 前期列を 1 行でも読めていれば、読めていない行は「前年に無い区分」。1 行も無ければ古い行で、何も出さない。
        let priorKnown = segments.contains { $0.priorYearExternalSales?.value != nil }
        let total = segments.reduce(0) { $0 + ($1.externalSales?.value ?? 0) }
        let sorted = segments.sorted { ($0.externalSales?.value ?? 0) > ($1.externalSales?.value ?? 0) }
        let slices = sorted.enumerated().map { index, row -> BusinessSlice in
            let value = row.externalSales?.value ?? 0
            let prior: BusinessPrior
            if let p = row.priorYearExternalSales?.value {
                prior = .value(p)
            } else {
                prior = priorKnown ? .newSegment : .unavailable
            }
            return BusinessSlice(
                key: row.segmentKey ?? row.label, label: row.label, colorIndex: index,
                value: value, share: value / total, prior: prior, profit: row.profit?.value)
        }
        return BusinessBarModel(slices: slices, total: total)
    }
}
