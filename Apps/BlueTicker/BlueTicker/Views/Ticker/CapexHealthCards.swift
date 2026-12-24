import Charts
import SwiftUI

// 結果画面の 7 枚目（設備投資とフリーCF）と 8 枚目（財務の健全性）。9 枚目は従業員数。

// MARK: - フリーCF

extension FinancialsYear {
    /// フリーCFの引き算に使うリース返済。財務CFにリース返済の行が無い会社は 0（行があれば会計基準を問わず引く）。
    var leaseRepaymentForFreeCF: Double { leaseRepayment ?? 0 }

    /// フリーCF ＝ 営業CF − 設備投資 − リース返済（財務CF）。営業CFか設備投資が無い年は nil。
    var freeCashFlow: Double? {
        guard let cfo, let capex else { return nil }
        return cfo - capex - leaseRepaymentForFreeCF
    }
}

/// 設備投資とフリーCF。2 列の積み上げ棒を年度ごとに並べる。
/// 左の列は営業CF（太枠）。内訳をオンにすると、減価償却費が一番下に入る。
/// 右の列は、下から設備投資・リース返済（財務CF）・フリーCF。既定は営業CFとフリーCFだけ。
/// 営業CFの枠を越える分も同じ色で積む（斜線にしない）。内訳のオン・オフで、凡例・グラフの大きさ・目盛りは変えない。
struct CapexFreeCashFlowSection: View {
    var years: [FinancialsYear]
    var currency: String?
    @State private var showsDetail = false

    private var hasData: Bool {
        years.contains { $0.cfo != nil || $0.capex != nil }
    }

    var body: some View {
        AnalysisCard(title: "設備投資とフリーCF", accessory: AnyView(detailToggle)) {
            if hasData {
                CapexFreeCashFlowChart(years: years, currency: currency, showsDetail: showsDetail)
                // 凡例は 2 行ぶんの高さを常に取り、オン・オフでカードの高さが変わらないようにする。
                legend
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
                AnalysisNote(text: "フリーCF＝営業CF−設備投資−リース返済（財務CF）。財務CFにリース返済の行が無い会社は0として引きます。")
            } else {
                AnalysisNote(text: "営業CFと設備投資の開示がありません。")
            }
        }
    }

