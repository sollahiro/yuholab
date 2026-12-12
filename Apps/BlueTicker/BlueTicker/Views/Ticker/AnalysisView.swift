import Charts
import SwiftUI

/// 銘柄の分析結果。売上高・純利益、事業利益の増減要因、セグメント、地域、資本効率、EPSとROE、財務の健全性、
/// 従業員1人あたりを縦に並べ、スクロールで見る。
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
    /// いま表示している財務データの銘柄。上に積んだ画面（大株主から開いた別の会社など）から戻ると
    /// `.task` がもう一度走るので、同じ銘柄なら表示を消さずに取り直す（消すと読み込み中の表示に
    /// 切り替わり、スクロール位置が先頭へ戻る）。
    @State private var shownCode: String?
    /// 内訳を最後まで読み終えた銘柄。戻ったときは取り直さない（途中の段階に戻るとカードの高さが
    /// 変わって位置がずれる。最新にしたいときは引っ張って更新）。
    @State private var breakdownCode: String?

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
            if shownCode != code {
                response = nil
                errorMessage = nil
                shownCode = code
            }
            await load()
        }
        // 内訳カードは財務データとは別に取る。失敗してもカードを出さないだけ。
        .task(id: code) {
            guard breakdownCode != code else { return }
            breakdown = nil
            await BreakdownModel.load(code: code) { breakdown = $0 }
            if !Task.isCancelled { breakdownCode = code }
        }
    }

    private func content(_ response: FinancialsResponse) -> some View {
        let years = Format.chronological(response.years)
        // 銀行は API の `roic` が RORA（当期純利益 ÷ 期末リスク・アセット）。キーは同じでラベルだけ変える。
        let ratioName = response.sector == "銀行業" ? "RORA" : "ROIC"
        let currency = response.currency ?? Format.latestYear(response.years)?.currency
        return ScrollView {
            switch layout {
            case .single:
                VStack(spacing: Theme.cardContentInset) {
                    if let header { header }
                    PerformanceSection(years: years, currency: currency)
                    BusinessProfitSection(years: years, currency: currency)
                    BreakdownSections(model: breakdown)
                    ManagementEfficiencySection(years: years, currency: currency, ratioName: ratioName)
                    EpsRoeSection(code: code, years: years, currency: currency)
                    CashAllocationSection(years: years, currency: currency)
                    ProductivitySection(years: years, currency: currency)
                    MajorShareholdersCard(code: code)
                }
                .padding(Theme.cardContentInset)
            case .twoColumn:
                HStack(alignment: .top, spacing: Theme.cardContentInset) {
                    VStack(spacing: Theme.cardContentInset) {
                        PerformanceSection(years: years, currency: currency)
                        BreakdownSections(model: breakdown)
                        ProductivitySection(years: years, currency: currency)
                        MajorShareholdersCard(code: code)
                    }
                    VStack(spacing: Theme.cardContentInset) {
                        BusinessProfitSection(years: years, currency: currency)
                        ManagementEfficiencySection(years: years, currency: currency, ratioName: ratioName)
                        EpsRoeSection(code: code, years: years, currency: currency)
                        CashAllocationSection(years: years, currency: currency)
                    }
                }
                .padding(Theme.cardContentInset)
            case .waterfall:
                let b = FullCardBuilder(years: years, currency: currency)
                let rows = AnalysisTableRows(years: years, currency: currency)
                // 全画面: グラフ（左）と数値の表（右）を 1 枚のカードにまとめ、同じ幅のカードを縦に並べる。
                VStack(spacing: Theme.cardContentInset) {
                    b.mergedCard(PerformanceSection(years: years, currency: currency), rows: rows.performance)
                    b.mergedCard(
                        BusinessProfitSection(years: years, currency: currency),
                        rows: rows.businessProfit + [
                            rows.amount("売上要因") { $0.salesChangeImpact },
                            rows.amount("利益率要因") { $0.grossMarginChangeImpact },
                            rows.amount("販管費要因") { $0.sgaChangeImpact },
                        ])
                    BreakdownSections(model: breakdown)
                    b.mergedCard(
                        ManagementEfficiencySection(years: years, currency: currency, ratioName: ratioName),
                        rows: rows.efficiency(ratioName: ratioName))
                    b.mergedCard(EpsRoeSection(code: code, years: years, currency: currency), rows: rows.epsRoe)
                    b.mergedCard(CashAllocationSection(years: years, currency: currency), rows: rows.cashAllocation)
                    b.mergedCard(ProductivitySection(years: years, currency: currency), rows: rows.productivity)
                    MajorShareholdersCard(code: code)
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
        _ chart: Chart, rows: [AnalysisTableRow], @ViewBuilder tableExtra: () -> Extra = { EmptyView() }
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
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .bltCardSurface()
    }
}

// MARK: - 数値の表（全画面）

/// グラフの横に置く数値の表。年を列、項目を行にする。単位は項目名の下に小さく出し、数値は数字だけにして狭い幅に収める。
private struct NumberTableCard: View {
    var years: [FinancialsYear]
    var rows: [AnalysisTableRow]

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

/// 数値の表の 1 項目。全画面の表（年が列）とストーリーの表（年が行）で共通に使う。
struct AnalysisTableRow: Identifiable {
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

/// カードごとの数値の表の項目。全画面の表とストーリーの表で同じ項目を出す。
struct AnalysisTableRows {
    var years: [FinancialsYear]
    var currency: String?

    /// 売上高・純利益。
    var performance: [AnalysisTableRow] {
        [
            amount("売上高") { $0.sales },
            amount("純利益") { $0.netProfit },
            percent("純利益率") { Format.netProfitMargin($0) },
        ]
    }

    /// 事業利益の増減要因。
    var businessProfit: [AnalysisTableRow] {
        [
            amount("事業利益") { $0.businessProfit },
            percent("利益率") { $0.businessProfitMargin },
            amount("前年差") { $0.businessProfitChange },
        ]
    }

    /// 資本効率。銀行は ROIC の代わりに RORA。
    func efficiency(ratioName: String) -> [AnalysisTableRow] {
        [percent("ROE") { $0.roe }, percent(ratioName) { $0.roic }]
    }

    /// EPSとROE。
    var epsRoe: [AnalysisTableRow] {
        [
            .init("EPS", unit: Format.currencyName(currency)) { year in
                year.eps.map { Format.groupedNumber($0, fractionDigits: 2) } ?? "—"
            },
            amount("純利益") { $0.netProfit },
            percent("ROE") { $0.roe },
        ]
    }

    /// 財務の健全性。
    var cashAllocation: [AnalysisTableRow] {
        [amount("フリーCF") { $0.cfc }, amount("ネットキャッシュ") { $0.netCash }]
    }

    /// 従業員1人あたり。
    var productivity: [AnalysisTableRow] {
        [
            .init("従業員数", unit: "人") { year in
                year.employees.map { Format.groupedNumber(Double($0)) } ?? "—"
            },
            amount("1人あたり売上高") { year in
                guard let sales = year.sales, let employees = year.employees, employees > 0 else { return nil }
                return sales / Double(employees)
            },
        ]
    }

    /// 金額の項目。全年度で共通の単位（兆円・億円など）にそろえる。
    func amount(_ label: String, _ value: @escaping (FinancialsYear) -> Double?) -> AnalysisTableRow {
        let scale = Format.commonScale(for: years.map(value), currency: currency)
        return .init(label, unit: scale?.unit ?? "") { year in
            guard let scale else { return "—" }
            return Format.scaledYen(value(year), scale: scale)
        }
    }

    func percent(_ label: String, _ value: @escaping (FinancialsYear) -> Double?) -> AnalysisTableRow {
        .init(label, unit: "%") { Format.percent(value($0), includeUnit: false) }
    }
}

/// カードの下に置く数値の表（ストーリー）。年を行（新しい年が上）、項目を列にする。最新年は太字、マイナスは赤。
struct YearValueTable: View {
    var years: [FinancialsYear]
    var rows: [AnalysisTableRow]
    /// 表に出す年数（新しい方から）。
    var limit = 5

    private var shownYears: [FinancialsYear] {
        Array(Format.chronological(years).filter { $0.fyEnd != nil }.suffix(limit).reversed())
    }

    var body: some View {
        if !rows.isEmpty, !shownYears.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("数値")
                    .font(.subheadline.bold())
                    .foregroundStyle(Theme.text)
                Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 7) {
                    GridRow {
                        Text("年度")
                            .gridColumnAlignment(.leading)
                        ForEach(rows) { row in
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(row.label)
                                Text(row.unit.isEmpty ? " " : row.unit)
                                    .font(.caption2)
                                    .foregroundStyle(Theme.idleTab)
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    ForEach(Array(shownYears.enumerated()), id: \.element.id) { index, year in
                        Divider().overlay(Color.white.opacity(0.08))
                        GridRow {
                            Text(Format.fy(year.fyEnd))
                                .foregroundStyle(Theme.textMuted)
                            ForEach(rows) { row in
                                let text = row.value(year)
                                Text(text)
                                    .foregroundStyle(text.hasPrefix("-") ? Theme.negative : Theme.text)
                            }
                        }
                        .font(index == 0 ? .caption.monospacedDigit().bold() : .caption.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("数値の表")
        }
    }
}

// MARK: - 共通

private struct AnalysisCardChromeKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// `false` のとき、分析カードの余白と背景を付けない（グラフと表を 1 枚のカードにまとめる全画面表示と、iPhone のストーリー用）。
    var analysisCardChrome: Bool {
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

// MARK: - 売上高・純利益

/// 売上高と純利益の棒。売上高は左軸、純利益は右軸（0 の位置は共通）。
struct PerformanceSection: View {
    var years: [FinancialsYear]
    var currency: String?

    var body: some View {
        AnalysisCard(title: "売上高・純利益") {
            if years.contains(where: { $0.sales != nil || $0.netProfit != nil }) {
                chart
                ChartLegend(items: [
                    LegendItem(title: "売上高（左軸）", color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(title: "純利益（右軸）", color: ChartStyle.secondaryBar, shape: .bar),
                ])
                if let salesUnit = salesScale?.unit {
                    AnalysisNote(text: "左軸は売上高（\(salesUnit)）、右軸は純利益（\(netScale?.unit ?? salesUnit)）です。")
                }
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

// MARK: - 事業利益の増減要因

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
struct BusinessProfitSection: View {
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
        AnalysisCard(title: "事業利益の増減要因", onInfo: { showsInfo = true }) {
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
            }
            AnalysisNote(text: "事業利益は売上総利益 − 販管費です。開示されている営業利益と一致しない場合がございます。")
        }
        .sheet(isPresented: $showsInfo) {
            ProfitBridgeExplainer()
                .presentationDetents([.large])
        }
        // 要因分解を開いている間は、グラフが横にスライドする。ストーリーの左右スワイプ（会社送り）を止める合図。
        .preference(key: ChartScrollsHorizontallyKey.self, value: expandedYearID != nil)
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

// MARK: - EPSとROE

/// EPSとROE。EPS（棒・左軸）と ROE（折れ線・右軸）を重ねる。
/// EPS の伸びが、利益の増加（ROE の上昇）によるのか、株数の減少（自社株消却）によるのかを見比べる。
struct EpsRoeSection: View {
    var code: String
    var years: [FinancialsYear]
    var currency: String?

    var body: some View {
        AnalysisCard(title: "EPSとROE") {
            PerShareCharts(code: code, years: years, currency: currency)
        }
    }
}

private struct PerShareFigure: Identifiable {
    var title: String
    var value: Double
    var id: String { title }
}

private struct PerShareCharts: View {
    var code: String
    var years: [FinancialsYear]
    var currency: String?
    /// shares の `history` の最新年度（years_ago 0）。潜在株式調整後 EPS と継続 EPS の最新値を凡例の下に文字で出す
    /// （グラフにはしない）。取れなければ何も出さない。
    @State private var latestShares: SharesHistoryPoint?

    private var labels: [String] { years.map { Format.fy($0.fyEnd) } }

    /// 凡例の下の最新値（潜在株式調整後 EPS・継続 EPS）。開示のある値だけを並べる。
    private var perShareFigureItems: [PerShareFigure] {
        var items: [PerShareFigure] = []
        if let value = latestShares?.dilutedEps { items.append(PerShareFigure(title: "潜在株式調整後EPS", value: value)) }
        if let value = latestShares?.continuingEps { items.append(PerShareFigure(title: "継続EPS", value: value)) }
        return items
    }

    @ViewBuilder private var perShareFigures: some View {
        if !perShareFigureItems.isEmpty {
            HStack(spacing: 14) {
                ForEach(perShareFigureItems) { figure in
                    HStack(spacing: 5) {
                        Text(figure.title)
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                        Text(Format.groupedNumber(figure.value, fractionDigits: 2) + Format.currencyName(currency))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Theme.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if years.contains(where: { $0.eps != nil }) {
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
                perShareFigures
            } else {
                AnalysisNote(text: "EPS の開示がありません。")
            }
        }
        .task(id: code) {
            latestShares = try? await APIClient.shared.shares(code: code).history.first { $0.yearsAgo == 0 }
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
}

// MARK: - 資本効率

/// 資本効率。ROE と ROIC（銀行は RORA）の推移を 1 枚の折れ線に重ねる。
struct ManagementEfficiencySection: View {
    var years: [FinancialsYear]
    var currency: String?
    /// 銀行は「RORA」、それ以外は「ROIC」（API キーはどちらも `roic`）。
    var ratioName: String = "ROIC"

    var body: some View {
        AnalysisCard(title: "資本効率") {
            AnalysisSubheading(text: "ROE・\(ratioName)の推移")
            if years.contains(where: { $0.roic != nil || $0.roe != nil }) {
                ratioChart
                ChartLegend(items: RatioSeries.allCases.map { series -> LegendItem in
                    let latest = years.last { series.value($0) != nil }
                    return LegendItem(
                        title: series.title(ratioName),
                        color: series.color,
                        shape: .line,
                        detail: latest.map { "\(Format.percent(series.value($0), digits: 2))（\(Format.fy($0.fyEnd))）" }
                    )
                })
            }
        }
    }

    private enum RatioSeries: String, CaseIterable, Identifiable {
        case roe
        case roic

        var id: String { rawValue }

        func title(_ ratioName: String) -> String {
            switch self {
            case .roe: "ROE"
            case .roic: ratioName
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
                        .accessibilityLabel("\(point.label) \(series.title(ratioName))")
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
}

// MARK: - 従業員1人あたり

/// 従業員数の推移（棒・左軸）と、従業員 1 人あたり売上高の推移（折れ線・右軸）を 1 枚に重ねる。
struct ProductivitySection: View {
    var years: [FinancialsYear]
    var currency: String?

    private var hasEmployees: Bool { years.contains { $0.employees != nil } }
    private var hasSalesPerEmployee: Bool { years.contains { Self.salesPerEmployee($0) != nil } }

    var body: some View {
        AnalysisCard(title: "従業員1人あたり") {
            if hasEmployees || hasSalesPerEmployee {
                chart
                ChartLegend(items: [
                    LegendItem(title: "従業員数（左軸）", color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(title: "1人あたり売上高（右軸）", color: ChartStyle.line, shape: .line),
                ])
                if let scale {
                    AnalysisNote(text: "右軸の単位は\(scale.unit)です。")
                }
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

// MARK: - 財務の健全性

/// 財務の健全性。フリーCF とネットキャッシュの推移を棒で並べる。
struct CashAllocationSection: View {
    var years: [FinancialsYear]
    var currency: String?
    var body: some View {
        AnalysisCard(title: "財務の健全性") {
            AnalysisSubheading(text: "フリーCF・ネットキャッシュの推移")
            if years.contains(where: { $0.netCash != nil || $0.cfc != nil }) {
                balanceChart
                ChartLegend(items: [
                    LegendItem(title: "フリーCF", color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(title: "ネットキャッシュ", color: ChartStyle.line, shape: .bar),
                ])
            }
        }
    }

    /// フリーCF（灰色）とネットキャッシュ（青。マイナスも同じ色）の棒を年度ごとに並べる。
    /// マイナスになり得るので 0 の線を引く。
    private var balanceChart: some View {
        let labels = years.map { Format.fy($0.fyEnd) }
        let scale = Format.commonScale(for: years.map(\.netCash) + years.map(\.cfc), currency: currency)
        return Chart {
            ForEach(years) { year in
                let label = Format.fy(year.fyEnd)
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
