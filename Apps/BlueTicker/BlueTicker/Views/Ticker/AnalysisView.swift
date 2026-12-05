import Charts
import SwiftUI

/// 銘柄の分析結果。業績・収益構造・セグメント・地域・資本効率・資金配分・労働生産性を縦に並べ、スクロールで見る。
/// 入力は Waterfall（`/waterfall`）。Summary の水準値に前年差を足した上位集合なので 1 本で足りる。
/// 分析カードの並べ方。`.single` が現行（縦 1 列）。大画面だけ他を使う。
enum AnalysisLayout {
    case single
    /// 2 列。左右に高さが偏りにくい組み合わせで振り分ける。
    case twoColumn
    /// 収益構造のウォーターフォールだけを広く出し、右に要因の式と意味を常時出す。
    case waterfall
}

struct AnalysisView: View {
    var code: String
    var layout: AnalysisLayout = .single
    /// 本文の先頭に置く見出し（compact の銘柄画面）。
    var header: AnyView? = nil
    @State private var response: FinancialsResponse?
    @State private var errorMessage: String?
    @State private var breakdown: BreakdownModel?

    var body: some View {
        Group {
            if let response {
                content(response)
            } else if let errorMessage {
                TickerStubView(title: "分析", detail: errorMessage)
            } else {
                ProgressView()
                    .tint(Theme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: code) {
            response = nil
            errorMessage = nil
            await load()
        }
        // 内訳カードは財務データとは別に取る。失敗してもカードを出さないだけ。
        .task(id: code) {
            breakdown = nil
            await BreakdownModel.load(code: code) { breakdown = $0 }
        }
    }

    private func content(_ response: FinancialsResponse) -> some View {
        let years = Format.chronological(response.years)
        let currency = response.currency ?? Format.latestYear(response.years)?.currency
        return ScrollView {
            switch layout {
            case .single:
                VStack(spacing: Theme.cardContentInset) {
                    if let header { header }
                    PerformanceSection(years: years, currency: currency)
                    BusinessProfitSection(years: years, currency: currency)
                    BreakdownSections(model: breakdown)
                    CapitalEfficiencySection(years: years)
                    PerShareSection(years: years, currency: currency)
                    CashAllocationSection(years: years, currency: currency)
                    ProductivitySection(years: years, currency: currency)
                    RelationsCard(code: code)
                }
                .padding(Theme.cardContentInset)
            case .twoColumn:
                HStack(alignment: .top, spacing: Theme.cardContentInset) {
                    VStack(spacing: Theme.cardContentInset) {
                        PerformanceSection(years: years, currency: currency)
                        BreakdownSections(model: breakdown)
                        ProductivitySection(years: years, currency: currency)
                        RelationsCard(code: code)
                    }
                    VStack(spacing: Theme.cardContentInset) {
                        BusinessProfitSection(years: years, currency: currency)
                        CapitalEfficiencySection(years: years)
                        PerShareSection(years: years, currency: currency)
                        CashAllocationSection(years: years, currency: currency)
                    }
                }
                .padding(Theme.cardContentInset)
            case .waterfall:
                let b = FullCardBuilder(years: years, currency: currency)
                // 全画面: グラフ（左）と数値の表（右）を 1 枚のカードにまとめ、同じ幅のカードを縦に並べる。
                VStack(spacing: Theme.cardContentInset) {
                    b.mergedCard(
                        PerformanceSection(years: years, currency: currency),
                        rows: [
                            b.amountRow("売上高") { $0.sales },
                            b.amountRow("営業利益") { $0.operatingProfit },
                            b.amountRow("純利益") { $0.netProfit },
                        ])
                    b.mergedCard(
                        BusinessProfitSection(years: years, currency: currency),
                        rows: [
                            b.amountRow("事業利益") { $0.businessProfit },
                            b.percentRow("利益率") { $0.businessProfitMargin },
                            b.amountRow("前年差") { $0.businessProfitChange },
                            b.amountRow("売上要因") { $0.salesChangeImpact },
                            b.amountRow("利益率要因") { $0.grossMarginChangeImpact },
                            b.amountRow("販管費要因") { $0.sgaChangeImpact },
                        ])
                    BreakdownSections(model: breakdown)
                    b.mergedCard(
                        CapitalEfficiencySection(years: years),
                        rows: [
                            b.percentRow("ROE") { $0.roe },
                            b.percentRow("ROIC") { $0.roic },
                            b.percentRow("純利益率") { $0.netMargin },
                            b.timesRow("総資産回転率") { $0.assetTurnover },
                            b.timesRow("財務レバレッジ") { $0.financialLeverage },
                        ])
                    b.mergedCard(
                        PerShareSection(years: years, currency: currency),
                        rows: [
                            .init("EPS", unit: Format.currencyName(currency)) { year in
                                year.eps.map { Format.groupedNumber($0, fractionDigits: 2) } ?? "—"
                            },
                            .init("発行済株式数", unit: "") { year in
                                year.issuedShares.map { Format.sharesCount($0) } ?? "—"
                            },
                            b.percentRow("ROE") { $0.roe },
                        ])
                    b.mergedCard(
                        CashAllocationSection(years: years, currency: currency),
                        rows: [
                            b.amountRow("フリーCF") { $0.cfc },
                            b.amountRow("借入の増減") { $0.cfDebtChange },
                            b.amountRow("配当") { $0.cfDividendsParent },
                            b.amountRow("自己株式取得") { $0.cfBuyback },
                            b.amountRow("現金の増減") { $0.cfCashChange },
                            b.amountRow("ネットキャッシュ") { $0.netCash },
                        ],
                        tableExtra: {
                            // 借入・配当・自己株式取得の推移は、表の側（右）に置く。
                            if years.contains(where: { $0.cfDebtChange != nil || $0.cfDividendsParent != nil || $0.cfBuyback != nil }) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("借入・配当・自己株式取得の推移")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.text)
                                    FinancingTrendChart(years: years, currency: currency)
                                }
                            }
                        })
                    b.mergedCard(
                        ProductivitySection(years: years, currency: currency),
                        rows: [
                            .init("従業員数", unit: "人") { year in
                                year.employees.map { Format.groupedNumber(Double($0)) } ?? "—"
                            },
                            b.amountRow("1人あたり売上高") { year in
                                guard let sales = year.sales, let employees = year.employees, employees > 0 else { return nil }
                                return sales / Double(employees)
                            },
                        ])
                    RelationsCard(code: code)
                }
                .padding(Theme.cardContentInset)
            }
        }
        .scrollIndicators(.hidden)
        // 引っ張って、この会社の分析を端末のキャッシュ（最長 6 時間）に頼らず取り直す（失敗したら古い表示のまま）。
        .refreshable { await refresh() }
    }

    private func refresh() async {
        await APIClient.shared.invalidateCompanyCache(code: code)
        await load()
        await BreakdownModel.load(code: code) { breakdown = $0 }
    }

    private func load() async {
        if let cached = await APIClient.shared.cachedWaterfall(code: code) {
            response = cached
            errorMessage = nil
        }
        do {
            response = try await APIClient.shared.waterfall(code: code)
            errorMessage = nil
        } catch APIClientError.http(let status, let message) where status == 404 {
            response = nil
            errorMessage = message.isEmpty ? "財務データは未集計です" : message
        } catch {
            if response == nil {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// 全画面の合体カード（左=グラフ、右=数値の表）の組み立て。
private struct FullCardBuilder {
    var years: [FinancialsYear]
    var currency: String?

    /// 全画面の 1 枚。左にグラフ（既存のカード）、右に数値の表を、1 枚のカードにまとめる。
    func mergedCard<Chart: View, Extra: View>(
        _ chart: Chart, rows: [NumberTableCard.Row], @ViewBuilder tableExtra: () -> Extra = { EmptyView() }
    ) -> some View {
        let extra = tableExtra()
        return HStack(alignment: .top, spacing: 28) {
            chart
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 20) {
                NumberTableCard(years: years, rows: rows)
                extra
            }
            .frame(maxWidth: .infinity)
        }
        .environment(\.analysisCardChrome, false)
        .environment(\.analysisWide, true)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bltCardSurface()
    }

    func amountRow(_ label: String, _ value: @escaping (FinancialsYear) -> Double?) -> NumberTableCard.Row {
        let scale = Format.commonScale(for: years.map(value), currency: currency)
        return .init(label, unit: scale?.unit ?? "") { year in
            guard let scale else { return "—" }
            return Format.scaledYen(value(year), scale: scale)
        }
    }

    func percentRow(_ label: String, _ value: @escaping (FinancialsYear) -> Double?) -> NumberTableCard.Row {
        .init(label, unit: "%") { Format.percent(value($0), includeUnit: false) }
    }

    func timesRow(_ label: String, _ value: @escaping (FinancialsYear) -> Double?) -> NumberTableCard.Row {
        .init(label, unit: "倍") { Format.times(value($0), includeUnit: false) }
    }

}

// MARK: - 数値の表（全画面）

/// グラフの横に置く数値の表。年を列、項目を行にする。単位は項目名の下に小さく出し、数値は数字だけにして狭い幅に収める。
private struct NumberTableCard: View {
    struct Row: Identifiable {
        var label: String
        var unit: String
        var value: (FinancialsYear) -> String
        var id: String { label }

        init(_ label: String, unit: String, value: @escaping (FinancialsYear) -> String) {
            self.label = label
            self.unit = unit
            self.value = value
        }
    }

    var years: [FinancialsYear]
    var rows: [Row]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("数値")
                .font(.title3.bold())
                .foregroundStyle(Theme.text)
            Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    ForEach(years) { year in
                        Text(Format.fy(year.fyEnd))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textMuted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                ForEach(rows) { row in
                    Divider().overlay(Color.white.opacity(0.08))
                    GridRow {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(row.label)
                                .font(.caption)
                                .foregroundStyle(Theme.textMuted)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            if !row.unit.isEmpty {
                                Text(row.unit)
                                    .font(.caption2)
                                    .foregroundStyle(Theme.idleTab)
                            }
                        }
                        .frame(width: 100, alignment: .leading)
                        .gridColumnAlignment(.leading)
                        ForEach(years) { year in
                            Text(row.value(year))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 共通

private struct AnalysisCardChromeKey: EnvironmentKey {
    static let defaultValue = true
}

private struct AnalysisWideKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 全画面（広い）表示。資金配分に、財務CF の内訳（借入・配当・自己株式取得）の推移を足す。
    fileprivate var analysisWide: Bool {
        get { self[AnalysisWideKey.self] }
        set { self[AnalysisWideKey.self] = newValue }
    }

    /// `false` のとき、分析カードの余白と背景を付けない（グラフと表を 1 枚のカードにまとめる全画面表示用）。
    fileprivate var analysisCardChrome: Bool {
        get { self[AnalysisCardChromeKey.self] }
        set { self[AnalysisCardChromeKey.self] = newValue }
    }
}

/// 分析の 1 区分。見出しと中身を角丸のカードに載せる。
struct AnalysisCard<Content: View>: View {
    @Environment(\.analysisCardChrome) private var chrome
    var title: String
    /// 指定すると、タイトルの右に「i」ボタンを出す。
    var onInfo: (() -> Void)?
    /// 指定すると、タイトルの右（見出しと同じ行）に置く。表示の切り替えなど。
    var accessory: AnyView?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let accessory { accessory }
                if let onInfo {
                    Button(action: onInfo) {
                        Image(systemName: "info.circle")
                            .font(.title3)
                            .foregroundStyle(Theme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("事業利益の要因分解の説明")
                }
            }
            content
        }
        .padding(chrome ? 20 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurfaceIf(enabled: chrome))
    }
}

private struct CardSurfaceIf: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.bltCardSurface() } else { content }
    }
}

/// カード内の小見出し。1 枚に複数のグラフを置くとき。
private struct AnalysisSubheading: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.text)
    }
}