    private var detailToggle: some View {
        HStack(spacing: 8) {
            Text("内訳")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textMuted)
            Toggle("内訳を表示", isOn: $showsDetail)
                .labelsHidden()
                .tint(ChartStyle.line)
        }
    }

    private var legend: some View {
        let unit = Format.commonScale(for: CapexFreeCashFlowChart.extremes(years), currency: currency)?.unit
        return CapexLegendFlow {
            // 内訳がオフでも項目は消さず、グラフに出ていない項目は暗く出す（凡例の大きさを変えない）。
            CapexLegendItem(title: "営業CF（太枠）", style: showsDetail ? .outline : .outlineFilled)
            CapexLegendItem(
                title: "減価償却費", style: .fill(CapexFreeCashFlowChart.depreciationColor), dimmed: !showsDetail)
            CapexLegendItem(title: "設備投資", style: .fill(CapexFreeCashFlowChart.capexColor), dimmed: !showsDetail)
            CapexLegendItem(
                title: "リース返済（財務CF）", style: .fill(CapexFreeCashFlowChart.leaseColor), dimmed: !showsDetail)
            CapexLegendItem(title: "フリーCF", style: .fill(CapexFreeCashFlowChart.freeCashFlowColor))
            if let unit, !unit.isEmpty {
                Text("単位：\(unit)")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }
}

private struct CapexLegendItem: View {
    enum Style {
        case fill(Color)
        /// 太枠だけ（内訳の営業CF。中は減価償却費が入る）。
        case outline
        /// 太枠と薄い塗り（既定の営業CF）。
        case outlineFilled
    }

    var title: String
    var style: Style
    /// グラフに出ていない項目。色合いを少し暗くする。
    var dimmed = false

    var body: some View {
        HStack(spacing: 5) {
            switch style {
            case .fill(let color):
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            case .outline:
                RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.text, lineWidth: 2).frame(width: 10, height: 12)
            case .outlineFilled:
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.text.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.text, lineWidth: 2))
                    .frame(width: 10, height: 12)
            }
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
        }
        .opacity(dimmed ? 0.4 : 1)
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
    var showsDetail: Bool

    static let depreciationColor = Color(red: 0.98, green: 0.62, blue: 0.25)
    static let capexColor = ChartStyle.secondaryBar
    static let leaseColor = Color(red: 0.62, green: 0.62, blue: 0.66)
    static let freeCashFlowColor = ChartStyle.line

    private static let axisWidth: CGFloat = 40
    private static let axisGap: CGFloat = 6
    private static let verticalInset: CGFloat = 7
    private static let plotHeight: CGFloat = 170
    private static let barWidth: CGFloat = 16
    private static let barGap: CGFloat = 3
    private static let outlineWidth: CGFloat = 2

    /// 内訳のオン・オフに関わらず、目盛り・単位を決める値（営業CF・減価償却費・右の列の積み上げの両端）。
    static func extremes(_ years: [FinancialsYear]) -> [Double] {
        years.flatMap { year -> [Double] in
            var values: [Double] = []
            if let cfo = year.cfo { values.append(cfo) }
            if let dep = year.depreciation { values.append(dep) }
            if let capex = year.capex {
                values.append(capex + year.leaseRepaymentForFreeCF + max(year.freeCashFlow ?? 0, 0))
            }
            if let fcf = year.freeCashFlow { values.append(fcf) }
            return values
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
        let showsDetail = self.showsDetail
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

                // 左: 営業CF（太枠）。内訳オンなら減価償却費が一番下。枠を越える分も同じ色で描く。
                if let cfo = year.cfo {
                    let frame = rect(0, cfo, x: leftX)
                    if showsDetail {
                        if let dep = year.depreciation {
                            fill(rect(0, dep, x: leftX), Self.depreciationColor)
                        }
                    } else {
                        fill(frame, Theme.text.opacity(0.18))
                    }
                    context.stroke(
                        Path(roundedRect: frame.insetBy(dx: Self.outlineWidth / 2, dy: Self.outlineWidth / 2), cornerRadius: 2),
                        with: .color(Theme.text), lineWidth: Self.outlineWidth)
                } else if showsDetail, let dep = year.depreciation {
                    fill(rect(0, dep, x: leftX), Self.depreciationColor)
                }

                // 右: 下から設備投資・リース返済・フリーCF。フリーCFが負なら 0 の下へ。
                guard let capex = year.capex else { continue }
                let lease = year.leaseRepaymentForFreeCF
                if showsDetail {
                    fill(rect(0, capex, x: rightX), Self.capexColor)
                    if lease > 0 { fill(rect(capex, capex + lease, x: rightX), Self.leaseColor) }
                    if let fcf = year.freeCashFlow {
                        fill(fcf >= 0 ? rect(capex + lease, capex + lease + fcf, x: rightX) : rect(0, fcf, x: rightX),
                             Self.freeCashFlowColor)
                    }
                } else if let fcf = year.freeCashFlow {
                    fill(rect(0, fcf, x: rightX), Self.freeCashFlowColor)
                }
            }
        }
    }
}

// MARK: - 財務の健全性

/// 財務の健全性で出す比率。事業会社は自己資本比率とネットキャッシュ、銀行は CET1 比率か国内基準の比率、保険は ESR。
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
    var currency: String?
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
            if kind == .business, let year = years.last(where: { $0.netCash != nil }), let netCash = year.netCash {
                HStack(spacing: 5) {
                    Text("ネットキャッシュ")
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                    Text(Format.autoYen(netCash, currency: currency))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.text)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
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
    /// 設備投資とフリーCF。金額は同じ単位にそろえる。リース返済の行が無い会社は 0。
    var capexFreeCashFlow: [AnalysisTableRow] {
        let scale = commonScale(\.cfo, \.depreciation, \.capex, \.leaseRepayment, \.freeCashFlow)
        return [
            amount("営業CF", scale: scale) { $0.cfo },
            amount("減価償却費", scale: scale) { $0.depreciation },
            amount("設備投資", scale: scale) { $0.capex },
            amount("リース返済", scale: scale) { $0.capex == nil ? nil : $0.leaseRepaymentForFreeCF },
            amount("フリーCF", scale: scale) { $0.freeCashFlow },
        ]
    }

    /// 財務の健全性。比率と、有利子負債が純利益の何年分か。事業会社はネットキャッシュも出す。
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
        switch kind {
        case .business: return [ratio, debtYears, amount("ネットキャッシュ") { $0.netCash }]
        case .bank, .insurance: return [ratio, debtYears]
        }
    }
}
