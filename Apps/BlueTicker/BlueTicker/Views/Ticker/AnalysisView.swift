import Charts
import SwiftUI

/// 銘柄の分析結果。売上高・純利益、事業利益の増減要因、セグメント、地域、資本効率、EPSと純利益、設備投資と減価償却、財務の健全性、
/// 従業員数を縦に並べ、スクロールで見る。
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
        let terms = ProfitTerms(sector: response.sector)
        let currency = response.currency ?? Format.latestYear(response.years)?.currency
        // 売上高・純利益だけは通期 5 年度と、その後の上期だけの年度を出す。
        let performanceYears = PerformanceSection.shownYears(
            response.years, latestH1: response.latestH1, currency: currency)
        return ScrollView {
            switch layout {
            case .single:
                VStack(spacing: Theme.cardContentInset) {
                    if let header { header }
                    PerformanceSection(years: performanceYears, currency: currency)
                    BusinessProfitSection(years: years, currency: currency, terms: terms)
                    BreakdownSections(model: breakdown)
                    ManagementEfficiencySection(years: years, currency: currency, ratioName: ratioName)
                    EpsNetProfitSection(code: code, years: years, currency: currency)
                    CapexDepreciationSection(years: years, currency: currency)
                    CashAllocationSection(years: years, currency: currency)
                    ProductivitySection(years: years, currency: currency)
                    MajorShareholdersCard(code: code)
                }
                .padding(Theme.cardContentInset)
            case .twoColumn:
                HStack(alignment: .top, spacing: Theme.cardContentInset) {
                    VStack(spacing: Theme.cardContentInset) {
                        PerformanceSection(years: performanceYears, currency: currency)
                        BreakdownSections(model: breakdown)
                        ProductivitySection(years: years, currency: currency)
                        MajorShareholdersCard(code: code)
                    }
                    VStack(spacing: Theme.cardContentInset) {
                        BusinessProfitSection(years: years, currency: currency, terms: terms)
                        ManagementEfficiencySection(years: years, currency: currency, ratioName: ratioName)
                        EpsNetProfitSection(code: code, years: years, currency: currency)
                        CapexDepreciationSection(years: years, currency: currency)
                        CashAllocationSection(years: years, currency: currency)
                    }
                }
                .padding(Theme.cardContentInset)
            case .waterfall:
                let b = FullCardBuilder(years: years, currency: currency)
                let rows = AnalysisTableRows(years: years, currency: currency)
                // 全画面: グラフ（左）と数値の表（右）を 1 枚のカードにまとめ、同じ幅のカードを縦に並べる。
                VStack(spacing: Theme.cardContentInset) {
                    b.mergedCard(
                        PerformanceSection(years: performanceYears, currency: currency),
                        rows: AnalysisTableRows(years: performanceYears, currency: currency).performance,
                        tableYears: performanceYears)
                    b.mergedCard(
                        BusinessProfitSection(years: years, currency: currency, terms: terms),
                        rows: rows.businessProfit(factors: terms))
                    BreakdownSections(model: breakdown)
                    b.mergedCard(
                        ManagementEfficiencySection(years: years, currency: currency, ratioName: ratioName),
                        rows: rows.efficiency(ratioName: ratioName))
                    b.mergedCard(EpsNetProfitSection(code: code, years: years, currency: currency), rows: rows.epsNetProfit)
                    b.mergedCard(CapexDepreciationSection(years: years, currency: currency), rows: rows.capexDepreciation)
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
            let loaded = try await APIClient.shared.waterfall(code: code)
            response = await loaded.withHistoryEps()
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
    /// `tableYears` を渡すと、表はその年度を列にする（売上高・純利益の上期だけの年度など）。
    func mergedCard<Chart: View, Extra: View>(
        _ chart: Chart, rows: [AnalysisTableRow], tableYears: [FinancialsYear]? = nil,
        @ViewBuilder tableExtra: () -> Extra = { EmptyView() }
    ) -> some View {
        let extra = tableExtra()
        return HStack(alignment: .top, spacing: 28) {
            chart
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 20) {
                NumberTableCard(years: tableYears ?? years, rows: rows)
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
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(Format.fy(year.fyEnd))
                                .font(.caption.weight(.semibold))
                            // 上期だけの年度は、値も上期のもの。
                            if year.isFirstHalfOnly {
                                Text("上期")
                                    .font(.caption2)
                            }
                        }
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
        let scale = commonScale(\.sales, \.netProfit)
        return [
            amount("売上高", scale: scale) { $0.sales },
            amount("純利益", scale: scale) { $0.netProfit },
            percent("純利益率") { Format.netProfitMargin($0) },
        ]
    }

    /// 売上原価・販管費を開示しない会社（NTT など）は事業利益を作れないので、営業利益の推移だけを出す。
    var showsOperatingProfitOnly: Bool {
        !years.contains { $0.businessProfit != nil } && years.contains { $0.operatingProfit != nil }
    }

    /// 事業利益の増減要因。事業利益を作れない会社は営業利益・営業利益率・前年差にする。
    var businessProfit: [AnalysisTableRow] {
        businessProfit(factors: nil)
    }

    /// 事業利益の増減要因。`factors` を渡すと、売上・利益率・販管費の要因の行も足す（全画面の表）。
    /// 営業利益だけの会社は要因の行を足さない。金額の行はすべて同じ単位にそろえる。
    func businessProfit(factors terms: ProfitTerms?) -> [AnalysisTableRow] {
        if showsOperatingProfitOnly {
            let ordered = Format.chronological(years)
            let change: (FinancialsYear) -> Double? = { year in
                guard let index = ordered.firstIndex(where: { $0.id == year.id }), index > 0,
                      let current = year.operatingProfit,
                      let prior = ordered[index - 1].operatingProfit
                else { return nil }
                return current - prior
            }
            let scale = commonScale(\.operatingProfit, change)
            return [
                amount("営業利益", scale: scale) { $0.operatingProfit },
                percent("営業利益率") { Format.operatingProfitMargin($0) },
                amount("前年差", scale: scale, change),
            ]
        }
        var amounts: [(FinancialsYear) -> Double?] = [\.businessProfit, \.businessProfitChange]
        if terms != nil {
            amounts += [\.salesChangeImpact, \.grossMarginChangeImpact, \.sgaChangeImpact]
        }
        let scale = commonScale(amounts)
        var rows = [
            amount("事業利益", scale: scale) { $0.businessProfit },
            percent("利益率") { $0.businessProfitMargin },
            amount("前年差", scale: scale) { $0.businessProfitChange },
        ]
        if let terms {
            rows += [
                amount(terms.salesFactor, scale: scale) { $0.salesChangeImpact },
                amount(terms.marginFactor, scale: scale) { $0.grossMarginChangeImpact },
                amount(terms.sgaFactor, scale: scale) { $0.sgaChangeImpact },
            ]
        }
        return rows
    }

    /// 資本効率。銀行は ROIC の代わりに RORA。
    func efficiency(ratioName: String) -> [AnalysisTableRow] {
        [percent("ROE") { $0.roe }, percent(ratioName) { $0.roic }]
    }

    /// EPSと純利益。
    var epsNetProfit: [AnalysisTableRow] {
        [
            .init("EPS", unit: Format.currencyName(currency)) { year in
                year.eps.map { Format.groupedNumber($0, fractionDigits: 2) } ?? "—"
            },
            amount("純利益") { $0.netProfit },
        ]
    }

    /// 設備投資と減価償却。2 つの金額は同じ単位にそろえる。
    var capexDepreciation: [AnalysisTableRow] {
        let scale = Format.commonScale(for: years.map(\.capex) + years.map(\.depreciation), currency: currency)
        func scaled(_ label: String, _ value: @escaping (FinancialsYear) -> Double?) -> AnalysisTableRow {
            .init(label, unit: scale?.unit ?? "") { year in
                guard let scale else { return "—" }
                return Format.scaledYen(value(year), scale: scale)
            }
        }
        return [
            scaled("設備投資") { $0.capex },
            scaled("減価償却費") { $0.depreciation },
        ]
    }

    /// 財務の健全性。
    var cashAllocation: [AnalysisTableRow] {
        let scale = commonScale(\.cfc, \.netCash)
        return [
            amount("フリーCF", scale: scale) { $0.cfc },
            amount("ネットキャッシュ", scale: scale) { $0.netCash },
        ]
    }

    /// 従業員数。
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
        amount(label, scale: commonScale([value]), value)
    }

    /// 金額の項目を、渡した単位で出す。同じ表の金額の行は同じ単位にそろえる。
    func amount(
        _ label: String, scale: Format.YenScale?, _ value: @escaping (FinancialsYear) -> Double?
    ) -> AnalysisTableRow {
        .init(label, unit: scale?.unit ?? "") { year in
            guard let scale else { return "—" }
            return Format.scaledYen(value(year), scale: scale)
        }
    }

    /// 渡した金額すべて（全年度）に共通の単位。
    func commonScale(_ values: (FinancialsYear) -> Double?...) -> Format.YenScale? {
        commonScale(values)
    }

    func commonScale(_ values: [(FinancialsYear) -> Double?]) -> Format.YenScale? {
        Format.commonScale(for: values.flatMap { value in years.map(value) }, currency: currency)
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
    @Environment(\.yearValueTableLarge) private var large

    private var shownYears: [FinancialsYear] {
        Array(Format.chronological(years).filter { $0.fyEnd != nil }.suffix(limit).reversed())
    }

    var body: some View {
        if !rows.isEmpty, !shownYears.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: large ? 12 : 10) {
                    GridRow {
                        Text("年度")
                            .gridColumnAlignment(.leading)
                        ForEach(rows) { row in
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(row.label)
                                Text(row.unit.isEmpty ? " " : row.unit)
                                    .font(large ? .subheadline : .footnote)
                                    .foregroundStyle(Theme.idleTab)
                            }
                        }
                    }
                    .font(large ? .body : .subheadline)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    ForEach(Array(shownYears.enumerated()), id: \.element.id) { index, year in
                        Divider().overlay(Color.white.opacity(0.08))
                        GridRow {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(Format.fy(year.fyEnd))
                                firstHalfMark(year)
                            }
                            .foregroundStyle(Theme.textMuted)
                            ForEach(rows) { row in
                                let text = row.value(year)
                                VStack(alignment: .trailing, spacing: 0) {
                                    Text(text)
                                        .foregroundStyle(text.hasPrefix("-") ? Theme.negative : Theme.text)
                                    firstHalfMark(year)
                                }
                            }
                        }
                        .font(valueFont(newest: index == 0))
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

    /// 値の文字。いちばん新しい年度だけ太字にする。
    private func valueFont(newest: Bool) -> Font {
        let base: Font = large ? .title3.monospacedDigit() : .body.monospacedDigit()
        return newest ? base.bold() : base
    }

    /// 上期だけの年度（値も上期のもの）に添える小さな印。
    @ViewBuilder
    private func firstHalfMark(_ year: FinancialsYear) -> some View {
        if year.isFirstHalfOnly {
            Text("上期")
                .font((large ? Font.subheadline : .footnote).weight(.regular))
                .foregroundStyle(Theme.idleTab)
        }
    }
}

// MARK: - 共通

private struct AnalysisCardChromeKey: EnvironmentKey {
    static let defaultValue = true
}

private struct YearValueTableLargeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `true` のとき、年度ごとの数値の表（`YearValueTable`）の文字を一段大きくする（ストーリーの数値の表のカード用）。
    var yearValueTableLarge: Bool {
        get { self[YearValueTableLargeKey.self] }
        set { self[YearValueTableLargeKey.self] = newValue }
    }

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

extension FinancialsYear {
    /// 最新の通期より後の、上期だけの年度。売上高・純利益に上期の値を入れ、グラフと表の右端に置く。
    init(firstHalfOnly half: FirstHalfAmounts, currency: String?) {
        self.init()
        fyEnd = half.fyEnd
        docId = half.docId
        self.currency = currency
        sales = half.sales
        netProfit = half.netProfit
        isFirstHalfOnly = true
    }

    /// 売上高の上期と通期（上期だけの年度は上期の棒 1 本）。
    var salesHalves: HalfStack {
        HalfStack(total: sales, firstHalf: isFirstHalfOnly ? nil : h1Sales)
    }

    /// 純利益の上期と通期（上期だけの年度は上期の棒 1 本）。
    var netProfitHalves: HalfStack {
        HalfStack(total: netProfit, firstHalf: isFirstHalfOnly ? nil : h1NetProfit)
    }
}

/// 1 項目の上期と通期。`firstHalf` が無い年度は `total` の棒 1 本で描く。下期 = 通期 − 上期。
struct HalfStack {
    var total: Double?
    var firstHalf: Double?

    var secondHalf: Double? {
        guard let total, let firstHalf else { return nil }
        return total - firstHalf
    }

    /// 上期と下期で黒字・赤字が違う年。下期を太枠にして上期を包む。
    var isMixed: Bool {
        guard let firstHalf, let secondHalf, firstHalf != 0, secondHalf != 0 else { return false }
        return (firstHalf < 0) != (secondHalf < 0)
    }

    /// 目盛りと単位を決める値（上期・下期・通期）。
    var values: [Double] { [total, firstHalf, secondHalf].compactMap { $0 } }
}

/// 売上高と純利益。通期の 5 年度を、上期（塗り）と下期（斜線）に分けて積む。
/// 最新年度が上期だけの会社は、その右に上期の棒を足す。売上高と純利益は別のグラフで、年度の文字は下に 1 段だけ出す。
struct PerformanceSection: View {
    /// `PerformanceSection.shownYears` で選んだ年度（古い順）。
    var years: [FinancialsYear]
    var currency: String?

    /// グラフに並べる通期の年度数。
    static let fullYears = 5

    /// グラフと表に出す年度。通期の新しい 5 年度と、その後の上期だけの年度（あれば）。古い順。
    static func shownYears(_ years: [FinancialsYear], latestH1: FirstHalfAmounts?, currency: String?) -> [FinancialsYear] {
        var shown = Array(Format.chronological(years).filter { !($0.fyEnd ?? "").isEmpty }.suffix(fullYears))
        if let half = latestH1, half.sales != nil || half.netProfit != nil,
           half.fyEnd > (shown.last?.fyEnd ?? "") {
            shown.append(FinancialsYear(firstHalfOnly: half, currency: currency))
        }
        return shown
    }

    var body: some View {
        AnalysisCard(title: "売上高・純利益") {
            if years.contains(where: { $0.sales != nil || $0.netProfit != nil }) {
                VStack(alignment: .leading, spacing: 10) {
                    HalfStackChart(name: "売上高", years: years, stacks: years.map(\.salesHalves), currency: currency)
                    VStack(alignment: .leading, spacing: 2) {
                        HalfStackChart(
                            name: "純利益", years: years, stacks: years.map(\.netProfitHalves), currency: currency)
                        HalfStackXLabels(years: years)
                    }
                }
                HalfStackLegend(
                    showsNegative: years.contains { year in
                        (year.salesHalves.values + year.netProfitHalves.values).contains { $0 < 0 }
                    })
            }
        }
    }

    /// 凡例の名前。「売上高（左軸・兆円）」のように軸と単位を添える。
    static func axisTitle(_ name: String, side: String, unit: String?) -> String {
        guard let unit, !unit.isEmpty else { return "\(name)（\(side)）" }
        return "\(name)（\(side)・\(unit)）"
    }
}

/// 積み上げ棒の寸法と描き方。売上高・純利益のグラフ、年度の文字、凡例で共通に使う。
private enum HalfStackStyle {
    /// 左の目盛りの文字の幅と、グラフとの間。
    static let axisWidth: CGFloat = 40
    static let axisGap: CGFloat = 6
    static let plotHeight: CGFloat = 120
    /// 上下の目盛りの文字が切れない余白。
    static let verticalInset: CGFloat = 7
    static let barWidth: CGFloat = 24
    /// 黒字・赤字が違う年の上期の棒と、それを包む下期の枠。
    static let innerBarWidth: CGFloat = 20
    static let frameWidth: CGFloat = 30
    /// 下期の枠を上期の端より先まで伸ばし、包んでいるのが見えるようにする分。
    static let framePad: CGFloat = 4
    static let stripeSpacing: CGFloat = 5

    static var plotLeft: CGFloat { axisWidth + axisGap }

    /// 左の目盛りの文字。目盛りの幅に入らない文字（「-10,000」など）は、左が切れないよう縮めて入れる。
    static func drawAxisLabel(_ context: GraphicsContext, _ text: Text, y: CGFloat) {
        let maxWidth = axisWidth - 4
        let resolved = context.resolve(text)
        let width = resolved.measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
        guard width > maxWidth, width > 0 else {
            context.draw(resolved, at: CGPoint(x: maxWidth, y: y), anchor: .trailing)
            return
        }
        var scaled = context
        scaled.translateBy(x: maxWidth, y: y)
        scaled.scaleBy(x: maxWidth / width, y: maxWidth / width)
        scaled.draw(resolved, at: .zero, anchor: .trailing)
    }

    static func color(_ value: Double) -> Color {
        value < 0 ? Theme.negative : ChartStyle.primaryBar
    }

    static func centerX(index: Int, count: Int, width: CGFloat) -> CGFloat {
        let plotWidth = width - plotLeft
        return plotLeft + plotWidth * (CGFloat(index) + 0.5) / CGFloat(max(count, 1))
    }

    static func fill(_ context: GraphicsContext, _ rect: CGRect, color: Color) {
        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
    }

    /// 右上がりの斜線。
    static func stripes(_ context: GraphicsContext, _ rect: CGRect, color: Color) {
        var clipped = context
        clipped.clip(to: Path(roundedRect: rect, cornerRadius: 2))
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += stripeSpacing
        }
        clipped.stroke(path, with: .color(color), lineWidth: 1.5)
    }

    /// 内側に引く枠。
    static func frame(_ context: GraphicsContext, _ rect: CGRect, color: Color, lineWidth: CGFloat) {
        let inset = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        guard inset.width > 0, inset.height > 0 else { return }
        context.stroke(Path(roundedRect: inset, cornerRadius: 2), with: .color(color), lineWidth: lineWidth)
    }

    /// 上期だけの年度の印。
    static let firstHalfMark = "上期"

    /// 年の間の帯の濃さ（上期は塗りに合わせて濃く、下期は斜線に合わせて薄く）。セグメント別の帯と同じ程度。
    static let firstHalfRibbonOpacity = 0.28
    static let secondHalfRibbonOpacity = 0.16

    /// 棒の中の上期・下期の区間（値の下端と上端）と、帯をつなぐ棒の幅。
    struct Segment {
        var from: Double
        var to: Double
        var barWidth: CGFloat

        var value: Double { to - from }
    }

    /// 上期の区間。上期だけの年度は棒全体。黒字・赤字が違う年は細めの上期の棒。
    static func firstHalfSegment(_ stack: HalfStack, isFirstHalfOnly: Bool) -> Segment? {
        if isFirstHalfOnly, let total = stack.total {
            return Segment(from: 0, to: total, barWidth: barWidth)
        }
        guard let first = stack.firstHalf, stack.secondHalf != nil else { return nil }
        return Segment(from: 0, to: first, barWidth: stack.isMixed ? innerBarWidth : barWidth)
    }

    /// 下期の区間（上期の端から通期まで）。黒字・赤字が違う年は、上期を包む太枠の下期。
    static func secondHalfSegment(_ stack: HalfStack) -> Segment? {
        guard let first = stack.firstHalf, let total = stack.total, stack.secondHalf != nil else { return nil }
        return Segment(from: first, to: total, barWidth: stack.isMixed ? frameWidth : barWidth)
    }
}

/// 1 項目（売上高か純利益）の積み上げ棒。上に項目名と単位、左に目盛り。
private struct HalfStackChart: View {
    var name: String
    var years: [FinancialsYear]
    var stacks: [HalfStack]
    var currency: String?

    private var scale: Format.YenScale? {
        Format.commonScale(for: stacks.flatMap(\.values), currency: currency)
    }

    private var ticks: [Double] {
        let values = stacks.flatMap(\.values)
        return NiceTicks.make(lower: values.min() ?? 0, upper: values.max() ?? 0, count: 3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(.footnote)
                    .foregroundStyle(Theme.text)
                Spacer()
                if let unit = scale?.unit {
                    Text(unit)
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                }
            }
            canvas
                .frame(height: HalfStackStyle.plotHeight + HalfStackStyle.verticalInset * 2)
                .accessibilityElement()
                .accessibilityLabel("\(name)の棒グラフ")
                .accessibilityValue(accessibilityText)
        }
    }

    private var accessibilityText: String {
        zip(years, stacks).compactMap { year, stack in
            guard let total = stack.total else { return nil }
            let label = Format.fy(year.fyEnd)
            if year.isFirstHalfOnly {
                return "\(label) 上期 \(Format.autoYen(total, currency: currency))"
            }
            if let first = stack.firstHalf, let second = stack.secondHalf {
                return "\(label) 通期 \(Format.autoYen(total, currency: currency))、"
                    + "上期 \(Format.autoYen(first, currency: currency))、下期 \(Format.autoYen(second, currency: currency))"
            }
            return "\(label) 通期 \(Format.autoYen(total, currency: currency))"
        }
        .joined(separator: "。")
    }

    private var canvas: some View {
        let ticks = self.ticks
        let scale = self.scale
        let stacks = self.stacks
        let years = self.years
        return Canvas { context, size in
            guard let lower = ticks.first, let upper = ticks.last, upper > lower else { return }
            let top = HalfStackStyle.verticalInset
            let height = size.height - HalfStackStyle.verticalInset * 2
            func y(_ value: Double) -> CGFloat { top + height * CGFloat(1 - (value - lower) / (upper - lower)) }

            // 目盛りの線と文字。0 の線だけ実線。
            for tick in ticks {
                var line = Path()
                line.move(to: CGPoint(x: HalfStackStyle.plotLeft, y: y(tick)))
                line.addLine(to: CGPoint(x: size.width, y: y(tick)))
                if tick == 0 {
                    context.stroke(line, with: .color(ChartStyle.zeroLine), lineWidth: 1)
                } else {
                    context.stroke(line, with: .color(ChartStyle.gridColor), style: ChartStyle.grid)
                }
                let text = scale.map { Format.scaledYen(tick, scale: $0) } ?? Format.autoYen(tick)
                HalfStackStyle.drawAxisLabel(context, Text(text).font(.caption2).foregroundStyle(Theme.textMuted), y: y(tick))
            }

            // 年の間の帯（棒の下に描く）。隣の年の上期どうし・下期どうしを、セグメント別売上高と同じ曲線でつなぐ。
            // 黒字どうし・赤字どうしをつなぎ（赤字の帯は赤）、黒字と赤字はつながない（0 をまたぐ帯は描かない）。
            func ribbon(_ left: HalfStackStyle.Segment, _ right: HalfStackStyle.Segment,
                        leftCenter: CGFloat, rightCenter: CGFloat, opacity: Double) {
                guard left.value != 0, right.value != 0, (left.value < 0) == (right.value < 0) else { return }
                let leftX = leftCenter + left.barWidth / 2
                let rightX = rightCenter - right.barWidth / 2
                guard rightX > leftX else { return }
                let midX = (leftX + rightX) / 2
                var path = Path()
                path.move(to: CGPoint(x: leftX, y: y(left.to)))
                path.addCurve(
                    to: CGPoint(x: rightX, y: y(right.to)),
                    control1: CGPoint(x: midX, y: y(left.to)),
                    control2: CGPoint(x: midX, y: y(right.to)))
                path.addLine(to: CGPoint(x: rightX, y: y(right.from)))
                path.addCurve(
                    to: CGPoint(x: leftX, y: y(left.from)),
                    control1: CGPoint(x: midX, y: y(right.from)),
                    control2: CGPoint(x: midX, y: y(left.from)))
                path.closeSubpath()
                context.fill(path, with: .color(HalfStackStyle.color(left.value).opacity(opacity)))
            }
            for index in stacks.indices.dropLast() {
                let next = index + 1
                let leftCenter = HalfStackStyle.centerX(index: index, count: stacks.count, width: size.width)
                let rightCenter = HalfStackStyle.centerX(index: next, count: stacks.count, width: size.width)
                let leftOnly = years.indices.contains(index) && years[index].isFirstHalfOnly
                let rightOnly = years.indices.contains(next) && years[next].isFirstHalfOnly
                if let left = HalfStackStyle.firstHalfSegment(stacks[index], isFirstHalfOnly: leftOnly),
                   let right = HalfStackStyle.firstHalfSegment(stacks[next], isFirstHalfOnly: rightOnly) {
                    ribbon(left, right, leftCenter: leftCenter, rightCenter: rightCenter,
                           opacity: HalfStackStyle.firstHalfRibbonOpacity)
                }
                if !leftOnly, !rightOnly,
                   let left = HalfStackStyle.secondHalfSegment(stacks[index]),
                   let right = HalfStackStyle.secondHalfSegment(stacks[next]) {
                    ribbon(left, right, leftCenter: leftCenter, rightCenter: rightCenter,
                           opacity: HalfStackStyle.secondHalfRibbonOpacity)
                }
            }

            for (index, stack) in stacks.enumerated() {
                let center = HalfStackStyle.centerX(index: index, count: stacks.count, width: size.width)
                /// `a` から `b` までの棒。高さは最低 `minHeight`。
                func bar(_ a: Double, _ b: Double, width: CGFloat, minHeight: CGFloat = 1) -> CGRect {
                    let y1 = y(a)
                    let y2 = y(b)
                    var rect = CGRect(x: center - width / 2, y: min(y1, y2), width: width, height: abs(y2 - y1))
                    if rect.height < minHeight {
                        // 0 から伸びる向きに最低の高さを取る。
                        rect.size.height = minHeight
                        if b < a { rect.origin.y = y1 } else { rect.origin.y = y1 - minHeight }
                    }
                    return rect
                }

                guard let total = stack.total else { continue }
                guard let first = stack.firstHalf, let second = stack.secondHalf else {
                    HalfStackStyle.fill(context, bar(0, total, width: HalfStackStyle.barWidth), color: HalfStackStyle.color(total))
                    continue
                }
                if stack.isMixed {
                    let secondColor = HalfStackStyle.color(second)
                    // 0 を越えた先（通期が下期と同じ側にある年）だけ斜線にする。
                    if total != 0, (total < 0) == (second < 0) {
                        HalfStackStyle.stripes(context, bar(0, total, width: HalfStackStyle.frameWidth), color: secondColor)
                    }
                    HalfStackStyle.fill(
                        context, bar(0, first, width: HalfStackStyle.innerBarWidth, minHeight: 4),
                        color: HalfStackStyle.color(first))
                    // 通期が上期と同じ側に残る年（上期の黒字の一部を下期の赤字が打ち消す年など）は、下期の区間
                    // （上期の端から通期まで）が上期の棒に重なるので、そこに下期の斜線を重ねる（2026-12-15）。
                    if total == 0 || (total < 0) != (second < 0) {
                        HalfStackStyle.stripes(context, bar(first, total, width: HalfStackStyle.frameWidth), color: secondColor)
                    }
                    // 下期の枠は上期の端から通期まで。上期の側は少し先まで伸ばし、上期を包んでいるのを見せる。
                    var frame = bar(first, total, width: HalfStackStyle.frameWidth)
                    if y(first) <= y(total) {
                        frame.origin.y -= HalfStackStyle.framePad
                    }
                    frame.size.height += HalfStackStyle.framePad
                    HalfStackStyle.frame(context, frame, color: secondColor, lineWidth: 2)
                } else {
                    HalfStackStyle.fill(
                        context, bar(0, first, width: HalfStackStyle.barWidth), color: HalfStackStyle.color(first))
                    let secondRect = bar(first, total, width: HalfStackStyle.barWidth)
                    let secondColor = HalfStackStyle.color(second)
                    HalfStackStyle.stripes(context, secondRect, color: secondColor)
                    HalfStackStyle.frame(context, secondRect, color: secondColor, lineWidth: 1)
                }
            }
        }
    }
}

