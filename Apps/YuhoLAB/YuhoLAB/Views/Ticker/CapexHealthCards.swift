import Charts
import SwiftUI

// 結果画面の 7 枚目（財務の健全性。比率の最新と 5 年平均、フリーCFとネットキャッシュ）。8 枚目は従業員数。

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

// MARK: - 財務の健全性

/// 財務の健全性で出す内容。事業会社は自己資本比率とフリーCF・ネットキャッシュ、銀行は CET1 比率か国内基準の比率と
/// 預貸率・預金・貸出金、保険は ESR、証券は自己資本比率。
enum FinancialHealthKind {
    case business
    case bank
    case insurance
    case securities

    init(sector: String?) {
        switch sector {
        case "銀行業": self = .bank
        case "保険業": self = .insurance
        case "証券、商品先物取引業": self = .securities
        default: self = .business
        }
    }

    /// フリーCFとネットキャッシュを出すか。銀行・保険・証券は、営業CFが預金や保険料などの出入りで振れるので出さない。
    var showsCashFlow: Bool { self == .business }

    /// 数値の表に出す行があるか（保険・証券は比率だけなので表を付けない）。
    var hasNumberTable: Bool { self == .business || self == .bank }

    /// カードの比率の値。
    func ratio(_ year: FinancialsYear) -> Double? {
        switch self {
        case .business, .securities: year.equityRatio ?? Format.equityRatio(year)
        case .bank: year.cet1Ratio ?? year.domesticCapitalRatio
        case .insurance: year.esr
        }
    }

    /// 比率の名前。銀行は、値が入っている側（国際統一基準は CET1、国内基準は連結自己資本比率）の名前にする。
    func ratioName(_ years: [FinancialsYear]) -> String {
        switch self {
        case .business, .securities: "自己資本比率"
        case .bank:
            years.contains { $0.cet1Ratio != nil } ? "中核の自己資本比率（CET1）" : "自己資本比率（国内基準）"
        case .insurance: "保険会社の支払い余力（ESR）"
        }
    }

    var emptyMessage: String {
        switch self {
        case .business, .securities: "自己資本比率の開示がありません。"
        case .bank: "中核の自己資本比率（CET1）や国内基準の自己資本比率は、まだ取り込めていません。"
        case .insurance: "保険会社の支払い余力（ESR）は、まだ取り込めていません。"
        }
    }
}

/// 比率の最新の値と、直近 5 年（値のある年だけ）の平均。
struct RatioSummary {
    var latest: Double
    var latestYear: FinancialsYear
    var average: Double
    /// 平均に使った年数。
    var count: Int

    init?(_ years: [FinancialsYear], value: (FinancialsYear) -> Double?) {
        let found = years.compactMap { year in value(year).map { (year, $0) } }.suffix(5)
        guard let last = found.last else { return nil }
        latest = last.1
        latestYear = last.0
        count = found.count
        average = found.reduce(0) { $0 + $1.1 } / Double(found.count)
    }
}

extension FinancialsYear {
    /// 預貸率（％）＝ 貸出金 ÷（預金 ＋ 譲渡性預金）。
    var loanToDepositRatio: Double? {
        guard let loans, let deposits, deposits > 0 else { return nil }
        return loans / deposits * 100
    }
}

/// 財務の健全性。比率（自己資本比率・CET1 比率・ESR）は推移を出さず最新と 5 年平均だけ。
/// 事業会社はその下にフリーCF（棒）とネットキャッシュ（線）、銀行は預貸率と預金・貸出金の棒を出す。
/// `years` は古い順。
struct FinancialHealthSection: View {
    var years: [FinancialsYear]
    var kind: FinancialHealthKind
    var currency: String?
    @Environment(\.chartColumnLeading) private var columnLeading
    @Environment(\.shortCharts) private var short

    var body: some View {
        AnalysisCard(title: "財務の健全性") {
            ratioPart
            if kind.showsCashFlow { cashFlowPart }
            if kind == .bank { bankPart }
        }
    }

    @ViewBuilder private var ratioPart: some View {
        if let summary = RatioSummary(years, value: kind.ratio) {
            RatioTiles(title: kind.ratioName(years), summary: summary)
            if let minimum = regulatoryMinimum {
                let text = "規制の最低 \(Format.percent(minimum, digits: 1))"
                if short {
                    // 右の欄の比率の下に出す。
                    Color.clear.frame(height: 0)
                        .preference(key: StorySideItemsKey.self, value: [StorySideItem(title: text)])
                } else {
                    AnalysisNote(text: text)
                }
            }
        } else {
            AnalysisNote(text: kind.emptyMessage)
        }
    }

    /// 銀行の規制上の最低比率（CET1 は 4.5%、国内基準は 4%）。
    private var regulatoryMinimum: Double? {
        guard kind == .bank else { return nil }
        return years.contains { $0.cet1Ratio != nil } ? 4.5 : 4
    }

    // MARK: 事業会社