struct AnalysisNote: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum ChartStyle {
    static let height: CGFloat = 220
    /// 目盛り線と、ウォーターフォールの段をつなぐ点線。0 の線より薄くする。
    static let grid = StrokeStyle(lineWidth: 0.5, dash: [3, 3])
    static let gridColor = Theme.textMuted.opacity(0.35)
    static let primaryBar = Color(white: 0.88)
    static let secondaryBar = Color(white: 0.45)
    static let line = Color(red: 0.30, green: 0.52, blue: 0.95)
    /// 0 の線。Swift Charts の `RuleMark` と横棒で同じ色にする。
    static let zeroLine = Theme.textMuted.opacity(0.6)
}

/// 凡例の印。棒は角丸の四角、線は丸。
private struct LegendItem: Identifiable {
    enum Shape {
        case bar
        case line
    }

    var title: String
    var color: Color
    var shape: Shape
    var detail: String?
    var id: String { title }
}

private struct ChartLegend: View {
    var items: [LegendItem]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(items) { item in
                HStack(spacing: 5) {
                    switch item.shape {
                    case .bar:
                        RoundedRectangle(cornerRadius: 2)
                            .fill(item.color)
                            .frame(width: 10, height: 10)
                    case .line:
                        Circle()
                            .fill(item.color)
                            .frame(width: 9, height: 9)
                    }
                    Text(item.title)
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                    if let detail = item.detail {
                        Text(detail)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.text)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// 折れ線の点。欠損年を挟んだら `run` を変え、線を切る。
private struct LinePoint: Identifiable {
    var id: String
    var label: String
    var value: Double
    var run: Int
}

/// 0 を含む、切りのよい目盛り。他ファイルの積み上げ棒（セグメント・地域）も使う。
enum NiceTicks {
    static func make(lower: Double, upper: Double, count: Int = 4) -> [Double] {
        let low = min(lower, 0)
        let high = max(upper, 0)
        let span = high - low
        guard span > 0 else { return [0] }
        let raw = span / Double(max(count, 1))
        let magnitude = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * magnitude }.first { $0 >= raw } ?? raw
        let start = floor(low / step) * step
        let end = ceil(high / step) * step
        return stride(from: start, through: end + step / 2, by: step).map { $0 }
    }
}

private enum ChartMath {
    static func linePoints(_ years: [FinancialsYear], value: (FinancialsYear) -> Double?) -> [LinePoint] {
        var run = 0
        var points: [LinePoint] = []
        for year in years {
            guard let number = value(year) else {
                run += 1
                continue
            }
            points.append(LinePoint(id: year.id, label: Format.fy(year.fyEnd), value: number, run: run))
        }
        return points
    }

    /// 0 を含む、切りのよい目盛り。
    static func niceTicks(lower: Double, upper: Double, count: Int = 4) -> [Double] {
        NiceTicks.make(lower: lower, upper: upper, count: count)
    }
}

// MARK: - 業績

/// 売上高と純利益の棒。売上高は左軸、純利益は右軸（0 の位置は共通）。
private struct PerformanceSection: View {
    var years: [FinancialsYear]
    var currency: String?

    var body: some View {
        AnalysisCard(title: "業績") {
            if years.contains(where: { $0.sales != nil || $0.netProfit != nil }) {
                chart
                ChartLegend(items: [
                    LegendItem(title: "売上高（左軸）", color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(title: "純利益（右軸）", color: ChartStyle.secondaryBar, shape: .bar),
                ])
                if let salesUnit = salesScale?.unit {
                    AnalysisNote(text: "左軸は売上高（\(salesUnit)）、右軸は純利益（\(netScale?.unit ?? salesUnit)）です。")
                }
            } else {
                AnalysisNote(text: "業績は未集計です。")
            }
        }
    }

    private var labels: [String] { years.map { Format.fy($0.fyEnd) } }

    private var salesValues: [Double?] { years.map(\.sales) }
    private var netValues: [Double?] { years.map(\.netProfit) }

    private var salesScale: Format.YenScale? {
        Format.commonScale(for: salesValues, currency: currency)
    }

    private var netScale: Format.YenScale? {
        Format.commonScale(for: netValues, currency: currency)
    }

    private var salesTicks: [Double] {
        let values = salesValues.compactMap { $0 }
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    /// 左軸の罫線。純利益がマイナスの年があるとき、0 より下にも同じ間隔で点線を引く。
    private var leftGridTicks: [Double] {
        var ticks = salesTicks
        guard ticks.count >= 2, domain.lowerBound < 0 else { return ticks }
        let step = ticks[1] - ticks[0]
        guard step > 0 else { return ticks }
        var value = (ticks.min() ?? 0) - step
        while value >= domain.lowerBound {
            ticks.append(value)
            value -= step
        }
        return ticks
    }

    private var netTicks: [Double] {
        let values = netValues.compactMap { $0 }
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    /// 純利益を左軸（売上高）の目盛りに重ねる倍率。0 は共通。
    /// どの年も純利益の棒が売上高の棒より高く見えないよう、年ごとの 売上高 ÷ 純利益 の最小値で頭打ちにする
    /// （左右の軸が違うことで、売上高より大きな純利益と誤読されるのを防ぐ）。
    private var netFactor: Double {
        let leftUpper = salesTicks.max() ?? 0
        let leftLower = salesTicks.min() ?? 0
        let rightUpper = netTicks.max() ?? 0
        let rightLower = netTicks.min() ?? 0
        var ratios: [Double] = []
        if leftUpper > 0, rightUpper > 0 { ratios.append(leftUpper / rightUpper) }
        if leftLower < 0, rightLower < 0 { ratios.append(leftLower / rightLower) }
        for year in years {
            if let sales = year.sales, let net = year.netProfit, sales > 0, net > 0 {
                ratios.append(sales / net)
            }
        }
        // さらに 8 割に抑え、純利益の棒は最も高い年でも、その年の売上高の棒の 8 割以下に収める。
        return (ratios.min() ?? 1) * Self.netHeightLimit
    }

    private static let netHeightLimit = 0.8

    private var domain: ClosedRange<Double> {
        let factor = netFactor
        let lower = min(salesTicks.min() ?? 0, (netTicks.min() ?? 0) * factor)
        let upper = max(salesTicks.max() ?? 0, (netTicks.max() ?? 0) * factor)
        let pad = (upper - lower) * 0.05
        return (lower - (lower < 0 ? pad : 0))...(upper + pad)
    }

    private var chart: some View {
        let factor = netFactor
        return Chart {
            ForEach(years) { year in
                let label = Format.fy(year.fyEnd)
                if let sales = year.sales {
                    BarMark(x: .value("年度", label), y: .value("売上高", sales), width: .fixed(12))
                        .position(by: .value("系列", "売上高"))
                        .foregroundStyle(ChartStyle.primaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) 売上高")
                        .accessibilityValue(Format.autoYen(sales, currency: currency))
                }
                if let net = year.netProfit {
                    BarMark(x: .value("年度", label), y: .value("純利益", net * factor), width: .fixed(12))
                        .position(by: .value("系列", "純利益"))
                        .foregroundStyle(net < 0 ? Theme.negative : ChartStyle.secondaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) 純利益")
                        .accessibilityValue(Format.autoYen(net, currency: currency))
                }
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(Theme.textMuted.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 0.5))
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
            AxisMarks(position: .leading, values: leftGridTicks) { value in
                AxisGridLine(stroke: ChartStyle.grid)
                    .foregroundStyle(ChartStyle.gridColor)
                AxisValueLabel {
                    // マイナス側の罫線には、売上高の目盛りの文字を出さない（売上高にマイナスはないため）。
                    if let number = value.as(Double.self), number >= (salesTicks.min() ?? 0) {
                        Text(salesScale.map { Format.scaledYen(number, scale: $0) } ?? Format.autoYen(number))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
            AxisMarks(position: .trailing, values: netTicks.map { $0 * factor }) { value in
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        let net = factor == 0 ? 0 : number / factor
                        Text(netScale.map { Format.scaledYen(net, scale: $0) } ?? Format.autoYen(net))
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

// MARK: - 収益構造

/// 横スクロールの止まる位置が年の区切り（前年度・今年度の棒が両端に来る位置）に近いときだけ、その位置へ吸着する。
/// それ以外は指を離した位置の流れのまま止まる。
private struct YearSnapBehavior: ScrollTargetBehavior {
    var yearWidth: CGFloat
    var maxIndex: Int

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard yearWidth > 0 else { return }
        let x = target.rect.origin.x
        let index = min(max((x / yearWidth).rounded(), 0), CGFloat(maxIndex))
        let snapped = index * yearWidth
        // 1 年分の 2 割以内なら吸着する。
        if abs(x - snapped) <= yearWidth * 0.2 {
            target.rect.origin.x = snapped
        }
    }
}

/// 事業利益の推移。年ごとの事業利益の棒の間に前年差の浮き棒を置く。前年差をダブルタップすると
/// 同じグラフの中で、前年度・今年度の事業利益が両端に寄り、間が要因のウォーターフォールに変わる。
private struct BusinessProfitSection: View {
    var years: [FinancialsYear]
    var currency: String?
    /// ダブルタップで拡大している前年差の年。
    @State private var expandedYearID: String?
    /// 拡大の遷移（棒の動き）が終わったら、1 年ごとに止まる横スライドのページ送りへ切り替える。
    @State private var pagerReady = false
    /// 連続スライドの位置。
    @State private var scrollPosition = ScrollPosition(x: 0)
    /// 選んだ年の位置までスクロールし終えたか。終えるまでは、スクロール位置から年を読み取らない
    /// （最初の位置 0 を読んで、いちばん左の年を選んだことにしてしまうため）。
    @State private var pagerSettled = false
    @State private var showsInfo = false

    private enum FactorKind: String, CaseIterable {
        case salesChange
        case grossMarginChange
        case sgaChange

        var title: String {
            switch self {
            case .salesChange: "売上要因"
            case .grossMarginChange: "利益率要因"
            case .sgaChange: "販管費要因"
            }
        }

        /// 下軸の表示用。2 行に分けて、隣の棒の名前と干渉しないようにする。
        var axisTitle: String {
            switch self {
            case .salesChange: "売上\n要因"
            case .grossMarginChange: "利益率\n要因"
            case .sgaChange: "販管費\n要因"
            }
        }

        func value(_ year: FinancialsYear) -> Double? {
            switch self {
            case .salesChange: year.salesChangeImpact
            case .grossMarginChange: year.grossMarginChangeImpact
            case .sgaChange: year.sgaChangeImpact
            }
        }
    }

    var body: some View {
        AnalysisCard(title: "収益構造", onInfo: { showsInfo = true }) {
            AnalysisSubheading(text: "事業利益の推移")
            if years.contains(where: { $0.businessProfit != nil }) {
                // 縦軸は左端に固定し、右のグラフだけを横にスライドさせる。
                HStack(spacing: 0) {
                    yAxisColumn
                    chartArea
                }
                if expandedDelta == nil {
                    ChartLegend(items: [
                        LegendItem(title: "事業利益", color: ChartStyle.primaryBar, shape: .bar),
                        LegendItem(title: "増益", color: Theme.positive, shape: .bar),
                        LegendItem(title: "減益", color: Theme.negative, shape: .bar),
                    ])
                } else {
                    ChartLegend(items: [
                        LegendItem(title: "事業利益", color: ChartStyle.primaryBar, shape: .bar),
                        LegendItem(title: "プラス要因", color: Theme.positive, shape: .bar),
                        LegendItem(title: "マイナス要因", color: Theme.negative, shape: .bar),
                    ])
                }
            } else {
                AnalysisNote(text: "事業利益は未算出です。")
            }
            AnalysisNote(text: "事業利益は売上総利益 − 販管費です。開示されている営業利益と一致しない場合がございます。")
        }
        .sheet(isPresented: $showsInfo) {
            ProfitBridgeExplainer()
                .presentationDetents([.large])
        }
    }

    private func collapse() {
        // ページ送りから、同じ見た目の単独グラフに戻してから、元の推移へ動かす。
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pagerReady = false
            pagerSettled = false
        }
        withAnimation(.snappy(duration: 0.45)) {
            expandedYearID = nil
        }
    }

    private func expand(_ delta: ProfitDelta) {
        withAnimation(.snappy(duration: 0.45)) {
            expandedYearID = delta.id
        }
        // 遷移が終わったら、見た目を変えずにページ送りへ切り替える。
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            guard expandedYearID != nil else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pagerSettled = false
                pagerReady = true
            }
        }
    }

    @ViewBuilder
    private var chartArea: some View {
        if pagerReady {
            pager
        } else {
            profitChart(expanded: expandedDelta)
        }
    }

    /// 拡大中の x カテゴリ。1 年分（前年度・要因 3 つ・当年度）を 4 カテゴリずつ連ねる。
    /// 前年度の棒は前の年の当年度と共有する。年が飛ぶときは空きを入れ、どの年の前年度も 4 の倍数の位置に揃える。
    private var continuousSlots: (slots: [String], starts: [(id: String, index: Int)]) {
        var slots: [String] = []
        var starts: [(id: String, index: Int)] = []
        for delta in deltas {
            if slots.last != delta.priorLabel {
                while slots.count % Self.slotsPerYear != 0 { slots.append("空\(slots.count)") }
                slots.append(delta.priorLabel)
            }
            starts.append((delta.id, slots.count - 1))
            slots += FactorKind.allCases.map { Self.factorSlot(delta, $0) }
            slots.append(delta.label)
        }
        return (slots, starts)
    }

    /// 1 年分で進むカテゴリ数。1 画面にはこれに 1 を足した 5 カテゴリ（前年度〜今年度）を収める。
    private static let slotsPerYear = 4
    private static let slotsPerScreen = 5

    /// 全年度の要因分解を横に連ねたグラフ。指に追従して連続的に流れ、途中で止めることもできる。
    /// 止まる位置が前年度・今年度の棒を両端にする位置（年の区切り）に近いときだけ、その位置へ吸着する。
    private var pager: some View {
        let layout = continuousSlots
        return GeometryReader { geo in
            let band = geo.size.width / CGFloat(Self.slotsPerScreen)
            let yearWidth = band * CGFloat(Self.slotsPerYear)
            ScrollView(.horizontal, showsIndicators: false) {
                profitChart(expanded: nil, continuous: true)
                    .frame(width: band * CGFloat(layout.slots.count))
            }
            .scrollPosition($scrollPosition)
            .scrollTargetBehavior(YearSnapBehavior(yearWidth: yearWidth, maxIndex: max(layout.starts.count - 1, 0)))
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, offset in
                // 今いちばん近い年を覚えておく（元の推移へ戻るときの基準）。
                guard pagerSettled else { return }
                let nearest = layout.starts.min { abs(CGFloat($0.index) * band - offset) < abs(CGFloat($1.index) * band - offset) }
                if let nearest, nearest.id != expandedYearID { expandedYearID = nearest.id }
            }
            .onAppear {
                // 選んだ年の位置へ移し、移し終えてからスクロール位置を読み始める。
                guard let id = expandedYearID, let start = layout.starts.first(where: { $0.id == id }) else {
                    pagerSettled = true
                    return
                }
                let target = CGFloat(start.index) * band
                scrollPosition.scrollTo(x: target)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    scrollPosition.scrollTo(x: target)
                    try? await Task.sleep(for: .milliseconds(200))
                    pagerSettled = true
                }
            }
        }
        .frame(height: ChartStyle.height)
    }

    private var expandedDelta: ProfitDelta? {
        guard let expandedYearID else { return nil }
        return deltas.first { $0.id == expandedYearID }
    }

    /// 年をまたぐ前年差の段。`start` は前年、`end` は当年の事業利益。
    private struct ProfitDelta: Identifiable {
        var year: FinancialsYear
        var priorLabel: String
        var label: String
        var start: Double
        var end: Double
        var id: String { year.id }
        /// x 軸のカテゴリ。年のラベルと重ならないようにし、軸には出さない。
        var slot: String { "差\(label)" }
    }

    /// 前年差の要因がある年だけ、前年と当年の事業利益の間に段を置く。
    private var deltas: [ProfitDelta] {
        years.compactMap { year in
            guard isYearSelectable(year), let end = year.businessProfit,
                  let prior = priorYear(of: year, in: years), let start = prior.businessProfit
            else { return nil }
            return ProfitDelta(
                year: year, priorLabel: Format.fy(prior.fyEnd), label: Format.fy(year.fyEnd), start: start, end: end)
        }
    }

    /// 拡大中は 5 本だけなので、棒の間が空きすぎないよう太くする。
    private static let expandedBarWidth: CGFloat = 32

    /// 拡大中に並べる 3 つの要因の x カテゴリ（棒の名前）。
    private static func factorSlot(_ delta: ProfitDelta, _ kind: FactorKind) -> String { "\(delta.label)|\(kind.rawValue)" }

    /// x カテゴリが要因の棒なら、その要因の名前。
    private static func factorTitle(of slot: String) -> String? {
        FactorKind.allCases.first { slot.hasSuffix("|\($0.rawValue)") }?.axisTitle
    }

    /// 業績カードと同じ形の縦棒。事業利益の棒の間に前年差の浮き棒を置き、点線で段をつなぐ。
    /// `expanded` を渡すと、その年の 前年度事業利益 → 3 要因 → 今年度事業利益 のウォーターフォール（データラベル付き）になる。
    /// 推移 ⇄ 拡大は、同じグラフの棒が動くアニメーションで遷移する。
    private func profitChart(expanded: ProfitDelta?, continuous: Bool = false) -> some View {
        let deltas = deltas
        let yearLabels = years.map { Format.fy($0.fyEnd) }
        let slots: [String] = years.flatMap { year -> [String] in
            let label = Format.fy(year.fyEnd)
            guard let delta = deltas.first(where: { $0.id == year.id }) else { return [label] }
            return [delta.slot, label]
        }
        let showsExpanded = expanded != nil || continuous
        let continuousLayout = continuousSlots.slots
        let expandedSlots: [String] = continuous ? continuousLayout : expanded.map { delta in
            [delta.priorLabel] + FactorKind.allCases.map { Self.factorSlot(delta, $0) } + [delta.label]
        } ?? []
        let visibleYears: [FinancialsYear] = {
            if continuous { return years.filter { continuousLayout.contains(Format.fy($0.fyEnd)) } }
            guard let expanded, let prior = priorYear(of: expanded.year, in: years) else { return years }
            return [prior, expanded.year]
        }()
        let chart = Chart {
            ForEach(visibleYears) { year in
                if let profit = year.businessProfit {
                    let label = Format.fy(year.fyEnd)
                    BarMark(x: .value("年度", label), y: .value("金額", profit), width: .fixed(showsExpanded ? Self.expandedBarWidth : 16))
                        .foregroundStyle(ChartStyle.primaryBar)
                        .cornerRadius(3)
                        .annotation(position: profit < 0 ? .bottom : .top, spacing: 2) {
                            if showsExpanded {
                                dataLabel(Format.autoYen(profit, currency: currency))
                            }
                        }
                        .accessibilityLabel("\(label) 事業利益")
                        .accessibilityValue(Format.autoYen(profit, currency: currency))
                }
            }
            if continuous {
                ForEach(deltas) { delta in expandedMarks(delta) }
            } else if let expanded {
                expandedMarks(expanded)
            } else {
                ForEach(deltas) { delta in
                    BarMark(
                        x: .value("年度", delta.slot), yStart: .value("金額", delta.start), yEnd: .value("金額", delta.end),
                        width: .fixed(12)
                    )
                    .foregroundStyle(delta.end >= delta.start ? Theme.positive : Theme.negative)
                    .cornerRadius(3)
                    .accessibilityLabel("\(delta.label) 前年差")
                    .accessibilityValue(Format.autoYen(delta.end - delta.start, currency: currency))
                    // 前年の棒の上端 → 前年差 → 当年の棒の上端を点線でつなぐ。
                    ForEach([(delta.priorLabel, delta.start, "a"), (delta.label, delta.end, "b")], id: \.2) { label, value, side in
                        LineMark(x: .value("年度", label), y: .value("金額", value), series: .value("線", "\(delta.id)-\(side)"))
                            .foregroundStyle(ChartStyle.gridColor)
                            .lineStyle(ChartStyle.grid)
                        LineMark(x: .value("年度", delta.slot), y: .value("金額", value), series: .value("線", "\(delta.id)-\(side)"))
                            .foregroundStyle(ChartStyle.gridColor)
                            .lineStyle(ChartStyle.grid)
                    }
                }
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartXScale(domain: showsExpanded ? expandedSlots : slots)
        // 遷移の前後で縦軸（棒の高さ）が変わらないよう、全年の事業利益・前年差・要因の積み上げを含む範囲に固定する。
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks { value in
                // 通常は前年差の枠にラベルを出さない。拡大中は要因名も出す（2 行にして隣と干渉しないようにする）。
                if let slot = value.as(String.self), yearLabels.contains(slot) || (showsExpanded && Self.factorTitle(of: slot) != nil) {
                    AxisValueLabel {
                        Text(Self.factorTitle(of: slot) ?? slot)
                            .font(.system(size: Self.xLabelSize))
                            .foregroundStyle(Theme.textMuted)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            // 1 行の年ラベルも 2 行の要因名も同じ高さにして、固定の縦軸の列と下端をそろえる。
                            .frame(height: Self.xLabelHeight, alignment: .top)
                    }
                }
            }
        }
        // 前年の棒の中心から当年の棒の中心までを、その前年差のダブルタップ範囲にする。
        // 細い浮き棒の枠だけだと狙いにくいため。スクロールを奪わないようタップだけ拾う。
        .chartGesture { proxy in
            SpatialTapGesture(count: 2)
                .onEnded { value in
                    if expandedYearID != nil {
                        collapse()
                        return
                    }
                    guard let hit = hitDelta(at: value.location.x, proxy: proxy, deltas: deltas) else { return }
                    expand(hit)
                }
        }
        // 縦軸の文字は左端の固定列（yAxisColumn）に出す。ここでは目盛りの線だけを引く。
        return chart
            .chartYAxis {
                AxisMarks(position: .leading, values: yTicks) { _ in
                    AxisGridLine(stroke: ChartStyle.grid)
                        .foregroundStyle(ChartStyle.gridColor)
                }
            }
            .chartLegend(.hidden)
            .frame(height: ChartStyle.height)
    }

    private static let xLabelSize: CGFloat = 11
    /// 下軸の文字の高さ（11pt の 2 行ぶん）。
    private static let xLabelHeight: CGFloat = 30
    private static let axisWidth: CGFloat = 52

    private var profitScale: Format.YenScale? {
        Format.commonScale(for: years.map(\.businessProfit), currency: currency)
    }

    private var yTicks: [Double] {
        let domain = yDomain
        return ChartMath.niceTicks(lower: domain.lowerBound, upper: domain.upperBound)
            .filter { domain.contains($0) }
    }

    /// 左端に固定する縦軸。右のグラフと同じ縦軸の範囲・目盛り・下軸の高さにして、スクロールしても動かさない。
    private var yAxisColumn: some View {
        Chart {
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(.clear)
        }
        .chartXScale(domain: ["-"])
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks { _ in
                // 右のグラフの下軸と同じ高さにするための、見えない文字。
                AxisValueLabel {
                    Text("年")
                        .font(.system(size: Self.xLabelSize))
                        .lineLimit(1)
                        .frame(height: Self.xLabelHeight, alignment: .top)
                        .opacity(0)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(profitScale.map { Format.scaledYen(number, scale: $0) } ?? Format.autoYen(number))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(width: Self.axisWidth, height: ChartStyle.height)
    }

    private func dataLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9).monospacedDigit())
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .fixedSize()
    }

    private var yDomain: ClosedRange<Double> {
        var values: [Double] = [0]
        values += years.compactMap(\.businessProfit)
        for delta in deltas {
            var running = delta.start
            values += [delta.start, delta.end]
            for factor in FactorKind.allCases {
                running += factor.value(delta.year) ?? 0
                values.append(running)
            }
        }
        let lower = values.min() ?? 0
        let upper = values.max() ?? 0
        // データラベルの分の余白を上下に取る。
        let pad = (upper - lower) * 0.1
        return (lower - pad)...(upper + pad)
    }

    /// 拡大中の中間の棒。前年度事業利益から要因を順に積み、各段を点線で次へつなぐ。
    @ChartContentBuilder
    private func expandedMarks(_ delta: ProfitDelta) -> some ChartContent {
        let factors: [(slot: String, kind: FactorKind, value: Double)] = FactorKind.allCases.map {
            (Self.factorSlot(delta, $0), $0, $0.value(delta.year) ?? 0)
        }
        // 各要因の始点・終点。
        let levels: [(start: Double, end: Double)] = {
            var running = delta.start
            return factors.map { factor in
                defer { running += factor.value }
                return (running, running + factor.value)
            }
        }()
        ForEach(Array(factors.enumerated()), id: \.element.slot) { index, factor in
            let level = levels[index]
            BarMark(
                x: .value("年度", factor.slot), yStart: .value("金額", level.start), yEnd: .value("金額", level.end),
                width: .fixed(Self.expandedBarWidth)
            )
            .foregroundStyle(factor.value >= 0 ? Theme.positive : Theme.negative)
            .cornerRadius(3)
            .annotation(position: factor.value >= 0 ? .top : .bottom, spacing: 2) {
                dataLabel((factor.value > 0 ? "+" : "") + Format.autoYen(factor.value, currency: currency))
            }
            .accessibilityLabel(factor.kind.title)
            .accessibilityValue(Format.autoYen(factor.value, currency: currency))
        }
        // 前年度の棒の上端 → 各要因の終点 → 今年度の棒の上端。
        ForEach(0..<4, id: \.self) { index in
            let level = index == 0 ? delta.start : levels[index - 1].end
            let from = index == 0 ? delta.priorLabel : factors[index - 1].slot
            let to = index < 3 ? factors[index].slot : delta.label
            LineMark(x: .value("年度", from), y: .value("金額", level), series: .value("線", "step-\(delta.id)-\(index)"))
                .foregroundStyle(ChartStyle.gridColor)
                .lineStyle(ChartStyle.grid)
            LineMark(x: .value("年度", to), y: .value("金額", level), series: .value("線", "step-\(delta.id)-\(index)"))
                .foregroundStyle(ChartStyle.gridColor)
                .lineStyle(ChartStyle.grid)
        }
    }

    private func hitDelta(at x: CGFloat, proxy: ChartProxy, deltas: [ProfitDelta]) -> ProfitDelta? {
        deltas.first { delta in
            guard let from = proxy.position(forX: delta.priorLabel),
                  let to = proxy.position(forX: delta.label)
            else { return false }
            return x >= min(from, to) && x <= max(from, to)
        }
    }

    /// 事業利益は前年差（要因分解の合計）がある年度だけ選べる。
    private func isYearSelectable(_ year: FinancialsYear) -> Bool {
        year.businessProfitChange != nil
    }

    private func priorYear(of year: FinancialsYear, in years: [FinancialsYear]) -> FinancialsYear? {
        guard let index = years.firstIndex(where: { $0.id == year.id }), index > 0 else { return nil }
        return years[index - 1]
    }
}

// MARK: - 1株あたり利益と株数

/// EPS（棒・左軸）と ROE（折れ線・右軸）を重ね、その下に発行済株式数の推移を出す。
/// EPS の伸びが、利益の増加（ROE の上昇）によるのか、株数の減少（自社株消却）によるのかを見比べる。
/// 発行済株式数は期末の発行済株式総数（自己株式の控除前）。期中平均株式数ではない。
private struct PerShareSection: View {
    var years: [FinancialsYear]
    var currency: String?

    private var labels: [String] { years.map { Format.fy($0.fyEnd) } }

    var body: some View {
        AnalysisCard(title: "1株あたり利益と株数") {
            if years.contains(where: { $0.eps != nil }) {
                AnalysisSubheading(text: "EPSとROE")
                epsRoeChart
                ChartLegend(items: [
                    LegendItem(
                        title: "EPS（左軸）", color: ChartStyle.primaryBar, shape: .bar,
                        detail: years.last { $0.eps != nil }.flatMap { $0.eps }.map {
                            Format.groupedNumber($0, fractionDigits: 2) + Format.currencyName(currency)
                        }),
                    LegendItem(
                        title: "ROE（右軸）", color: Theme.growthTint, shape: .line,
                        detail: years.last { $0.roe != nil }.map { Format.percent($0.roe, digits: 2) }),
                ])
            } else {
                AnalysisNote(text: "EPS は未集計です。")
            }
            if years.contains(where: { $0.issuedShares != nil }) {
                AnalysisSubheading(text: "発行済株式数（期末）")
                sharesChart
                AnalysisNote(text: "自己株式を控除する前の発行済株式総数です。期中平均株式数ではないため、EPS の増減と株数の増減は完全には対応しません。")
            }
        }
    }

    // MARK: EPS と ROE

    private var epsTicks: [Double] {
        let values = years.compactMap(\.eps)
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    private var roeTicks: [Double] {
        let values = years.compactMap(\.roe)
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    /// ROE を左軸（EPS）の目盛りへ重ねる倍率。0 は共通。両軸の上端・下端がそろう倍率の小さい方を使い、はみ出しを防ぐ。
    private var roeFactor: Double {
        var ratios: [Double] = []
        let epsUpper = epsTicks.max() ?? 0, epsLower = epsTicks.min() ?? 0
        let roeUpper = roeTicks.max() ?? 0, roeLower = roeTicks.min() ?? 0
        if epsUpper > 0, roeUpper > 0 { ratios.append(epsUpper / roeUpper) }
        if epsLower < 0, roeLower < 0 { ratios.append(epsLower / roeLower) }
        return ratios.min() ?? 1
    }

    private var epsDomain: ClosedRange<Double> {
        let factor = roeFactor
        let lower = min(epsTicks.min() ?? 0, (roeTicks.min() ?? 0) * factor)
        let upper = max(epsTicks.max() ?? 0, (roeTicks.max() ?? 0) * factor)
        let pad = (upper - lower) * 0.05
        return (lower - (lower < 0 ? pad : 0))...(upper + pad)
    }

    private var epsRoeChart: some View {
        let factor = roeFactor
        let roePoints = ChartMath.linePoints(years) { $0.roe }
        return Chart {
            ForEach(years) { year in
                if let eps = year.eps {
                    let label = Format.fy(year.fyEnd)
                    BarMark(x: .value("年度", label), y: .value("EPS", eps), width: .fixed(18))
                        .foregroundStyle(eps < 0 ? Theme.negative : ChartStyle.primaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) EPS")
                        .accessibilityValue(Format.groupedNumber(eps, fractionDigits: 2) + Format.currencyName(currency))
                }
            }
            ForEach(roePoints) { point in
                LineMark(
                    x: .value("年度", point.label),
                    y: .value("ROE", point.value * factor),
                    series: .value("線", "roe-\(point.run)")
                )
                .foregroundStyle(Theme.growthTint)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                PointMark(x: .value("年度", point.label), y: .value("ROE", point.value * factor))
                    .foregroundStyle(Theme.growthTint)
                    .symbolSize(40)
                    .accessibilityLabel("\(point.label) ROE")
                    .accessibilityValue(Format.percent(point.value, digits: 2))
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartXScale(domain: labels)
        .chartYScale(domain: epsDomain)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: epsTicks) { value in
                AxisGridLine(stroke: ChartStyle.grid)
                    .foregroundStyle(ChartStyle.gridColor)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(Format.groupedNumber(number))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
            AxisMarks(position: .trailing, values: roeTicks.map { $0 * factor }) { value in
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(Format.percent(factor == 0 ? 0 : number / factor, digits: 0))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: ChartStyle.height)
    }

    // MARK: 発行済株式数

    private var sharesChart: some View {
        let values = years.compactMap(\.issuedShares)
        let lower = values.min() ?? 0
        let upper = values.max() ?? 0
        // 株数は 0 から始めると変化が見えないため、最小〜最大に余白を足した範囲で描く。
        let pad = max((upper - lower) * 0.25, upper * 0.01)
        let domain = max(lower - pad, 0)...(upper + pad)
        return Chart {
            ForEach(ChartMath.linePoints(years) { $0.issuedShares }) { point in
                LineMark(
                    x: .value("年度", point.label),
                    y: .value("株数", point.value),
                    series: .value("線", "shares-\(point.run)")
                )
                .foregroundStyle(ChartStyle.line)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                PointMark(x: .value("年度", point.label), y: .value("株数", point.value))
                    .foregroundStyle(ChartStyle.line)
                    .symbolSize(40)
                    .accessibilityLabel("\(point.label) 発行済株式数")
                    .accessibilityValue(Format.sharesCount(point.value))
            }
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
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: ChartStyle.grid)
                    .foregroundStyle(ChartStyle.gridColor)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(Format.sharesCount(number))
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .frame(height: ChartStyle.height * 0.7)
    }
}

// MARK: - 資本効率

/// ROE と ROIC の推移を 1 枚の折れ線に重ね、その下に ROE のデュポン分解を直近 5 年分並べる。
private struct CapitalEfficiencySection: View {
    var years: [FinancialsYear]

    var body: some View {
        AnalysisCard(title: "資本効率") {
            AnalysisSubheading(text: "ROE・ROICの推移")
            if years.contains(where: { $0.roic != nil || $0.roe != nil }) {
                ratioChart
                ChartLegend(items: RatioSeries.allCases.map { series -> LegendItem in
                    let latest = years.last { series.value($0) != nil }
                    return LegendItem(
                        title: series.title,
                        color: series.color,
                        shape: .line,
                        detail: latest.map { "\(Format.percent(series.value($0), digits: 2))（\(Format.fy($0.fyEnd))）" }
                    )
                })
            } else {
                AnalysisNote(text: "ROIC・ROE は未算出です。")
            }
            duPontTable(Array(years.suffix(5)))
        }
    }

    private enum RatioSeries: String, CaseIterable, Identifiable {
        case roe
        case roic

        var id: String { rawValue }

        var title: String {
            switch self {
            case .roe: "ROE"
            case .roic: "ROIC"
            }
        }

        var color: Color {
            switch self {
            case .roe: Theme.growthTint
            case .roic: ChartStyle.line
            }
        }

        func value(_ year: FinancialsYear) -> Double? {
            switch self {
            case .roe: year.roe
            case .roic: year.roic
            }
        }
    }

    /// 値は線に注記せず、凡例に直近値を添える。未算出の年は点も線も描かない。
    private var ratioChart: some View {
        Chart {
            ForEach(RatioSeries.allCases) { series in
                ForEach(ChartMath.linePoints(years, value: series.value)) { point in
                    LineMark(
                        x: .value("年度", point.label),
                        y: .value("比率", point.value),
                        series: .value("線", "\(series.rawValue)-\(point.run)")
                    )
                    .foregroundStyle(series.color)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                    PointMark(x: .value("年度", point.label), y: .value("比率", point.value))
                        .foregroundStyle(series.color)
                        .symbolSize(40)
                        .accessibilityLabel("\(point.label) \(series.title)")
                        .accessibilityValue(Format.percent(point.value, digits: 2))
                }
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(Theme.textMuted.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartXScale(domain: years.map { Format.fy($0.fyEnd) })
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

    /// ROE のデュポン3要素。最新年度の値を並べ、隣に直近 5 年の推移をスパークラインで添える。
    /// 純利益率 × 総資産回転率 × 財務レバレッジ = ROE。
    private func duPontTable(_ years: [FinancialsYear]) -> some View {
        let latest = years.last { $0.roe != nil } ?? years.last
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("ROEのデュポン分解")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                if let latest {
                    Text(Format.fy(latest.fyEnd))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.textMuted)
                }
            }
            duPontRow("純利益率", years: years, latest: latest, value: \.netMargin) {
                Format.percent($0, includeUnit: true)
            }
            duPontRow("総資産回転率", years: years, latest: latest, value: \.assetTurnover) {
                Format.times($0)
            }
            duPontRow("財務レバレッジ", years: years, latest: latest, value: \.financialLeverage) {
                Format.times($0)
            }
            Rectangle()
                .fill(Theme.textMuted.opacity(0.45))
                .frame(height: 1)
            duPontRow("ROE", years: years, latest: latest, value: \.roe, emphasized: true) {
                Format.percent($0, digits: 2, includeUnit: true)
            }
        }
        .padding(.top, 8)
    }

    private func duPontRow(
        _ title: String,
        years: [FinancialsYear],
        latest: FinancialsYear?,
        value: KeyPath<FinancialsYear, Double?>,
        emphasized: Bool = false,
        format: (Double?) -> String
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.caption.weight(emphasized ? .bold : .regular))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .frame(width: 92, alignment: .leading)
            Text(format(latest?[keyPath: value]))
                .font(.callout.monospacedDigit().weight(emphasized ? .bold : .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 76, alignment: .trailing)
            Sparkline(
                labels: years.map { Format.fy($0.fyEnd) },
                points: ChartMath.linePoints(years) { $0[keyPath: value] },
                color: emphasized ? RatioSeries.roe.color : ChartStyle.line
            )
            .frame(height: 30)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 軸のない小さな折れ線。各年度に丸を打つ。欠損年を挟んだら線を切る。
private struct Sparkline: View {
    var labels: [String]
    var points: [LinePoint]
    var color: Color

    var body: some View {
        Chart {
            ForEach(points) { point in
                LineMark(
                    x: .value("年度", point.label),
                    y: .value("値", point.value),
                    series: .value("線", "spark-\(point.run)")
                )
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                PointMark(x: .value("年度", point.label), y: .value("値", point.value))
                    .foregroundStyle(color)
                    .symbolSize(18)
            }
        }
        .chartXScale(domain: labels)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartLegend(.hidden)
        .chartPlotStyle { $0.padding(.vertical, 4) }
    }
}

// MARK: - 労働生産性

/// 従業員数の推移（棒・左軸）と、従業員 1 人あたり売上高の推移（折れ線・右軸）を 1 枚に重ねる。
private struct ProductivitySection: View {
    var years: [FinancialsYear]
    var currency: String?

    private var hasEmployees: Bool { years.contains { $0.employees != nil } }
    private var hasSalesPerEmployee: Bool { years.contains { Self.salesPerEmployee($0) != nil } }

    var body: some View {
        AnalysisCard(title: "労働生産性") {
            if hasEmployees || hasSalesPerEmployee {
                chart
                ChartLegend(items: [
                    LegendItem(title: "従業員数（左軸）", color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(title: "1人あたり売上高（右軸）", color: ChartStyle.line, shape: .line),
                ])
                if let scale {
                    AnalysisNote(text: "右軸の単位は\(scale.unit)です。")
                }
                if !hasEmployees {
                    AnalysisNote(text: "従業員数は未集計です。")
                } else if !hasSalesPerEmployee {
                    AnalysisNote(text: "従業員あたりの売上高は未算出です。")
                }
            } else {
                AnalysisNote(text: "従業員数は未集計です。")
            }
        }
    }

    private var labels: [String] { years.map { Format.fy($0.fyEnd) } }

    private var scale: Format.YenScale? {
        Format.commonScale(for: years.map(Self.salesPerEmployee), currency: currency)
    }

    static func salesPerEmployee(_ year: FinancialsYear) -> Double? {
        guard let sales = year.sales, let employees = year.employees, employees > 0 else { return nil }
        return sales / Double(employees)
    }

    private var employeeTicks: [Double] {
        let values = years.compactMap { $0.employees.map(Double.init) }
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    private var salesTicks: [Double] {
        let values = years.compactMap(Self.salesPerEmployee)
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    /// 1 人あたり売上高を左軸（従業員数）の目盛りに重ねる倍率。0 は共通。
    private var lineFactor: Double {
        let leftTop = employeeTicks.max() ?? 0
        let rightTop = salesTicks.max() ?? 0
        guard leftTop > 0, rightTop > 0 else { return 1 }
        return leftTop / rightTop
    }

    private var domain: ClosedRange<Double> {
        let factor = lineFactor
        let lower = min(employeeTicks.min() ?? 0, (salesTicks.min() ?? 0) * factor)
        let upper = max(employeeTicks.max() ?? 0, (salesTicks.max() ?? 0) * factor)
        let pad = (upper - lower) * 0.05
        return (lower - (lower < 0 ? pad : 0))...(upper + pad)
    }

    private var chart: some View {
        let factor = lineFactor
        let points = ChartMath.linePoints(years, value: Self.salesPerEmployee)
        return Chart {
            ForEach(years) { year in
                if let employees = year.employees {
                    let label = Format.fy(year.fyEnd)
                    BarMark(x: .value("年度", label), y: .value("従業員数", Double(employees)), width: .fixed(16))
                        .foregroundStyle(ChartStyle.primaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) 従業員数")
                        .accessibilityValue("\(Format.groupedNumber(Double(employees)))人")
                }
            }
            ForEach(points) { point in
                LineMark(
                    x: .value("年度", point.label),
                    y: .value("1人あたり売上高", point.value * factor),
                    series: .value("線", "sales-\(point.run)")
                )
                .foregroundStyle(ChartStyle.line)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                PointMark(x: .value("年度", point.label), y: .value("1人あたり売上高", point.value * factor))
                    .foregroundStyle(ChartStyle.line)
                    .symbolSize(40)
                    .accessibilityLabel("\(point.label) 従業員あたりの売上高")
                    .accessibilityValue(Format.autoYen(point.value, currency: currency))
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(StrokeStyle(lineWidth: 0.5))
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
            AxisMarks(position: .leading, values: employeeTicks) { value in
                AxisGridLine(stroke: ChartStyle.grid)
                    .foregroundStyle(ChartStyle.gridColor)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text("\(Format.groupedNumber(number))人")
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
            AxisMarks(position: .trailing, values: salesTicks.map { $0 * factor }) { value in
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        let amount = number / factor
                        Text(scale.map { Format.scaledYen(amount, scale: $0) } ?? Format.autoYen(amount))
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

// MARK: - 資金配分

/// フリーCF から現金増減までのウォーターフォールと、現金残高の増減（期末の現金の棒・正味現金の折れ線）。
/// 値は CF の符号（収入が正、支出が負）。換算差額とその他の現金増減は「その他」にまとめる。
/// 財務 CF の内訳（借入の増減・配当・自己株式取得）を年ごとに並べた棒グラフ。
private struct FinancingTrendChart: View {
    var years: [FinancialsYear]
    var currency: String?

    private struct Point: Identifiable {
        var year: String
        var series: String
        var value: Double
        var id: String { year + series }
    }

    private static let series: [(name: String, color: Color)] = [
        ("借入の増減", ChartStyle.line),
        ("配当", Theme.negative),
        ("自己株式取得", Theme.growthTint),
    ]

    private var scale: Format.YenScale? {
        Format.commonScale(
            for: years.flatMap { [$0.cfDebtChange, $0.cfDividendsParent, $0.cfBuyback] }, currency: currency)
    }

    private var points: [Point] {
        guard let scale else { return [] }
        return years.flatMap { year -> [Point] in
            let label = Format.fy(year.fyEnd)
            return [
                year.cfDebtChange.map { Point(year: label, series: "借入の増減", value: $0 / scale.divisor) },
                year.cfDividendsParent.map { Point(year: label, series: "配当", value: $0 / scale.divisor) },
                year.cfBuyback.map { Point(year: label, series: "自己株式取得", value: $0 / scale.divisor) },
            ].compactMap { $0 }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart(points) { point in
                BarMark(
                    x: .value("年", point.year),
                    y: .value("金額", point.value)
                )
                .position(by: .value("項目", point.series))
                .foregroundStyle(by: .value("項目", point.series))
            }
            .chartForegroundStyleScale(domain: Self.series.map(\.name), range: Self.series.map(\.color))
            .chartLegend(.hidden)
            .frame(height: 150)
            ChartLegend(items: Self.series.map { LegendItem(title: $0.name, color: $0.color, shape: .bar) })
            if let scale {
                AnalysisNote(text: "単位は\(scale.unit)です。")
            }
        }
    }
}

private struct CashAllocationSection: View {
    var years: [FinancialsYear]
    var currency: String?
    @State private var selectedYearID: String?

    var body: some View {
        AnalysisCard(title: "資金配分") {
            AnalysisSubheading(text: "フリーCF・ネットキャッシュの推移")
            if years.contains(where: { $0.netCash != nil || $0.cfc != nil }) {
                balanceChart
                ChartLegend(items: [
                    LegendItem(title: "フリーCF", color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(title: "ネットキャッシュ", color: ChartStyle.line, shape: .bar),
                ])
            } else {
                AnalysisNote(text: "ネットキャッシュ・フリーCFは未集計です。")
            }
            AnalysisSubheading(text: "フリーCFの使い道")
            if selectableYears.isEmpty {
                AnalysisNote(text: "キャッシュ・フロー計算書の内訳は未集計です。")
            } else if let year = selectableYears.first(where: { $0.id == currentYearID }) {
                waterfall(year)
            }
        }
    }

    private var selectableYears: [FinancialsYear] {
        years.filter { $0.cfCashChange != nil && $0.cfc != nil && $0.cff != nil }
    }

    private var currentYearID: String? {
        selectedYearID ?? selectableYears.last?.id
    }

    private struct Step: Identifiable {
        var title: String
        var value: Double
        var start: Double
        var end: Double
        var isTotal: Bool
        var id: String { title }
    }

    /// 銀行など借入・配当の内訳が無い年は、財務CF を 1 行で出す。
    private static func steps(_ year: FinancialsYear) -> [Step] {
        var items: [(String, Double)] = [("フリーCF", year.cfc ?? 0)]
        if let debt = year.cfDebtChange, let dividends = year.cfDividendsParent, let other = year.cfOtherFinancing {
            items.append(("借入の増減", debt))
            // 無配の年は配当の段を出さない。
            if dividends != 0 { items.append(("配当", dividends)) }
            // 自己株式の取得が無い年（旧データで cf_buyback が無い年を含む）は段を出さない。
            if let buyback = year.cfBuyback, buyback != 0 { items.append(("自己株式取得", buyback)) }
            items.append(("その他財務CF", other))
        } else {
            items.append(("財務CF", year.cff ?? 0))
        }
        items.append(("その他", (year.cfFxEffect ?? 0) + (year.cfOtherCashChange ?? 0)))
        var running = 0.0
        var steps: [Step] = items.map { title, value in
            defer { running += value }
            return Step(title: title, value: value, start: running, end: running + value, isTotal: false)
        }
        let total = year.cfCashChange ?? running
        steps.append(Step(title: "現金の増減", value: total, start: 0, end: total, isTotal: true))
        return steps
    }

    private func waterfall(_ year: FinancialsYear) -> some View {
        let steps = Self.steps(year)
        // 行ごとに単位が変わると桁を比べにくいので、カード内は共通の単位にそろえる。
        let yearCurrency = year.currency ?? currency
        let scale = Format.commonScale(for: steps.map(\.value), currency: yearCurrency)
        let format: (Double) -> String = { value in
            scale.map { Format.scaledYen(value, scale: $0) + $0.unit } ?? Format.autoYen(value, currency: yearCurrency)
        }
        return VStack(alignment: .leading, spacing: 8) {
            WaterfallChart(
                steps: steps.map { step in
                    WaterfallStep(
                        id: step.id,
                        title: step.title,
                        start: step.start,
                        end: step.end,
                        valueText: format(step.value),
                        valueColor: step.value > 0 ? Theme.positive : step.value < 0 ? Theme.negative : Theme.text,
                        isTotal: step.isTotal
                    )
                })
        }
        .padding(.top, 4)
    }

    /// フリーCF（灰色）とネットキャッシュ（青。マイナスも同じ色）の棒を年度ごとに並べる。
    /// マイナスになり得るので 0 の線を引く。
    private var balanceChart: some View {
        let labels = years.map { Format.fy($0.fyEnd) }
        let scale = Format.commonScale(for: years.map(\.netCash) + years.map(\.cfc), currency: currency)
        return Chart {
            ForEach(years) { year in
                let label = Format.fy(year.fyEnd)
                // 選んでいる年（下のフリーCFの使い道の年）の背景を薄く塗る。
                if year.id == currentYearID {
                    RectangleMark(x: .value("年度", label), width: .ratio(1))
                        .foregroundStyle(Theme.accent.opacity(0.14))
                }
                if let freeCF = year.cfc {
                    BarMark(x: .value("年度", label), y: .value("金額", freeCF), width: .fixed(12))
                        .position(by: .value("系列", "1フリーCF"))
                        .foregroundStyle(ChartStyle.primaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) フリーCF")
                        .accessibilityValue(Format.autoYen(freeCF, currency: currency))
                }
                if let netCash = year.netCash {
                    BarMark(x: .value("年度", label), y: .value("金額", netCash), width: .fixed(12))
                        .position(by: .value("系列", "2ネットキャッシュ"))
                        .foregroundStyle(ChartStyle.line)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) ネットキャッシュ")
                        .accessibilityValue(Format.autoYen(netCash, currency: currency))
                }
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(Theme.textMuted.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartXScale(domain: labels)
        // 年の棒をタップすると、下のフリーCFの使い道がその年になる。
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { value in
                guard let label = proxy.value(atX: value.location.x, as: String.self),
                      let year = selectableYears.first(where: { Format.fy($0.fyEnd) == label })
                else { return }
                selectedYearID = year.id
            }
        }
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
                        Text(scale.map { Format.scaledYen(number, scale: $0) } ?? Format.autoYen(number))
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

/// 事業利益の要因分解の説明。i ボタンから開くポップアップ。例の数字で図解する。
struct ProfitBridgeExplainer: View {
    @Environment(\.dismiss) private var dismiss
    /// 大画面の全画面表示では、シートではなくカードの中へ並べる（ナビ・閉じるなし）。
    var embedded = false

    private struct Bar: Identifiable {
        var title: String
        var start: Double
        var end: Double
        var label: String
        var isTotal: Bool
        var id: String { title }
    }

    /// 例: 前年度 100 → 売上 +30 → 利益率 −10 → 販管費 −15 → 今年度 105。
    private static let bars: [Bar] = [
        Bar(title: "前年度\n事業利益", start: 0, end: 100, label: "100", isTotal: true),
        Bar(title: "売上\n要因", start: 100, end: 130, label: "+30", isTotal: false),
        Bar(title: "利益率\n要因", start: 130, end: 120, label: "−10", isTotal: false),
        Bar(title: "販管費\n要因", start: 120, end: 105, label: "−15", isTotal: false),
        Bar(title: "今年度\n事業利益", start: 0, end: 105, label: "105", isTotal: true),
    ]

    private struct Explanation: Identifiable {
        var title: String
        var formula: String
        var meaning: String
        var id: String { title }
    }

    private static let explanations: [Explanation] = [
        Explanation(
            title: "売上要因",
            formula: "(当期売上 − 前期売上) × 前期粗利率",
            meaning: "売上が増えた（減った）ことで、利益がどれだけ増えた（減った）か。"),
        Explanation(
            title: "利益率要因",
            formula: "当期売上 × (当期粗利率 − 前期粗利率)",
            meaning: "同じ売上から残る利益の割合が変わったことで、利益がどれだけ増えた（減った）か。"),
        Explanation(
            title: "販管費要因",
            formula: "−(当期販管費 − 前期販管費)",
            meaning: "販売費・一般管理費が増えれば利益は減り、減れば増える。"),
    ]

    var body: some View {
        if embedded {
            explanationContent
        } else {
            NavigationStack {
                ScrollView {
                    explanationContent
                        .padding(20)
                }
                .navigationTitle("事業利益の要因分解")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("閉じる") { dismiss() }
                    }
                }
            }
        }
    }

    private var explanationContent: some View {
                VStack(alignment: .leading, spacing: 20) {
                    Text("前年度から今年度への事業利益の増減を、3 つの要因に分けて見ます。")
                        .font(.subheadline)
                        .foregroundStyle(Theme.text)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("例")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.textMuted)
                        exampleChart
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Self.explanations) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Theme.accent)
                                Text(item.formula)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.text)
                                Text(item.meaning)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.textMuted)
                            }
                        }
                    }
                    Text("事業利益は売上総利益 − 販管費です。3 つの要因を足すと、前年度から今年度への増減になります。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                }
    }

    private var exampleChart: some View {
        Chart {
            ForEach(Self.bars) { bar in
                BarMark(
                    x: .value("項目", bar.title), yStart: .value("金額", bar.start), yEnd: .value("金額", bar.end),
                    width: .fixed(32)
                )
                .foregroundStyle(bar.isTotal ? ChartStyle.primaryBar : (bar.end >= bar.start ? Theme.positive : Theme.negative))
                .cornerRadius(3)
                .annotation(position: .top, spacing: 2) {
                    Text(bar.label)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.text)
                }
            }
            // 各段の終点から次の段へ点線でつなぐ。
            ForEach(Array(Self.bars.dropLast().enumerated()), id: \.element.id) { index, bar in
                let next = Self.bars[index + 1]
                LineMark(x: .value("項目", bar.title), y: .value("金額", bar.end), series: .value("線", "e-\(index)"))
                    .foregroundStyle(ChartStyle.gridColor)
                    .lineStyle(ChartStyle.grid)
                LineMark(x: .value("項目", next.title), y: .value("金額", bar.end), series: .value("線", "e-\(index)"))
                    .foregroundStyle(ChartStyle.gridColor)
                    .lineStyle(ChartStyle.grid)
            }
        }
        .chartXScale(domain: Self.bars.map(\.title))
        .chartYScale(domain: 0...150)
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let title = value.as(String.self) {
                        Text(title)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textMuted)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(height: 200)
    }
}

/// ウォーターフォールの 1 段。合計の段は `start` を 0 にして 0 から伸ばす。
private struct WaterfallStep: Identifiable {
    var id: String
    var title: String
    var start: Double
    var end: Double
    var valueText: String
    var valueColor: Color
    var isTotal: Bool
}

/// 浮き棒のウォーターフォール（資金配分・収益構造で共通）。
/// 各段の終点から次の段へ点線を引く。
/// 段をまたぐ点線をつなげるため、棒は行ごとでなく全段まとめて 1 枚の背景に描く。
private struct WaterfallChart: View {
    var steps: [WaterfallStep]
    var selectedID: String?
    /// 渡すと合計以外の段をタップで選べる。
    var onSelect: ((String) -> Void)?

    private static let sideWidth: CGFloat = 88
    private static let columnSpacing: CGFloat = 8
    private static let barHeight: CGFloat = 16
    private static let rowPadding: CGFloat = 2
    private static let rowSpacing: CGFloat = 8
    /// 合計の前の区切り線（1pt と上下 2pt）。
    private static let dividerHeight: CGFloat = 5

    var body: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(steps) { step in
                if step.isTotal {
                    Rectangle()
                        .fill(Theme.textMuted.opacity(0.45))
                        .frame(height: 1)
                        .padding(.vertical, 2)
                }
                row(step)
            }
        }
        .background(alignment: .topLeading) {
            GeometryReader { geo in
                bars(width: geo.size.width)
            }
        }
    }

    @ViewBuilder
    private func row(_ step: WaterfallStep) -> some View {
        let selected = step.id == selectedID
        let content = HStack(spacing: Self.columnSpacing) {
            Text(step.title)
                .font(.caption.weight(selected || step.isTotal ? .bold : .regular))
                .foregroundStyle(selected ? Theme.accent : Theme.text)
                .frame(width: Self.sideWidth, alignment: .leading)
            Spacer(minLength: 0)
            Text(step.valueText)
                .font(.caption.monospacedDigit().weight(step.isTotal ? .semibold : .regular))
                .foregroundStyle(step.valueColor)
                .frame(width: Self.sideWidth, alignment: .trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(height: Self.barHeight + Self.rowPadding * 2)
        .background(selected ? Theme.accent.opacity(0.12) : Color.clear)
        .accessibilityElement(children: .combine)
        if let onSelect, !step.isTotal {
            content
                .contentShape(Rectangle())
                .onTapGesture { onSelect(step.id) }
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        } else {
            content
        }
    }

    /// 各段の棒の上端。合計の段は区切り線の分だけ下がる。
    private var barTops: [CGFloat] {
        var y: CGFloat = 0
        return steps.map { step in
            if step.isTotal { y += Self.dividerHeight + Self.rowSpacing }
            defer { y += Self.barHeight + Self.rowPadding * 2 + Self.rowSpacing }
            return y + Self.rowPadding
        }
    }

    private func bars(width: CGFloat) -> some View {
        let bounds: [Double] = steps.flatMap { step -> [Double] in [step.start, step.end] } + [0.0]
        let lower = bounds.min() ?? 0
        let upper = bounds.max() ?? 0
        let left = Self.sideWidth + Self.columnSpacing
        let span = max(width - left * 2, 0)
        let x: (Double) -> CGFloat = { upper > lower ? left + CGFloat(($0 - lower) / (upper - lower)) * span : left }
        let tops = barTops
        return ZStack(alignment: .topLeading) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                let barLeft = x(min(step.start, step.end))
                let barWidth = step.end == step.start ? 0 : max(x(max(step.start, step.end)) - barLeft, 4)
                // 0 から伸ばす最初と合計の段は 0 軸側を直角に、間の段は両端を控えめに丸める。
                UnevenRoundedRectangle.horizontalBar(
                    growsRight: step.end >= step.start, fromZero: index == 0 || step.isTotal
                )
                .fill(step.end >= step.start ? Theme.positive : Theme.negative)
                    .frame(width: barWidth, height: Self.barHeight)
                    .offset(x: barLeft, y: tops[index])
            }
            Path { path in
                for index in steps.indices.dropLast() {
                    let connectorX = x(steps[index].end)
                    path.move(to: CGPoint(x: connectorX, y: tops[index] + Self.barHeight))
                    path.addLine(to: CGPoint(x: connectorX, y: tops[index + 1]))
                }
            }
            .stroke(ChartStyle.gridColor, style: ChartStyle.grid)
            if let first = tops.first, let last = tops.last {
                Rectangle()
                    .fill(ChartStyle.zeroLine)
                    .frame(width: 0.5, height: last + Self.barHeight - first)
                    .offset(x: x(0), y: first)
            }
        }
        .accessibilityHidden(true)
    }
}

private extension UnevenRoundedRectangle {
    /// 横棒。0 から伸ばす棒は 0 軸側を直角にし、伸びた先の端だけ控えめに丸める。
    /// 0 に接しない棒（ウォーターフォールの間の段）は両端とも丸める。
    static func horizontalBar(growsRight: Bool, fromZero: Bool = true) -> UnevenRoundedRectangle {
        let radius: CGFloat = 3
        let start: CGFloat = fromZero ? 0 : radius
        return growsRight
            ? UnevenRoundedRectangle(
                topLeadingRadius: start, bottomLeadingRadius: start,
                bottomTrailingRadius: radius, topTrailingRadius: radius)
            : UnevenRoundedRectangle(
                topLeadingRadius: radius, bottomLeadingRadius: radius,
                bottomTrailingRadius: start, topTrailingRadius: start)
    }
}