/// グラフの下の年度。上期だけの年度は「上期」を 2 行目に添える。
private struct HalfStackXLabels: View {
    var years: [FinancialsYear]

    var body: some View {
        Canvas { context, size in
            for (index, year) in years.enumerated() {
                let center = HalfStackStyle.centerX(index: index, count: years.count, width: size.width)
                context.draw(
                    Text(Format.fy(year.fyEnd)).font(.caption2).foregroundStyle(Theme.textMuted),
                    at: CGPoint(x: center, y: 0), anchor: .top)
                if year.isFirstHalfOnly {
                    context.draw(
                        Text(HalfStackStyle.firstHalfMark).font(.caption2).foregroundStyle(Theme.textMuted),
                        at: CGPoint(x: center, y: 14), anchor: .top)
                }
            }
        }
        .frame(height: years.contains(where: \.isFirstHalfOnly) ? 28 : 14)
        .accessibilityHidden(true)
    }
}

/// 凡例。上期（塗り）・下期（斜線）の 2 つだけ。赤字の棒があるときは、その下に「赤字の場合は赤い棒で表示します。」の一文を添える
/// （2026-12-15。赤字と、上期と黒字・赤字が違う年の太枠の下期は、凡例の項目にしない）。
private struct HalfStackLegend: View {
    /// 赤字の棒があるか（通期・上期・下期のどれかがマイナス）。無い会社では一文を出さない。
    var showsNegative: Bool

