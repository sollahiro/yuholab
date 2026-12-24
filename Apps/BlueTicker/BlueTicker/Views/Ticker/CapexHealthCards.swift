import Charts
import SwiftUI

// 結果画面の 7 枚目（キャッシュ創出力）と 8 枚目（財務の健全性）。9 枚目は従業員数。

// MARK: - キャッシュ創出力

extension FinancialsYear {
    /// フリーCFの引き算に使うリース返済。財務CFにリース返済の行が無い会社は 0（行があれば会計基準を問わず引く）。
    var leaseRepaymentForFreeCF: Double { leaseRepayment ?? 0 }

    /// フリーCF ＝ 営業CF − 設備投資 − リース返済（財務CF）。営業CFか設備投資が無い年は nil。
    var freeCashFlow: Double? {
        guard let cfo, let capex else { return nil }
        return cfo - capex - leaseRepaymentForFreeCF
    }
}

/// キャッシュ創出力。営業CF÷総資産（稼ぐ効率）、営業CFとフリーCF（手元に入ったか）、
/// ネットキャッシュ（溜めているか）の 3 つを推移で出す。
/// 銀行・保険・証券は、営業CFが預金や保険料などの出入りで振れるのでカードごと出さない。
struct CashPowerSection: View {
    var years: [FinancialsYear]
    var currency: String?

    static func isShown(sector: String?) -> Bool {
        switch sector {
        case "銀行業", "保険業", "証券、商品先物取引業": false
        default: true
        }
    }

    /// 営業CF÷総資産（％）。総資産は期末の値。どちらかが欠ける年は nil。
    static func cashReturnOnAssets(_ year: FinancialsYear) -> Double? {
        guard let cfo = year.cfo, let assets = year.totalAssets, assets > 0 else { return nil }
        return cfo / assets * 100
    }

    private var hasData: Bool {
        years.contains { $0.cfo != nil || $0.capex != nil }
    }

    var body: some View {
        AnalysisCard(title: "キャッシュ創出力") {
            if hasData {
                returnPart
                cashFlowPart
                netCashPart
            } else {
                AnalysisNote(text: "営業CFと設備投資の開示がありません。")
            }
        }
    }

    @ViewBuilder private var returnPart: some View {
        if let latest = years.last(where: { Self.cashReturnOnAssets($0) != nil }) {
            heading("営業CF÷総資産")
            returnChart
            ChartLegend(items: [
                LegendItem(
                    title: "営業CF÷総資産",
                    color: ChartStyle.line,
                    shape: .line,
                    detail: "\(Format.percent(Self.cashReturnOnAssets(latest), digits: 1))（\(Format.fy(latest.fyEnd))）")
            ])
            AnalysisExplainerNote(
                title: "営業CF÷総資産",
                text: "持っている資産全体から、本業でどれだけ現金が入ったかです。資産を膨らませずに現金を生むほど高くなります。運転資本の増減で年ごとに振れ、設備の重い業種ほど高く出やすい点に注意してください。")
        }
    }

    @ViewBuilder private var cashFlowPart: some View {
        heading("営業CFとフリーCF")
        CapexFreeCashFlowChart(years: years, currency: currency)
        cashFlowLegend
        AnalysisNote(text: "フリーCF＝営業CF−設備投資−リース返済（財務CF）。財務CFにリース返済の行が無い会社は0として引きます。")
    }