    @ViewBuilder private var cashFlowPart: some View {
        if years.contains(where: { $0.freeCashFlow != nil || $0.netCash != nil }) {
            let chart = cashChart
            chart
            chart.legend
            if columnLeading == nil && !short { notes }
        } else {
            AnalysisNote(text: "営業CFと設備投資の開示がありません。")
        }
    }

    /// グラフの指標の説明。
    @ViewBuilder var notes: some View {
        if kind.showsCashFlow, years.contains(where: { $0.freeCashFlow != nil || $0.netCash != nil }) {
            if years.contains(where: { $0.freeCashFlow != nil }) {
                AnalysisExplainerNote(
                    title: "フリーCF",
                    text: "営業CFから設備投資とリース返済（財務CF）を引いた金額です。")
            }
            if years.contains(where: { $0.netCash != nil }) {
                AnalysisExplainerNote(
                    title: "ネットキャッシュ",
                    text: "期末の現金から有利子負債を引いた金額です。マイナスは借り入れが上回る状態です。")
            }
        }
        if kind == .bank, years.contains(where: { $0.loans != nil || $0.deposits != nil }) {
            AnalysisExplainerNote(title: "預貸率", text: "預かった預金のうち、貸し出している割合です。")
        }
    }

    private var cashChart: BarLineChart {
        // フリーCF が 1 年も無い会社は、棒も凡例も出さない（null は 0 と違う）。
        BarLineChart(
            years: years, currency: currency,
            bars: years.contains { $0.freeCashFlow != nil }
                ? [.init(title: "フリーCF", color: ChartStyle.line, value: \.freeCashFlow)] : [],
            line: years.contains { $0.netCash != nil }
                ? .init(title: "ネットキャッシュ（期末）", color: Theme.growthTint, value: \.netCash)
                : nil,
            accessibilityLabel: years.contains { $0.freeCashFlow != nil }
                ? "フリーCFの棒と、ネットキャッシュの折れ線のグラフ" : "ネットキャッシュの折れ線のグラフ")
    }

    // MARK: 銀行

    @ViewBuilder private var bankPart: some View {
        if let summary = RatioSummary(years, value: \.loanToDepositRatio) {
            RatioTiles(title: "預貸率", summary: summary)
        }
        if years.contains(where: { $0.loans != nil || $0.deposits != nil }) {
            let chart = bankChart
            chart
            chart.legend
            if columnLeading == nil && !short { notes }
        }
    }

    private var bankChart: BarLineChart {
        BarLineChart(
            years: years, currency: currency,
            bars: [
                .init(title: "預金（譲渡性預金を含む）", color: ChartStyle.secondaryBar, value: \.deposits),
                .init(title: "貸出金", color: ChartStyle.line, value: \.loans),
            ],
            line: nil,
            accessibilityLabel: "預金と貸出金の棒のグラフ")
    }
}

/// 比率の「最新」と「N年平均」を横に並べる。値のある年が 1 年だけなら平均は出さない。
private struct RatioTiles: View {
    var title: String
    var summary: RatioSummary
    @Environment(\.shortCharts) private var short

    var body: some View {
        if short {
            // 右の欄に出すので、ここには描かない。
            Color.clear.frame(height: 0).preference(key: StorySideItemsKey.self, value: sideItems)
        } else {
            tiles
        }
    }

    private var sideItems: [StorySideItem] {
        var items = [
            StorySideItem(
                title: title, color: nil,
                value: "\(Format.percent(summary.latest))（\(Format.fy(summary.latestYear.fyEnd))）")
        ]
        if summary.count > 1 {
            items.append(
                StorySideItem(title: "\(summary.count)年平均", color: nil, value: Format.percent(summary.average)))
        }
        return items
    }