    private enum Swatch {
        case solid(Color)
        case striped(Color)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                item("上期", .solid(ChartStyle.primaryBar))
                item("下期", .striped(ChartStyle.primaryBar))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            if showsNegative {
                Text("赤字の場合は赤い棒で表示します。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    private func item(_ title: String, _ swatch: Swatch) -> some View {
        HStack(spacing: 5) {
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                switch swatch {
                case .solid(let color):
                    HalfStackStyle.fill(context, rect, color: color)
                case .striped(let color):
                    HalfStackStyle.stripes(context, rect, color: color)
                    HalfStackStyle.frame(context, rect, color: color, lineWidth: 1)
                }
            }
            .frame(width: 12, height: 12)
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
        }
        .accessibilityElement(children: .combine)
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
    /// 銀行は要因の名前を銀行の呼び名にする。
    var terms = ProfitTerms(sector: nil)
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

        func title(_ terms: ProfitTerms) -> String {
            switch self {
            case .salesChange: terms.salesFactor
            case .grossMarginChange: terms.marginFactor
            case .sgaChange: terms.sgaFactor
            }
        }

        /// 下軸の表示用。2 行に分けて、隣の棒の名前と干渉しないようにする。
        func axisTitle(_ terms: ProfitTerms) -> String {
            title(terms).replacingOccurrences(of: "要因", with: "\n要因")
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
            } else if years.contains(where: { $0.operatingProfit != nil }) {
                // 売上原価・販管費を開示しない会社（NTT など）は事業利益を作れない。営業利益の推移だけを出す。
                OperatingProfitOnlyChart(years: years, currency: currency)
                let unit = Format.commonScale(for: years.map(\.operatingProfit), currency: currency)?.unit
                ChartLegend(items: [
                    LegendItem(
                        title: unit.map { "営業利益（\($0)）" } ?? "営業利益",
                        color: ChartStyle.primaryBar, shape: .bar),
                ])
            }
        }
        .sheet(isPresented: $showsInfo) {
            ProfitBridgeExplainer(years: years, currency: currency, terms: terms)
                .presentationDetents([.large])
        }
        // 要因分解を開いている間は、グラフが横にスライドする。ストーリーの左右スワイプ（会社送り）を止める合図。
        .preference(key: ChartScrollsHorizontallyKey.self, value: expandedYearID != nil)
        // 説明のシートを開いている間は、ストーリーのカードを自動で送らない。
        .preference(key: StoryHoldsAutoAdvanceKey.self, value: showsInfo)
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
    private func factorTitle(of slot: String) -> String? {
        FactorKind.allCases.first { slot.hasSuffix("|\($0.rawValue)") }?.axisTitle(terms)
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
                if let slot = value.as(String.self), yearLabels.contains(slot) || (showsExpanded && factorTitle(of: slot) != nil) {
                    AxisValueLabel {
                        Text(factorTitle(of: slot) ?? slot)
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
            .accessibilityLabel(factor.kind.title(terms))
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

// MARK: - EPSと純利益

/// EPSと純利益。EPS（棒・左軸）と純利益（折れ線・右軸）を重ねる。
/// EPS の伸びが、純利益の増加によるのか、株数の減少（自社株消却）によるのかを見比べる。
/// ROE は資本効率のカードだけに出す。
struct EpsNetProfitSection: View {
    var code: String
    var years: [FinancialsYear]
    var currency: String?

    var body: some View {
        AnalysisCard(title: "EPSと純利益") {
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
                epsNetProfitChart
                ChartLegend(items: [
                    LegendItem(
                        title: "EPS（左軸）", color: ChartStyle.primaryBar, shape: .bar,
                        detail: years.last { $0.eps != nil }.flatMap { $0.eps }.map {
                            Format.groupedNumber($0, fractionDigits: 2) + Format.currencyName(currency)
                        }),
                    LegendItem(
                        title: PerformanceSection.axisTitle("純利益", side: "右軸", unit: netScale?.unit),
                        color: ChartStyle.line, shape: .line),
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

    // MARK: EPS と純利益

    private var netScale: Format.YenScale? {
        Format.commonScale(for: years.map(\.netProfit), currency: currency)
    }

    private var epsTicks: [Double] {
        let values = years.compactMap(\.eps)
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    private var netTicks: [Double] {
        let values = years.compactMap(\.netProfit)
        return ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0)
    }

    /// 純利益を左軸（EPS）の目盛りへ重ねる倍率。0 は共通。両軸の上端・下端がそろう倍率の小さい方を使い、はみ出しを防ぐ。
    private var netFactor: Double {
        var ratios: [Double] = []
        let epsUpper = epsTicks.max() ?? 0, epsLower = epsTicks.min() ?? 0
        let netUpper = netTicks.max() ?? 0, netLower = netTicks.min() ?? 0
        if epsUpper > 0, netUpper > 0 { ratios.append(epsUpper / netUpper) }
        if epsLower < 0, netLower < 0 { ratios.append(epsLower / netLower) }
        return ratios.min() ?? 1
    }

    private var epsDomain: ClosedRange<Double> {
        let factor = netFactor
        let lower = min(epsTicks.min() ?? 0, (netTicks.min() ?? 0) * factor)
        let upper = max(epsTicks.max() ?? 0, (netTicks.max() ?? 0) * factor)
        let pad = (upper - lower) * 0.05
        return (lower - (lower < 0 ? pad : 0))...(upper + pad)
    }

    private var epsNetProfitChart: some View {
        let factor = netFactor
        let netPoints = ChartMath.linePoints(years) { $0.netProfit }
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
            ForEach(netPoints) { point in
                LineMark(
                    x: .value("年度", point.label),
                    y: .value("純利益", point.value * factor),
                    series: .value("線", "net-\(point.run)")
                )
                .foregroundStyle(ChartStyle.line)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                PointMark(x: .value("年度", point.label), y: .value("純利益", point.value * factor))
                    .foregroundStyle(ChartStyle.line)
                    .symbolSize(40)
                    .accessibilityLabel("\(point.label) 純利益")
                    .accessibilityValue(Format.autoYen(point.value, currency: currency))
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
            AxisMarks(position: .trailing, values: netTicks.map { $0 * factor }) { value in
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        let amount = factor == 0 ? 0 : number / factor
                        Text(netScale.map { Format.scaledYen(amount, scale: $0) } ?? Format.autoYen(amount))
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
                if ratioName == "RORA" { roraNote }
            }
        }
    }

    /// 銀行だけに出す RORA の説明。ROIC の枠に RORA を出していることを読み手に伝える。
    private var roraNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("RORA（リスク・アセット利益率）")
                .font(.footnote.bold())
                .foregroundStyle(Theme.text)
            Text("純利益をリスク・アセット（損の出やすさで重みづけした貸出や有価証券など）で割った比率です。銀行業ではROICに代えて、RORAを表示しています。")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.textMuted.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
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

// MARK: - 従業員数

/// 従業員数の推移（棒・左軸）と、従業員 1 人あたり売上高の推移（折れ線・右軸）を 1 枚に重ねる。
struct ProductivitySection: View {
    var years: [FinancialsYear]
    var currency: String?

    private var hasEmployees: Bool { years.contains { $0.employees != nil } }
    private var hasSalesPerEmployee: Bool { years.contains { Self.salesPerEmployee($0) != nil } }

    var body: some View {
        AnalysisCard(title: "従業員数") {
            if hasEmployees || hasSalesPerEmployee {
                chart
                ChartLegend(items: [
                    LegendItem(title: "従業員数（左軸）", color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(
                        title: PerformanceSection.axisTitle("1人あたり売上高", side: "右軸", unit: scale?.unit),
                        color: ChartStyle.line, shape: .line),
                ])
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

// MARK: - 設備投資と減価償却

/// 設備投資と減価償却。設備投資（明るい灰色）と減価償却費（濃い灰色）の棒を年度ごとに並べる。
/// 設備投資が償却を上回り続けていれば、設備を増やしている（将来への投資を続けている）と読める。
/// どちらも CF 計算書の値（設備投資は取得による支出、減価償却費は営業CFの行）。
struct CapexDepreciationSection: View {
    var years: [FinancialsYear]
    var currency: String?

    var body: some View {
        AnalysisCard(title: "設備投資と減価償却") {
            if years.contains(where: { $0.capex != nil || $0.depreciation != nil }) {
                chart
                // 2 本の棒は同じ単位の 1 本の軸。単位は凡例に添える。
                ChartLegend(items: [
                    LegendItem(title: Self.legendTitle("設備投資", unit: scale?.unit), color: ChartStyle.primaryBar, shape: .bar),
                    LegendItem(title: Self.legendTitle("減価償却費", unit: scale?.unit), color: ChartStyle.secondaryBar, shape: .bar),
                ])
            } else {
                AnalysisNote(text: "設備投資と減価償却費の開示がありません。")
            }
        }
    }

    private static func legendTitle(_ name: String, unit: String?) -> String {
        guard let unit, !unit.isEmpty else { return name }
        return "\(name)（\(unit)）"
    }

    private var scale: Format.YenScale? {
        Format.commonScale(for: years.map(\.capex) + years.map(\.depreciation), currency: currency)
    }

    private var chart: some View {
        let labels = years.map { Format.fy($0.fyEnd) }
        let scale = self.scale
        return Chart {
            ForEach(years) { year in
                let label = Format.fy(year.fyEnd)
                if let capex = year.capex {
                    BarMark(x: .value("年度", label), y: .value("金額", capex), width: .fixed(12))
                        .position(by: .value("系列", "1設備投資"))
                        .foregroundStyle(ChartStyle.primaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) 設備投資")
                        .accessibilityValue(Format.autoYen(capex, currency: currency))
                }
                if let depreciation = year.depreciation {
                    BarMark(x: .value("年度", label), y: .value("金額", depreciation), width: .fixed(12))
                        .position(by: .value("系列", "2減価償却費"))
                        .foregroundStyle(ChartStyle.secondaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) 減価償却費")
                        .accessibilityValue(Format.autoYen(depreciation, currency: currency))
                }
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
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

// MARK: - 財務の健全性

/// 財務の健全性。フリーCF とネットキャッシュの推移を棒で並べる。
struct CashAllocationSection: View {
    var years: [FinancialsYear]
    var currency: String?
    var body: some View {
        AnalysisCard(title: "財務の健全性") {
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

/// 事業利益の分解で使う呼び名。銀行は業務粗利益 − 営業経費で事業利益を出すので、呼び名だけ銀行のものにする。
/// 事業利益という言い方は銀行でも変えない。
struct ProfitTerms {
    var isBank: Bool

    init(sector: String?) {
        isBank = sector == "銀行業"
    }

    var sales: String { isBank ? "経常収益" : "売上高" }
    var grossProfit: String { isBank ? "業務粗利益" : "売上総利益（粗利益）" }
    var grossMargin: String { isBank ? "粗利益率" : "粗利率" }
    var sga: String { isBank ? "営業経費" : "販管費" }
    /// 売上（経常収益）から粗利を引いた残り。
    var cost: String { isBank ? "資金調達費用など" : "売上原価" }
    var salesFactor: String { isBank ? "経常収益要因" : "売上要因" }
    var marginFactor: String { isBank ? "粗利益率要因" : "利益率要因" }
    var sgaFactor: String { isBank ? "営業経費要因" : "販管費要因" }
}

/// 事業利益の要因分解の説明。i ボタンから開くシート。文章では説明せず、その会社の直近の年の数字で図にする。
struct ProfitBridgeExplainer: View {
    @Environment(\.dismiss) private var dismiss
    var years: [FinancialsYear]
    var currency: String?
    var terms: ProfitTerms
    /// 大画面の全画面表示では、シートではなくカードの中へ並べる（ナビ・閉じるなし）。
    var embedded = false

    /// 図にする年（3 つの要因がそろう最新の年）とその前年。
    private var pair: (prior: FinancialsYear, current: FinancialsYear)? {
        let sorted = Format.chronological(years)
        for index in sorted.indices.reversed() where index > 0 {
            let current = sorted[index]
            let prior = sorted[index - 1]
            if current.salesChangeImpact != nil, current.grossMarginChangeImpact != nil, current.sgaChangeImpact != nil,
               current.businessProfit != nil, prior.businessProfit != nil {
                return (prior, current)
            }
        }
        return nil
    }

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
        VStack(alignment: .leading, spacing: 26) {
            if let pair {
                let yenScale = commonScale(pair)
                let format: (Double) -> String = { value in
                    yenScale.map { Format.scaledYen(value, scale: $0) + $0.unit } ?? Format.autoYen(value, currency: currency)
                }
                Text("\(Format.fy(pair.current.fyEnd))期")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.textMuted)
                if terms.isBank {
                    block("銀行での呼び名") { BankTermMap() }
                }
                if let bar = ProfitDefinitionBar(year: pair.current, terms: terms, format: format) {
                    block("事業利益とは") { bar }
                }
                if let area = GrossProfitArea(prior: pair.prior, current: pair.current, terms: terms, format: format) {
                    block(
                        "\(terms.grossProfit)の増減を2つに分ける",
                        caption: "\(terms.grossProfit)＝\(terms.sales)×\(terms.grossMargin)"
                    ) { area }
                }
                if let sga = SgaChangeBars(prior: pair.prior, current: pair.current, terms: terms, format: format) {
                    block(terms.sgaFactor, caption: "\(terms.sga)が増えると減益、減ると増益") { sga }
                }
                block("3つを足すと前期からの増減") {
                    ProfitBridgeChart(prior: pair.prior, current: pair.current, terms: terms, format: format)
                }
            } else {
                Text("事業利益＝\(terms.grossProfit)−\(terms.sga)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
            }
        }
    }

    private func block<Content: View>(
        _ title: String, caption: String? = nil, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.text)
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                }
            }
            content()
        }
    }

    /// 図の金額は 1 つの単位にそろえる。
    private func commonScale(_ pair: (prior: FinancialsYear, current: FinancialsYear)) -> Format.YenScale? {
        let values: [Double?] = [pair.current.sales, pair.prior.sales, pair.current.grossProfit, pair.current.businessProfit]
        return Format.commonScale(for: values, currency: currency)
    }
}

/// 銀行の呼び名の対応（一般の会社 → 銀行）。
private struct BankTermMap: View {
    private let general = ProfitTerms(sector: nil)
    private let bank = ProfitTerms(sector: "銀行業")

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text("一般の会社")
                Color.clear.frame(width: 14, height: 1)
                Text("銀行")
            }
            .font(.caption)
            .foregroundStyle(Theme.textMuted)
            ForEach([(general.sales, bank.sales), (general.grossProfit, bank.grossProfit), (general.sga, bank.sga)], id: \.0) { pair in
                GridRow {
                    cell(pair.0, highlighted: false)
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                    cell(pair.1, highlighted: true)
                }
            }
        }
    }

    private func cell(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(.footnote.weight(highlighted ? .semibold : .regular))
            .foregroundStyle(highlighted ? Theme.text : Theme.textMuted)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(highlighted ? Theme.positive.opacity(0.18) : Color.white.opacity(0.07)))
    }
}

/// 事業利益の中身。売上を、原価・販管費・事業利益の帯に分ける。
private struct ProfitDefinitionBar: View {
    var sales: Double
    var grossProfit: Double
    var sga: Double
    var businessProfit: Double
    /// 開示の営業利益。事業利益と違うときだけ並べる。
    var operatingProfit: Double?
    var terms: ProfitTerms
    var format: (Double) -> String

    init?(year: FinancialsYear, terms: ProfitTerms, format: @escaping (Double) -> String) {
        guard let sales = year.sales, let grossProfit = year.grossProfit, let sga = year.sga,
              let businessProfit = year.businessProfit,
              sales > 0, grossProfit >= 0, grossProfit <= sales, sga >= 0, businessProfit >= 0
        else { return nil }
        self.sales = sales
        self.grossProfit = grossProfit
        self.sga = sga
        self.businessProfit = businessProfit
        if !terms.isBank, let op = year.operatingProfit, abs(op - businessProfit) > abs(businessProfit) * 0.005 {
            operatingProfit = op
        }
        self.terms = terms
        self.format = format
    }

    private var parts: [(name: String, value: Double, color: Color)] {
        [
            (terms.cost, sales - grossProfit, Color.white.opacity(0.16)),
            (terms.sga, sga, ChartStyle.secondaryBar),
            ("事業利益", businessProfit, ChartStyle.primaryBar),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 棒全体が売上高。上に棒の端から端までの括弧を引き、その上に売上高を出す。
            Text("\(terms.sales) \(format(sales))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity)
            GeometryReader { proxy in
                let width = proxy.size.width
                let costEnd = width * CGFloat((sales - grossProfit) / sales)
                VStack(alignment: .leading, spacing: 4) {
                    // 売上高の範囲を示す括弧（棒の全体）。
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 6))
                        path.addLine(to: CGPoint(x: 0, y: 1))
                        path.addLine(to: CGPoint(x: width - 2, y: 1))
                        path.addLine(to: CGPoint(x: width - 2, y: 6))
                    }
                    .stroke(Theme.textMuted, lineWidth: 1)
                    .frame(height: 6)
                    HStack(spacing: 0) {
                        ForEach(parts, id: \.name) { part in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(part.color)
                                .padding(.trailing, 2)
                                .frame(width: width * CGFloat(part.value / sales))
                        }
                    }
                    .frame(height: 28)
                    // 粗利の範囲を示す括弧。
                    Path { path in
                        path.move(to: CGPoint(x: costEnd, y: 0))
                        path.addLine(to: CGPoint(x: costEnd, y: 5))
                        path.addLine(to: CGPoint(x: width - 2, y: 5))
                        path.addLine(to: CGPoint(x: width - 2, y: 0))
                    }
                    .stroke(Theme.textMuted, lineWidth: 1)
                    .frame(height: 6)
                }
            }
            .frame(height: 48)
            Text("\(terms.grossProfit) \(format(grossProfit))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(spacing: 6) {
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(part.color)
                            .frame(width: 10, height: 10)
                        Text(part.name)
                        Spacer()
                        Text(format(part.value))
                            .monospacedDigit()
                    }
                }
                if let operatingProfit {
                    Divider().overlay(Color.white.opacity(0.12))
                    HStack {
                        Text("開示の営業利益")
                        Spacer()
                        Text(format(operatingProfit))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Theme.textMuted)
                }
            }
            .font(.footnote)
            .foregroundStyle(Theme.text)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 粗利 ＝ 売上 × 粗利率 を面積で描く（横が売上、縦が粗利率）。前期の粗利の四角に、
/// 売上が増えた分（売上要因）と、粗利率が変わった分（利益率要因）を足し引きした形で見せる。
private struct GrossProfitArea: View {
    var s0: Double
    var s1: Double
    var m0: Double
    var m1: Double
    var gp0: Double
    var salesFactor: Double
    var marginFactor: Double
    var terms: ProfitTerms
    var format: (Double) -> String

    init?(prior: FinancialsYear, current: FinancialsYear, terms: ProfitTerms, format: @escaping (Double) -> String) {
        guard let s0 = prior.sales, let s1 = current.sales, let gp0 = prior.grossProfit, let gp1 = current.grossProfit,
              let salesFactor = current.salesChangeImpact, let marginFactor = current.grossMarginChangeImpact,
              s0 > 0, s1 > 0, gp0 > 0, gp1 > 0
        else { return nil }
        self.s0 = s0
        self.s1 = s1
        self.m0 = gp0 / s0
        self.m1 = gp1 / s1
        self.gp0 = gp0
        self.salesFactor = salesFactor
        self.marginFactor = marginFactor
        self.terms = terms
        self.format = format
    }

    private func signed(_ value: Double) -> String { (value > 0 ? "+" : "") + format(value) }

    var body: some View {
        Canvas { context, size in
            // 左は「66.6%」が太字でも切れない幅を取る。上は、粗利率の文字を上下にずらしても切れない余白。
            let left: CGFloat = 56
            let right: CGFloat = 100
            let top: CGFloat = 14
            let bottom: CGFloat = 22
            let plotWidth = size.width - left - right
            let plotHeight = size.height - top - bottom
            let salesMax = max(s0, s1)
            let marginMax = max(m0, m1) * 1.12
            func x(_ sales: Double) -> CGFloat { left + plotWidth * CGFloat(sales / salesMax) }
            func y(_ margin: Double) -> CGFloat { top + plotHeight * CGFloat(1 - margin / marginMax) }
            let base = top + plotHeight
            let ctx = context
            func paint(_ rect: CGRect, positive: Bool) {
                if positive {
                    ctx.fill(Path(rect), with: .color(Theme.positive))
                } else {
                    // 減った分は前期の四角に重ね、赤い枠で囲む。
                    ctx.fill(Path(rect), with: .color(Theme.negative.opacity(0.4)))
                    ctx.stroke(Path(rect), with: .color(Theme.negative), lineWidth: 1)
                }
            }
            // 軸。
            var axes = Path()
            axes.move(to: CGPoint(x: left, y: top))
            axes.addLine(to: CGPoint(x: left, y: base))
            axes.addLine(to: CGPoint(x: left + plotWidth, y: base))
            ctx.stroke(axes, with: .color(ChartStyle.gridColor), lineWidth: 1)
            // 前期の粗利 ＝ 前期売上 × 前期粗利率。
            ctx.fill(Path(CGRect(x: left, y: y(m0), width: x(s0) - left, height: base - y(m0))), with: .color(Color.white.opacity(0.22)))
            // 売上要因 ＝ 売上の増減 × 前期粗利率。
            let strip = CGRect(x: x(min(s0, s1)), y: y(m0), width: abs(x(s1) - x(s0)), height: base - y(m0))
            paint(strip, positive: s1 >= s0)
            // 利益率要因 ＝ 当期売上 × 粗利率の増減。
            let band = CGRect(x: left, y: y(max(m0, m1)), width: x(s1) - left, height: abs(y(m1) - y(m0)))
            paint(band, positive: m1 >= m0)
            // 前期の粗利の文字。
            let centerX = (left + x(min(s0, s1))) / 2
            let centerY = (y(min(m0, m1)) + base) / 2
            ctx.draw(Text("前期の粗利").font(.caption2.bold()).foregroundStyle(Theme.text), at: CGPoint(x: centerX, y: centerY - 7))
            ctx.draw(Text(format(gp0)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.text), at: CGPoint(x: centerX, y: centerY + 8))
            // 右の名前と金額。引き出し線で図の部分とつなぐ。
            func callout(_ title: String, _ value: Double, fromX: CGFloat, atY: CGFloat) {
                var leader = Path()
                leader.move(to: CGPoint(x: fromX + 3, y: atY))
                leader.addLine(to: CGPoint(x: left + plotWidth + 12, y: atY))
                ctx.stroke(leader, with: .color(Theme.textMuted.opacity(0.7)), lineWidth: 0.8)
                ctx.draw(
                    Text(title).font(.caption2.bold()).foregroundStyle(Theme.text),
                    at: CGPoint(x: left + plotWidth + 16, y: atY - 7), anchor: .leading)
                ctx.draw(
                    Text(signed(value)).font(.caption2.monospacedDigit().bold())
                        .foregroundStyle(value >= 0 ? Theme.positive : Theme.negative),
                    at: CGPoint(x: left + plotWidth + 16, y: atY + 7), anchor: .leading)
            }
            callout(terms.marginFactor, marginFactor, fromX: x(s1), atY: band.midY)
            callout(terms.salesFactor, salesFactor, fromX: max(x(s0), x(s1)), atY: max(band.maxY + 26, (y(m0) + base) / 2 + 14))
            // 縦軸の粗利率。前期はグレー、当期は白の太字。近くて重なるときは、高い方を上へ、低い方を下へ離す。
            var priorY = y(m0)
            var currentY = y(m1)
            let labelGap: CGFloat = 14
            if abs(currentY - priorY) < labelGap {
                let middle = (currentY + priorY) / 2
                let upper = middle - labelGap / 2
                let lower = middle + labelGap / 2
                if m1 >= m0 {
                    currentY = upper
                    priorY = lower
                } else {
                    currentY = lower
                    priorY = upper
                }
            }
            ctx.draw(
                Text(Format.percent(m0 * 100)).font(.caption2.monospacedDigit()).foregroundStyle(Theme.textMuted),
                at: CGPoint(x: left - 6, y: priorY), anchor: .trailing)
            ctx.draw(
                Text(Format.percent(m1 * 100)).font(.caption2.monospacedDigit().bold()).foregroundStyle(Theme.text),
                at: CGPoint(x: left - 6, y: currentY), anchor: .trailing)
            // 下の売上。粗利率と同じく、前期はグレー、当期は白の太字。
            let salesLine = Text("\(terms.sales) \(format(s0)) → ").foregroundStyle(Theme.textMuted)
                + Text(format(s1)).bold().foregroundStyle(Theme.text)
            ctx.draw(
                salesLine.font(.caption2.monospacedDigit()),
                at: CGPoint(x: left + plotWidth / 2, y: base + 12), anchor: .center)
        }
        .frame(height: 190)
        .accessibilityElement()
        .accessibilityLabel("\(terms.salesFactor) \(signed(salesFactor))、\(terms.marginFactor) \(signed(marginFactor))")
    }
}

/// 販管費（営業経費）の前期と当期。増えた分が減益、減った分が増益。
private struct SgaChangeBars: View {
    var prior: Double
    var current: Double
    var factor: Double
    var terms: ProfitTerms
    var format: (Double) -> String

    init?(prior: FinancialsYear, current: FinancialsYear, terms: ProfitTerms, format: @escaping (Double) -> String) {
        guard let p = prior.sga, let c = current.sga, let factor = current.sgaChangeImpact, max(p, c) > 0 else { return nil }
        self.prior = p
        self.current = c
        self.factor = factor
        self.terms = terms
        self.format = format
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            GeometryReader { proxy in
                let barMax = proxy.size.width - 110
                VStack(alignment: .leading, spacing: 8) {
                    ForEach([("前期", prior), ("当期", current)], id: \.0) { row in
                        HStack(spacing: 6) {
                            Text(row.0)
                                .foregroundStyle(Theme.textMuted)
                                .frame(width: 30, alignment: .leading)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(ChartStyle.secondaryBar)
                                .frame(width: max(barMax * CGFloat(row.1 / max(prior, current)), 2), height: 18)
                            Text(format(row.1))
                                .monospacedDigit()
                                .foregroundStyle(Theme.text)
                        }
                    }
                }
            }
            .frame(height: 44)
            VStack(alignment: .trailing, spacing: 2) {
                Text(terms.sgaFactor)
                    .font(.caption2.bold())
                    .foregroundStyle(Theme.text)
                Text((factor > 0 ? "+" : "") + format(factor))
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(factor >= 0 ? Theme.positive : Theme.negative)
            }
        }
        .font(.caption2)
        .accessibilityElement(children: .combine)
    }
}

/// 前期の事業利益 → 3 つの要因 → 当期の事業利益 のウォーターフォール。
private struct ProfitBridgeChart: View {
    private struct Bar: Identifiable {
        var title: String
        var start: Double
        var end: Double
        var label: String
        var isTotal: Bool
        var id: String { title }
    }

    private let bars: [Bar]

    init(prior: FinancialsYear, current: FinancialsYear, terms: ProfitTerms, format: @escaping (Double) -> String) {
        let start = prior.businessProfit ?? 0
        let end = current.businessProfit ?? 0
        let factors: [(String, Double)] = [
            (terms.salesFactor, current.salesChangeImpact ?? 0),
            (terms.marginFactor, current.grossMarginChangeImpact ?? 0),
            (terms.sgaFactor, current.sgaChangeImpact ?? 0),
        ]
        var bars = [Bar(title: "\(Format.fy(prior.fyEnd))期", start: 0, end: start, label: format(start), isTotal: true)]
        var running = start
        for (title, value) in factors {
            bars.append(
                Bar(
                    title: title.replacingOccurrences(of: "要因", with: "\n要因"), start: running, end: running + value,
                    label: (value > 0 ? "+" : "") + format(value), isTotal: false))
            running += value
        }
        bars.append(Bar(title: "\(Format.fy(current.fyEnd))期", start: 0, end: end, label: format(end), isTotal: true))
        self.bars = bars
    }

    private var domain: ClosedRange<Double> {
        let values: [Double] = bars.flatMap { bar -> [Double] in [bar.start, bar.end] } + [0]
        let lower = values.min() ?? 0
        let upper = values.max() ?? 0
        let pad = max(upper - lower, 1) * 0.15
        return (lower < 0 ? lower - pad : 0)...(upper + pad)
    }

    var body: some View {
        Chart {
            ForEach(bars) { bar in
                BarMark(
                    x: .value("項目", bar.title), yStart: .value("金額", bar.start), yEnd: .value("金額", bar.end),
                    width: .fixed(30)
                )
                .foregroundStyle(bar.isTotal ? ChartStyle.primaryBar : (bar.end >= bar.start ? Theme.positive : Theme.negative))
                .cornerRadius(3)
                .annotation(position: bar.end >= bar.start ? .top : .bottom, spacing: 2) {
                    Text(bar.label)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(bar.isTotal ? Theme.text : (bar.end >= bar.start ? Theme.positive : Theme.negative))
                }
            }
            // 各段の終点から次の段へ点線でつなぐ。
            ForEach(Array(bars.dropLast().enumerated()), id: \.element.id) { index, bar in
                let next = bars[index + 1]
                LineMark(x: .value("項目", bar.title), y: .value("金額", bar.end), series: .value("線", "e-\(index)"))
                    .foregroundStyle(ChartStyle.gridColor)
                    .lineStyle(ChartStyle.grid)
                LineMark(x: .value("項目", next.title), y: .value("金額", bar.end), series: .value("線", "e-\(index)"))
                    .foregroundStyle(ChartStyle.gridColor)
                    .lineStyle(ChartStyle.grid)
            }
        }
        .chartXScale(domain: bars.map(\.title))
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let title = value.as(String.self) {
                        Text(title)
                            .font(.system(size: 10))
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


/// 事業利益を作れない会社（売上原価・販管費を開示しない会社）用。営業利益の推移だけを棒で出す。
/// ダブルタップすると、要因分解はできない旨を画面上部に出す（グラフには重ねない）。
private struct OperatingProfitOnlyChart: View {
    var years: [FinancialsYear]
    var currency: String?
    @Environment(\.showScreenToast) private var showScreenToast

    var body: some View {
        let scale = Format.commonScale(for: years.map(\.operatingProfit), currency: currency)
        return Chart {
            ForEach(years) { year in
                if let profit = year.operatingProfit {
                    let label = Format.fy(year.fyEnd)
                    BarMark(x: .value("年度", label), y: .value("金額", profit), width: .fixed(16))
                        .foregroundStyle(ChartStyle.primaryBar)
                        .cornerRadius(3)
                        .accessibilityLabel("\(label) 営業利益")
                        .accessibilityValue(Format.autoYen(profit, currency: currency))
                }
            }
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        // 縦軸は全年度で共通の単位（兆円・億円など）の数字にする。指数表記（1.0E12）にしない。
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
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            showScreenToast?(
                WatchToast(
                    message: "この会社は売上原価・販管費を開示していないため、要因分解できません",
                    symbol: "info.circle"))
        }
    }
}