    @ViewBuilder private var netCashPart: some View {
        if let latest = years.last(where: { $0.netCash != nil }), let netCash = latest.netCash {
            heading("ネットキャッシュ")
            netCashChart
            ChartLegend(items: [
                LegendItem(
                    title: "ネットキャッシュ",
                    color: Theme.growthTint,
                    shape: .line,
                    detail: "\(Format.autoYen(netCash, currency: currency))（\(Format.fy(latest.fyEnd))）")
            ])
            AnalysisExplainerNote(
                title: "ネットキャッシュ",
                text: "現金から有利子負債を引いた金額です。プラスなら手元の現金で借金を全部返せます。マイナスは借り入れが上回る状態で、投資が先行している場合もあります。")
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cashFlowLegend: some View {
        let unit = Format.commonScale(for: CapexFreeCashFlowChart.extremes(years), currency: currency)?.unit
        return CapexLegendFlow {
            CapexLegendItem(title: "営業CF", color: CapexFreeCashFlowChart.cashFlowColor)
            CapexLegendItem(title: "フリーCF", color: CapexFreeCashFlowChart.freeCashFlowColor)
            if let unit, !unit.isEmpty {
                Text("単位：\(unit)")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    private var returnChart: some View {
        let values: [Double] = years.compactMap(Self.cashReturnOnAssets)
        let ticks: [Double] = ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
        return CashLineChart(
            name: "営業CF÷総資産",
            points: ChartMath.linePoints(years, value: Self.cashReturnOnAssets),
            labels: years.map { Format.fy($0.fyEnd) },
            ticks: ticks,
            color: ChartStyle.line,
            axisText: { Format.percent($0, digits: $0 == $0.rounded() ? 0 : 1) },
            valueText: { Format.percent($0, digits: 1) })
    }

    private var netCashChart: some View {
        let values: [Double] = years.compactMap(\.netCash)
        let ticks: [Double] = ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
        let scale = Format.commonScale(for: values, currency: currency)
        let currency = self.currency
        return CashLineChart(
            name: "ネットキャッシュ",
            points: ChartMath.linePoints(years, value: \.netCash),
            labels: years.map { Format.fy($0.fyEnd) },
            ticks: ticks,
            color: Theme.growthTint,
            axisText: { number in scale.map { Format.scaledYen(number, scale: $0) } ?? Format.autoYen(number) },
            valueText: { Format.autoYen($0, currency: currency) })
    }
}

/// キャッシュ創出力の折れ線 1 本。目安の線は引かず、0 の線だけ引く。
private struct CashLineChart: View {
    var name: String
    var points: [LinePoint]
    var labels: [String]
    var ticks: [Double]
    var color: Color
    var axisText: (Double) -> String
    var valueText: (Double) -> String

    private var domain: ClosedRange<Double> {
        let lower: Double = ticks.first ?? 0
        let upper: Double = ticks.last ?? 0
        return lower...(upper > lower ? upper : lower + 1)
    }

    var body: some View {
        Chart {
            ForEach(points) { point in
                marks(point)
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(ChartStyle.zeroLineStroke)
        }
        .chartXScale(domain: labels)
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: ticks) { value in
                AxisGridLine(stroke: ChartStyle.grid)
                    .foregroundStyle(ChartStyle.gridColor)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(axisText(number))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: ChartStyle.height)
    }

    @ChartContentBuilder private func marks(_ point: LinePoint) -> some ChartContent {
        let series: String = "cash-\(point.run)"
        LineMark(x: .value("年度", point.label), y: .value("値", point.value), series: .value("線", series))
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 2.5))
        PointMark(x: .value("年度", point.label), y: .value("値", point.value))
            .foregroundStyle(color)
            .symbolSize(40)
            .accessibilityLabel("\(point.label) \(name)")
            .accessibilityValue(valueText(point.value))
    }
}

private struct CapexLegendItem: View {
    var title: String
    var color: Color

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 折り返して並べる凡例。
private struct CapexLegendFlow: Layout {
    var spacing: CGFloat = 14
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: .unspecified)
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        var y: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = current.indices.isEmpty ? 0 : spacing
            if !current.indices.isEmpty, current.width + extra + size.width > width {
                rows.append(current)
                y += current.height + rowSpacing
                current = Row(y: y)
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

private struct CapexFreeCashFlowChart: View {
    var years: [FinancialsYear]
    var currency: String?

    static let cashFlowColor = ChartStyle.secondaryBar
    static let freeCashFlowColor = ChartStyle.line

    private static let axisWidth: CGFloat = 40
    private static let axisGap: CGFloat = 6
    private static let verticalInset: CGFloat = 7
    private static let plotHeight: CGFloat = 170
    private static let barWidth: CGFloat = 16
    private static let barGap: CGFloat = 3

    /// 目盛り・単位を決める値（営業CF・フリーCF）。
    static func extremes(_ years: [FinancialsYear]) -> [Double] {
        years.flatMap { year -> [Double] in
            [year.cfo, year.freeCashFlow].compactMap { $0 }
        }
    }

    private var ticks: [Double] {
        let values = Self.extremes(years)
        return NiceTicks.make(lower: values.min() ?? 0, upper: values.max() ?? 0, count: 4)
    }

    private var scale: Format.YenScale? {
        Format.commonScale(for: Self.extremes(years), currency: currency)
    }

    var body: some View {
        VStack(spacing: 2) {
            canvas
                .frame(height: Self.plotHeight + Self.verticalInset * 2)
                .accessibilityElement()
                .accessibilityLabel("営業CFとフリーCFの棒グラフ")
                .accessibilityValue(accessibilityText)
            labels
        }
    }

    private var accessibilityText: String {
        years.compactMap { year in
            guard let fcf = year.freeCashFlow else { return nil }
            var parts = ["フリーCF \(Format.autoYen(fcf, currency: currency))"]
            if let cfo = year.cfo { parts.insert("営業CF \(Format.autoYen(cfo, currency: currency))", at: 0) }
            return "\(Format.fy(year.fyEnd)) " + parts.joined(separator: "、")
        }
        .joined(separator: "。")
    }

    private func centerX(_ index: Int, width: CGFloat) -> CGFloat {
        let left = Self.axisWidth + Self.axisGap
        return left + (width - left) * (CGFloat(index) + 0.5) / CGFloat(max(years.count, 1))
    }

    private var labels: some View {
        let years = self.years
        return Canvas { context, size in
            for (index, year) in years.enumerated() {
                context.draw(
                    Text(Format.fy(year.fyEnd)).font(.caption2).foregroundStyle(Theme.textMuted),
                    at: CGPoint(x: centerX(index, width: size.width), y: 0), anchor: .top)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    private var canvas: some View {
        let ticks = self.ticks
        let scale = self.scale
        let years = self.years
        return Canvas { context, size in
            guard let lower = ticks.first, let upper = ticks.last, upper > lower else { return }
            let top = Self.verticalInset
            let height = size.height - Self.verticalInset * 2
            func y(_ value: Double) -> CGFloat { top + height * CGFloat(1 - (value - lower) / (upper - lower)) }
            func rect(_ a: Double, _ b: Double, x: CGFloat) -> CGRect {
                let y1 = y(a)
                let y2 = y(b)
                return CGRect(x: x, y: min(y1, y2), width: Self.barWidth, height: max(abs(y2 - y1), 1))
            }

            for tick in ticks {
                var line = Path()
                line.move(to: CGPoint(x: Self.axisWidth + Self.axisGap, y: y(tick)))
                line.addLine(to: CGPoint(x: size.width, y: y(tick)))
                if tick == 0 {
                    context.stroke(line, with: .color(ChartStyle.zeroLine), lineWidth: 1)
                } else {
                    context.stroke(line, with: .color(ChartStyle.gridColor), style: ChartStyle.grid)
                }
                let text = scale.map { Format.scaledYen(tick, scale: $0) } ?? Format.autoYen(tick)
                var scaled = context
                let resolved = context.resolve(Text(text).font(.caption2).foregroundStyle(Theme.textMuted))
                let maxWidth = Self.axisWidth - 4
                let width = resolved.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity)).width
                if width > maxWidth, width > 0 {
                    scaled.translateBy(x: maxWidth, y: y(tick))
                    scaled.scaleBy(x: maxWidth / width, y: maxWidth / width)
                    scaled.draw(resolved, at: .zero, anchor: .trailing)
                } else {
                    context.draw(resolved, at: CGPoint(x: maxWidth, y: y(tick)), anchor: .trailing)
                }
            }

            for (index, year) in years.enumerated() {
                let center = centerX(index, width: size.width)
                let leftX = center - Self.barGap / 2 - Self.barWidth
                let rightX = center + Self.barGap / 2
                func fill(_ r: CGRect, _ color: Color) {
                    context.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(color))
                }

                // 左が営業CF、右がフリーCF（赤字なら 0 の下へ）。
                if let cfo = year.cfo { fill(rect(0, cfo, x: leftX), Self.cashFlowColor) }
                if let fcf = year.freeCashFlow { fill(rect(0, fcf, x: rightX), Self.freeCashFlowColor) }
            }
        }
    }
}

// MARK: - 財務の健全性

/// 財務の健全性で出す比率。事業会社は自己資本比率、銀行は CET1 比率か国内基準の比率、保険は ESR。
enum FinancialHealthKind {
    case business
    case bank
    case insurance

    init(sector: String?) {
        switch sector {
        case "銀行業": self = .bank
        case "保険業": self = .insurance
        default: self = .business
        }
    }

    /// そのカードの折れ線に使う値。
    func ratio(_ year: FinancialsYear) -> Double? {
        switch self {
        case .business: year.equityRatio ?? Format.equityRatio(year)
        case .bank: year.cet1Ratio ?? year.domesticCapitalRatio
        case .insurance: year.esr
        }
    }

    /// 比率の名前。銀行は、値が入っている側（国際統一基準は CET1、国内基準は連結自己資本比率）の名前にする。
    func ratioName(_ years: [FinancialsYear]) -> String {
        switch self {
        case .business: "自己資本比率"
        case .bank:
            years.contains { $0.cet1Ratio != nil } ? "CET1比率" : "自己資本比率（国内基準）"
        case .insurance: "ESR"
        }
    }

    var emptyMessage: String {
        switch self {
        case .business: "自己資本比率の開示がありません。"
        case .bank: "自己資本比率（CET1比率または国内基準の比率）は、まだ取り込めていません。"
        case .insurance: "ESR（経済価値ベースのソルベンシー比率）は、まだ取り込めていません。"
        }
    }
}

/// 財務の健全性。比率（自己資本比率・CET1 比率・ESR）の推移と、
/// 有利子負債が純利益の何年分かの推移を 2 枚の折れ線で出す。
struct FinancialHealthSection: View {
    var years: [FinancialsYear]
    var kind: FinancialHealthKind

    var body: some View {
        AnalysisCard(title: "財務の健全性") {
            ratioPart
            debtPart
        }
    }

    @ViewBuilder private var ratioPart: some View {
        if years.contains(where: { kind.ratio($0) != nil }) {
            chart
            let latest = years.last { kind.ratio($0) != nil }
            ChartLegend(items: [
                LegendItem(
                    title: kind.ratioName(years),
                    color: ChartStyle.line,
                    shape: .line,
                    detail: latest.map { "\(Format.percent(kind.ratio($0), digits: 1))（\(Format.fy($0.fyEnd))）" })
            ])
        } else {
            AnalysisNote(text: kind.emptyMessage)
        }
    }

    /// 有利子負債が、その年の純利益の何年分か。赤字の年と、どちらかが欠ける年は nil。
    static func debtYears(_ year: FinancialsYear) -> Double? {
        guard let debt = year.interestBearingDebt, let profit = year.netProfit, profit > 0 else { return nil }
        return debt / profit
    }

    /// 年数の表示。純利益が 0 以下の年は「赤字」、値が欠ける年は nil。
    static func debtYearsText(_ year: FinancialsYear) -> String? {
        guard year.interestBearingDebt != nil, let profit = year.netProfit else { return nil }
        guard let value = debtYears(year) else { return profit <= 0 ? "赤字" : nil }
        return Format.groupedNumber(value, fractionDigits: 1) + "年分"
    }

    @ViewBuilder private var debtPart: some View {
        if let latest = years.last(where: { Self.debtYearsText($0) != nil }) {
            Text("有利子負債は純利益の何年分か")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            debtChart
            ChartLegend(items: [
                LegendItem(
                    title: "有利子負債 ÷ 純利益",
                    color: Theme.growthTint,
                    shape: .line,
                    detail: Self.debtYearsText(latest).map { "\($0)（\(Format.fy(latest.fyEnd))）" })
            ])
            AnalysisExplainerNote(
                title: "有利子負債は純利益の何年分か",
                text: debtExplanation)
        }
    }

    private var debtExplanation: String {
        let base: String = "有利子負債が、その年の純利益の何年分にあたるかです。短いほど、稼ぎに対して借金が軽いことを示します。"
        return kind == .business ? base : base + "預金や保険契約の準備金は、有利子負債に含みません。"
    }

    private var debtChart: some View {
        let points: [LinePoint] = ChartMath.linePoints(years, value: Self.debtYears)
        let labels: [String] = years.map { Format.fy($0.fyEnd) }
        return Chart {
            ForEach(points) { point in
                debtMarks(point)
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(ChartStyle.zeroLineStroke)
        }
        .chartXScale(domain: labels)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: ChartStyle.grid)
                    .foregroundStyle(ChartStyle.gridColor)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(Self.axisYears(number))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: ChartStyle.height)
    }

    @ChartContentBuilder private func debtMarks(_ point: LinePoint) -> some ChartContent {
        let series: String = "debt-\(point.run)"
        let value: String = Format.groupedNumber(point.value, fractionDigits: 1) + "年分"
        LineMark(x: .value("年度", point.label), y: .value("年数", point.value), series: .value("線", series))
            .foregroundStyle(Theme.growthTint)
            .lineStyle(StrokeStyle(lineWidth: 2.5))
        PointMark(x: .value("年度", point.label), y: .value("年数", point.value))
            .foregroundStyle(Theme.growthTint)
            .symbolSize(40)
            .accessibilityLabel("\(point.label) 有利子負債は純利益の何年分か")
            .accessibilityValue(value)
    }

    private static func axisYears(_ number: Double) -> String {
        let digits: Int = number == number.rounded() ? 0 : 1
        return Format.groupedNumber(number, fractionDigits: digits) + "年"
    }

    private var points: [(id: String, label: String, value: Double, run: Int)] {
        var run = 0
        var result: [(id: String, label: String, value: Double, run: Int)] = []
        for year in years {
            guard let value = kind.ratio(year) else {
                run += 1
                continue
            }
            result.append((year.id, Format.fy(year.fyEnd), value, run))
        }
        return result
    }

    private var ticks: [Double] {
        var values: [Double] = years.compactMap { kind.ratio($0) }
        if let minimum = regulatoryMinimum { values.append(minimum) }
        return NiceTicks.make(lower: values.min() ?? 0, upper: upper ?? (values.max() ?? 0), count: 4)
            .filter { upper == nil || $0 <= upper! }
    }

    /// 事業会社の自己資本比率は最大 100%。銀行（CET1）・保険（ESR）は値に合わせる。
    private var upper: Double? { kind == .business ? 100 : nil }

    /// 銀行の規制上の最低比率（CET1 は 4.5%、国内基準は 4%）。規制の線があるのはこの比率だけで、ほかは引かない。
    private var regulatoryMinimum: Double? {
        guard kind == .bank else { return nil }
        return years.contains { $0.cet1Ratio != nil } ? 4.5 : 4
    }

    private func plotted(_ value: Double) -> Double {
        upper.map { min(value, $0) } ?? value
    }

    private var chart: some View {
        let ticks = self.ticks
        let name = kind.ratioName(years)
        return Chart {
            ForEach(points, id: \.id) { point in
                PointMark(x: .value("年度", point.label), y: .value("比率", plotted(point.value)))
                    .foregroundStyle(ChartStyle.line)
                    .symbolSize(40)
                    .accessibilityLabel("\(point.label) \(name)")
                    .accessibilityValue(Format.percent(point.value, digits: 1))
            }
            if let minimum = regulatoryMinimum {
                RuleMark(y: .value("規制の最低", minimum))
                    .foregroundStyle(Theme.textMuted)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .accessibilityLabel("規制の最低")
                    .accessibilityValue(Format.percent(minimum, digits: 1))
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(ChartStyle.zeroLineStroke)
        }
        .chartXScale(domain: years.map { Format.fy($0.fyEnd) })
        .chartYScale(domain: (ticks.first ?? 0)...(upper ?? max(ticks.last ?? 1, 1)))
        .chartBackground { proxy in
            // 線と 0% の間を塗る。面と線は同じ曲線から自前で描き、縁を線に重ねる。
            CurveFillLayer(
                proxy: proxy,
                runs: points.map { CurveSample(run: $0.run, label: $0.label, value: plotted($0.value)) },
                color: ChartStyle.line,
                lineWidth: 2.5)
        }
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: ticks) { value in
                AxisGridLine(stroke: ChartStyle.grid)
                    .foregroundStyle(ChartStyle.gridColor)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(Format.percent(number, digits: 0))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: ChartStyle.height)
    }
}

// MARK: - 数値の表

extension AnalysisTableRows {
    /// キャッシュ創出力。営業CFからフリーCFまでは同じ単位にそろえる。リース返済の行が無い会社は 0。
    var cashPower: [AnalysisTableRow] {
        let scale = commonScale(\.cfo, \.depreciation, \.capex, \.leaseRepayment, \.freeCashFlow)
        return [
            percent("営業CF÷総資産") { CashPowerSection.cashReturnOnAssets($0) },
            amount("営業CF", scale: scale) { $0.cfo },
            amount("減価償却費", scale: scale) { $0.depreciation },
            amount("設備投資", scale: scale) { $0.capex },
            amount("リース返済", scale: scale) { $0.capex == nil ? nil : $0.leaseRepaymentForFreeCF },
            amount("フリーCF", scale: scale) { $0.freeCashFlow },
            amount("ネットキャッシュ") { $0.netCash },
        ]
    }

    /// 財務の健全性。比率と、有利子負債が純利益の何年分か。
    func financialHealth(kind: FinancialHealthKind) -> [AnalysisTableRow] {
        let ratio = AnalysisTableRow(kind.ratioName(years), unit: "%") {
            Format.percent(kind.ratio($0), includeUnit: false)
        }
        let debtYears = AnalysisTableRow("有利子負債÷純利益", unit: "年") { year in
            guard let value = FinancialHealthSection.debtYears(year) else {
                return (year.netProfit ?? 1) <= 0 ? "赤字" : "—"
            }
            return Format.groupedNumber(value, fractionDigits: 1)
        }
        return [ratio, debtYears]
    }
}