    private var tiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
            HStack(spacing: 10) {
                tile("最新（\(Format.fy(summary.latestYear.fyEnd))）", summary.latest)
                if summary.count > 1 {
                    tile("\(summary.count)年平均", summary.average)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile(_ label: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
            Text(Format.percent(value))
                .font(.title.bold().monospacedDigit())
                .foregroundStyle(value < 0 ? Theme.negative : Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.textMuted.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// 年ごとの棒（1〜2 本）に、任意の折れ線を重ねる。目盛りは棒と線で共通。棒はマイナスなら赤で 0 の下へ出す。
private struct BarLineChart: View {
    struct Series {
        var title: String
        var color: Color
        var value: (FinancialsYear) -> Double?
    }

    var years: [FinancialsYear]
    var currency: String?
    var bars: [Series]
    var line: Series?
    var accessibilityLabel: String
    @Environment(\.chartColumnLeading) private var columnLeading
    @Environment(\.shortCharts) private var short
    @Environment(\.chartPeerYears) private var peerYears

    private static let axisGap: CGFloat = 6
    private static let verticalInset: CGFloat = 7
    private static let barGap: CGFloat = 3

    private var barWidth: CGFloat { bars.count > 1 ? 16 : 22 }
    private var plotHeight: CGFloat { short ? 210 : (columnLeading == nil ? 170 : 120) }

    private var series: [Series] { bars + (line.map { [$0] } ?? []) }

    /// 目盛り・単位を決める値。
    private var extremes: [Double] {
        (years + peerYears).flatMap { year in series.compactMap { $0.value(year) } }
    }

    private var axis: Format.YenAxis {
        Format.yenAxis(extremes, currency: currency)
    }

    var legend: ChartLegend {
        let axis = self.axis
        let amount: (Double) -> String = { axis.text($0) }
        var items = bars.map {
            LegendItem(
                title: $0.title, color: $0.color, shape: .bar,
                detail: LegendItem.latestDetail(years, value: $0.value, format: amount))
        }
        if let line {
            items.append(LegendItem(
                title: line.title, color: line.color, shape: .line,
                detail: LegendItem.latestDetail(years, value: line.value, format: amount)))
        }
        return ChartLegend(items: items)
    }

    var body: some View {
        VStack(spacing: 2) {
            canvas
                .frame(height: plotHeight + Self.verticalInset * 2)
                .accessibilityElement()
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(accessibilityText)
            labels
        }
    }

    private var accessibilityText: String {
        years.compactMap { year in
            let parts = series.compactMap { item in
                item.value(year).map { "\(item.title) \(Format.autoYen($0, currency: currency))" }
            }
            guard !parts.isEmpty else { return nil }
            return "\(Format.fy(year.fyEnd)) " + parts.joined(separator: "、")
        }
        .joined(separator: "。")
    }

    private var axisWidth: CGFloat {
        if let columnLeading { return columnLeading - Self.axisGap }
        let axis = self.axis
        return AxisText.width(axis.ticks.map { axis.label($0) })
    }

    private func centerX(_ index: Int, width: CGFloat) -> CGFloat {
        let left = axisWidth + Self.axisGap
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
        let axis = self.axis
        let ticks = axis.ticks
        let years = self.years
        let axisWidth = self.axisWidth
        let barWidth = self.barWidth
        let groupWidth = barWidth * CGFloat(bars.count) + Self.barGap * CGFloat(max(bars.count - 1, 0))
        return Canvas { context, size in
            guard let lower = ticks.first, let upper = ticks.last, upper > lower else { return }
            let top = Self.verticalInset
            let height = size.height - Self.verticalInset * 2
            func y(_ value: Double) -> CGFloat { top + height * CGFloat(1 - (value - lower) / (upper - lower)) }

            for tick in ticks {
                var grid = Path()
                grid.move(to: CGPoint(x: axisWidth + Self.axisGap, y: y(tick)))
                grid.addLine(to: CGPoint(x: size.width, y: y(tick)))
                if tick == 0 {
                    context.stroke(grid, with: .color(ChartStyle.zeroLine), lineWidth: 1)
                } else {
                    context.stroke(grid, with: .color(ChartStyle.gridColor), style: ChartStyle.grid)
                }
                context.draw(
                    Text(axis.label(tick)).font(.caption2).foregroundStyle(Theme.textMuted),
                    at: CGPoint(x: axisWidth - 4, y: y(tick)), anchor: .trailing)
            }

            for (index, year) in years.enumerated() {
                var x = centerX(index, width: size.width) - groupWidth / 2
                for bar in bars {
                    if let value = bar.value(year) {
                        let zero = y(0)
                        let end = y(value)
                        let rect = CGRect(x: x, y: min(zero, end), width: barWidth, height: max(abs(end - zero), 1))
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: 2),
                            with: .color(value < 0 ? Theme.negative : bar.color))
                    }
                    x += barWidth + Self.barGap
                }
            }

            // 折れ線は棒の上に重ねる。値の無い年で線を切る。
            guard let line else { return }
            var runs: [[CGPoint]] = [[]]
            for (index, year) in years.enumerated() {
                guard let value = line.value(year) else {
                    runs.append([])
                    continue
                }
                runs[runs.count - 1].append(CGPoint(x: centerX(index, width: size.width), y: y(value)))
            }
            var path = Path()
            for run in runs { path.addPath(Path.monotone(run)) }
            context.stroke(path, with: .color(line.color), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
            for point in runs.flatMap({ $0 }) {
                let dot = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: dot), with: .color(line.color))
            }
        }
    }
}

// MARK: - 数値の表

extension AnalysisTableRows {
    /// 財務の健全性。事業会社はフリーCFとネットキャッシュ、銀行は預金と貸出金。比率は推移を出さないので表に入れない。
    func financialHealth(kind: FinancialHealthKind) -> [AnalysisTableRow] {
        switch kind {
        case .business:
            let scale = commonScale(\.freeCashFlow, \.netCash)
            return [
                amount("フリーCF", scale: scale) { $0.freeCashFlow },
                amount("ネットキャッシュ", scale: scale) { $0.netCash },
            ]
        case .bank:
            let scale = commonScale(\.deposits, \.loans)
            return [
                amount("預金", scale: scale) { $0.deposits },
                amount("貸出金", scale: scale) { $0.loans },
            ]
        case .insurance, .securities:
            return []
        }
    }
}
