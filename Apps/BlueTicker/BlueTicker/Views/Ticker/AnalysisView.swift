import Charts
import SwiftUI
import UIKit

/// 銘柄の分析結果。売上高・純利益、利益率、セグメント、地域、資本効率、EPS、キャッシュ創出力、
/// 財務の健全性、従業員数（9 枚）を縦に並べ、スクロールで見る。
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
        let isBank = response.sector == "銀行業"
        // 銀行の `sales` は経常収益なので、その名前で出す。
        let salesName = isBank ? "経常収益" : "売上高"
        let healthKind = FinancialHealthKind(sector: response.sector)
        let showsCashPower = CashPowerSection.isShown(sector: response.sector)
        let currency = response.currency ?? Format.latestYear(response.years)?.currency
        // 売上高・純利益だけは通期 5 年度と、その後の上期だけの年度を出す。
        let performanceYears = PerformanceSection.shownYears(
            response.years, latestH1: response.latestH1, currency: currency)
        return ScrollView {
            switch layout {
            case .single:
                VStack(spacing: Theme.cardContentInset) {
                    if let header { header }
                    PerformanceSection(years: performanceYears, currency: currency, salesName: salesName)
                    BusinessProfitSection(years: years, currency: currency, isBank: isBank)
                    BreakdownSections(model: breakdown, isBank: isBank)
                    EfficiencyEpsSection(years: years, currency: currency, ratioName: ratioName)
                    if showsCashPower { CashPowerSection(years: years, currency: currency) }
                    FinancialHealthSection(years: years, kind: healthKind)
                    ProductivitySection(years: years, currency: currency, salesName: salesName)
                }
                .padding(Theme.cardContentInset)
            case .twoColumn:
                HStack(alignment: .top, spacing: Theme.cardContentInset) {
                    VStack(spacing: Theme.cardContentInset) {
                        PerformanceSection(years: performanceYears, currency: currency, salesName: salesName)
                        BreakdownSections(model: breakdown, isBank: isBank)
                        ProductivitySection(years: years, currency: currency, salesName: salesName)
                    }
                    VStack(spacing: Theme.cardContentInset) {
                        BusinessProfitSection(years: years, currency: currency, isBank: isBank)
                        EfficiencyEpsSection(years: years, currency: currency, ratioName: ratioName)
                        if showsCashPower { CashPowerSection(years: years, currency: currency) }
                        FinancialHealthSection(years: years, kind: healthKind)
                    }
                }
                .padding(Theme.cardContentInset)
            case .waterfall:
                let b = FullCardBuilder(years: years, currency: currency)
                let rows = AnalysisTableRows(years: years, currency: currency)
                // 全画面: グラフ（左）と数値の表（右）を 1 枚のカードにまとめ、同じ幅のカードを縦に並べる。
                VStack(spacing: Theme.cardContentInset) {
                    b.mergedCard(
                        PerformanceSection(years: performanceYears, currency: currency, salesName: salesName),
                        rows: AnalysisTableRows(years: performanceYears, currency: currency).performance(salesName: salesName),
                        tableYears: performanceYears)
                    b.mergedCard(
                        BusinessProfitSection(years: years, currency: currency, isBank: isBank),
                        rows: rows.businessProfit(isBank: isBank))
                    BreakdownSections(model: breakdown, isBank: isBank)
                    b.mergedCard(
                        EfficiencyEpsSection(years: years, currency: currency, ratioName: ratioName),
                        rows: rows.efficiencyEps(ratioName: ratioName))
                    if showsCashPower {
                        b.mergedCard(CashPowerSection(years: years, currency: currency), rows: rows.cashPower)
                    }
                    b.mergedCard(
                        FinancialHealthSection(years: years, kind: healthKind),
                        rows: rows.financialHealth(kind: healthKind))
                    b.mergedCard(ProductivitySection(years: years, currency: currency, salesName: salesName), rows: rows.productivity(salesName: salesName))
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
    func performance(salesName: String) -> [AnalysisTableRow] {
        let scale = commonScale(\.sales, \.netProfit)
        return [
            amount(salesName, scale: scale) { $0.sales },
            amount("純利益", scale: scale) { $0.netProfit },
            percent("純利益率") { Format.netProfitMargin($0) },
        ]
    }

    /// 売上原価・販管費を開示しない会社（NTT など）は事業利益を作れないので、営業利益の推移だけを出す。
    var showsOperatingProfitOnly: Bool {
        !years.contains { $0.businessProfit != nil } && years.contains { $0.operatingProfit != nil }
    }

    /// 利益率。粗利率・事業利益率・純利益率（売上高に対する割合）と事業利益の金額。
    /// 事業利益を作れない会社は営業利益・営業利益率・純利益率にする。
    /// 銀行の事業利益は業務純益、粗利は業務粗利益、売上高は経常収益なので、その名前で出す。
    func businessProfit(isBank: Bool) -> [AnalysisTableRow] {
        if showsOperatingProfitOnly {
            let scale = commonScale(\.operatingProfit)
            return [
                amount("営業利益", scale: scale) { $0.operatingProfit },
                percent("営業利益率") { Format.operatingProfitMargin($0) },
                percent("純利益率") { Format.netProfitMargin($0) },
            ]
        }
        var rows = [amount(isBank ? "業務純益" : "事業利益") { $0.businessProfit }]
        // 銀行の率は名前が長いので、表では分母を単位の行に分ける。
        func margin(_ label: String, _ bankLabel: String, _ value: @escaping (FinancialsYear) -> Double?) -> AnalysisTableRow {
            guard isBank else { return percent(label, value) }
            return .init(bankLabel, unit: "÷経常収益 %") { Format.percent(value($0), includeUnit: false) }
        }
        if years.contains(where: { $0.grossProfitMargin != nil }) {
            rows.append(margin("粗利率", "業務粗利益") { $0.grossProfitMargin })
        }
        rows.append(margin("事業利益率", "業務純益") { $0.businessProfitMargin })
        rows.append(percent("純利益率") { Format.netProfitMargin($0) })
        return rows
    }

    /// 資本効率と EPS。率の指標はカードのグラフと同じ（`EfficiencyEpsSection.shownSeries`）。純利益も並べる。
    func efficiencyEps(ratioName: String) -> [AnalysisTableRow] {
        let ratios = EfficiencyEpsSection.shownSeries(years, ratioName: ratioName).map { series in
            percent(series.title(ratioName)) { series.value($0) }
        }
        return ratios + [
            .init("EPS", unit: Format.currencyName(currency)) { year in
                year.eps.map { Format.groupedNumber($0, fractionDigits: 2) } ?? "—"
            },
            amount("純利益") { $0.netProfit },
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

    /// 従業員数。
    func productivity(salesName: String) -> [AnalysisTableRow] {
        return [
            .init("従業員数", unit: "人") { year in
                year.employees.map { Format.groupedNumber(Double($0)) } ?? "—"
            },
            amount("1人あたり\(salesName)") { year in
                guard let sales = year.sales, let employees = year.employees, employees > 0 else { return nil }
                return sales / Double(employees)
            },
        ]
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
            // 右の部品（内訳のスイッチなど）はタイトルの縦の中央にそろえる（ベースラインだと背の高い部品が下にずれる）。
            HStack(alignment: .center) {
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

/// 指標の説明。見出し 1 行と本文の薄い枠（資本効率の ROE・ROIC・RORA、EPS で共通）。
struct AnalysisExplainerNote: View {
    var title: String
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.footnote.bold())
                .foregroundStyle(Theme.text)
            JustifiedText(text: text, style: .footnote, color: UIColor(Theme.textMuted))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.textMuted.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// 両端揃え（最終行は左揃え）の本文。SwiftUI の `Text` には両端揃えが無いので `UILabel` で描く。
/// 文字の大きさは Dynamic Type に追従し、幅は親の提案に合わせて折り返す。
struct JustifiedText: UIViewRepresentable {
    var text: String
    var style: UIFont.TextStyle
    var color: UIColor

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .justified
        label.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: UIFont.preferredFont(forTextStyle: style),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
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
    static let zeroLine = Theme.textMuted.opacity(0.8)
    /// 0 の線の太さ。点線の目盛り線より目立つ実線にする（利益率カードの 0% の線に合わせて、全グラフで共通）。
    static let zeroLineStroke = StrokeStyle(lineWidth: 1)
}

/// Canvas のグラフで、目盛りの文字が入る左右の幅。いちばん長い文字に合わせる。
enum AxisText {
    static func width(_ labels: [String]) -> CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .caption2)
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(40, widest.rounded(.up) + 6)
    }
}

/// 凡例の印。棒は角丸の四角、線は丸。
struct LegendItem: Identifiable {
    enum Shape {
        case bar
        case line
    }

    var title: String
    var color: Color
    var shape: Shape
    var detail: String?
    var id: String { title }

    /// 凡例に添える値の書き方。全カードで「値（年度）」にそろえる。上期だけの年度は年度の後ろに「上期」。
    static func valueText(_ value: String, year: FinancialsYear) -> String {
        "\(value)（\(Format.fy(year.fyEnd))\(year.isFirstHalfOnly ? " 上期" : "")）"
    }

    /// 値のある最新の年度の値。どの年度にも値が無ければ nil。
    static func latestDetail(
        _ years: [FinancialsYear], value: (FinancialsYear) -> Double?, format: (Double) -> String
    ) -> String? {
        for year in years.reversed() {
            if let number = value(year) { return valueText(format(number), year: year) }
        }
        return nil
    }
}

/// グラフの下の凡例。項目ごとに改行して縦に並べる。
struct ChartLegend: View {
    var items: [LegendItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                itemView(item)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func itemView(_ item: LegendItem) -> some View {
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
                    // 数値の表と同じく、マイナスと赤字は赤。
                    .foregroundStyle(detail.hasPrefix("-") || detail.hasPrefix("赤字") ? Theme.negative : Theme.text)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 折れ線の点。欠損年を挟んだら `run` を変え、線を切る。
struct LinePoint: Identifiable {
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

struct CurveSample {
    var run: Int
    var label: String
    var value: Double
}

/// グラフの背面に、線と 0% の間を塗った面と、その縁の線を描く。点は欠けた年で別の区間に分ける。
struct CurveFillLayer: View {
    var proxy: ChartProxy
    var runs: [CurveSample]
    var color: Color
    var lineWidth: CGFloat

    var body: some View {
        GeometryReader { geo in
            content(geo)
        }
    }

    @ViewBuilder
    private func content(_ geo: GeometryProxy) -> some View {
        if let plotFrame = proxy.plotFrame {
            let origin: CGPoint = geo[plotFrame].origin
            let zeroY: CGFloat = (proxy.position(forY: 0.0) ?? 0) + origin.y
            let segments = segmentPoints(origin: origin)
            ForEach(0..<segments.count, id: \.self) { index in
                segmentView(segments[index], zeroY: zeroY)
            }
        }
    }

    private func segmentPoints(origin: CGPoint) -> [[CGPoint]] {
        let grouped = Dictionary(grouping: runs, by: { $0.run })
        return grouped.keys.sorted().map { key in
            var result: [CGPoint] = []
            for sample in grouped[key] ?? [] {
                guard let x = proxy.position(forX: sample.label),
                      let y = proxy.position(forY: sample.value) else { continue }
                result.append(CGPoint(x: x + origin.x, y: y + origin.y))
            }
            return result
        }
    }

    @ViewBuilder
    private func segmentView(_ points: [CGPoint], zeroY: CGFloat) -> some View {
        if points.count > 1, let first = points.first, let last = points.last {
            let curve = Path.monotone(points)
            curve.addingFill(to: CGPoint(x: last.x, y: zeroY), from: CGPoint(x: first.x, y: zeroY))
                .fill(color.opacity(0.28))
            curve.stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
    }
}

extension Path {
    /// 単調（Fritsch–Carlson）な三次補間の曲線。点が 1 つなら空、2 つなら直線。
    static func monotone(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard points.count > 1 else { return path }
        path.move(to: points[0])
        for (i, controls) in monotoneControls(points).enumerated() {
            path.addCurve(to: points[i + 1], control1: controls.0, control2: controls.1)
        }
        return path
    }

    /// `monotone` の区間ごとの制御点。区間ごとに色を変えて描くときに使う。
    static func monotoneControls(_ points: [CGPoint]) -> [(CGPoint, CGPoint)] {
        guard points.count > 1 else { return [] }
        let n = points.count
        var delta = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = points[i + 1].x - points[i].x
            delta[i] = dx == 0 ? 0 : (points[i + 1].y - points[i].y) / dx
        }
        var m = [CGFloat](repeating: 0, count: n)
        m[0] = delta[0]
        m[n - 1] = delta[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                m[i] = delta[i - 1] * delta[i] <= 0 ? 0 : (delta[i - 1] + delta[i]) / 2
            }
        }
        for i in 0..<(n - 1) where delta[i] == 0 {
            m[i] = 0
            m[i + 1] = 0
        }
        for i in 0..<(n - 1) where delta[i] != 0 {
            let a = m[i] / delta[i]
            let b = m[i + 1] / delta[i]
            let h = a * a + b * b
            if h > 9 {
                let t = 3 / h.squareRoot()
                m[i] = t * a * delta[i]
                m[i + 1] = t * b * delta[i]
            }
        }
        return (0..<(n - 1)).map { i in
            let dx = (points[i + 1].x - points[i].x) / 3
            return (
                CGPoint(x: points[i].x + dx, y: points[i].y + m[i] * dx),
                CGPoint(x: points[i + 1].x - dx, y: points[i + 1].y - m[i + 1] * dx)
            )
        }
    }
    /// 曲線の終点から軸まで下ろし、始点の真下まで戻って閉じた面にする。
    func addingFill(to end: CGPoint, from start: CGPoint) -> Path {
        var path = self
        path.addLine(to: end)
        path.addLine(to: start)
        path.closeSubpath()
        return path
    }
}

enum ChartMath {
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
    /// 売上高の呼び名。銀行は「経常収益」。
    var salesName = "売上高"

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
        AnalysisCard(title: "\(salesName)・純利益") {
            if years.contains(where: { $0.sales != nil || $0.netProfit != nil }) {
                // 2 つのグラフと年度の文字の位置をそろえるため、目盛りの幅は長い方に合わせる。
                let sales = years.map(\.salesHalves)
                let profits = years.map(\.netProfitHalves)
                let axisWidth = max(
                    AxisText.width(HalfStackChart.tickLabels(sales, currency: currency)),
                    AxisText.width(HalfStackChart.tickLabels(profits, currency: currency)))
                VStack(alignment: .leading, spacing: 10) {
                    HalfStackChart(
                        name: salesName, years: years, stacks: sales, currency: currency, axisWidth: axisWidth)
                    VStack(alignment: .leading, spacing: 2) {
                        HalfStackChart(
                            name: "純利益", years: years, stacks: profits, currency: currency, axisWidth: axisWidth)
                        HalfStackXLabels(years: years, axisWidth: axisWidth)
                    }
                }
                ChartLegend(items: valueLegend)
                HalfStackLegend(
                    showsNegative: years.contains { year in
                        (year.salesHalves.values + year.netProfitHalves.values).contains { $0 < 0 }
                    })
            }
        }
    }

    private var valueLegend: [LegendItem] {
        [
            legendItem(salesName, stacks: years.map(\.salesHalves)),
            legendItem("純利益", stacks: years.map(\.netProfitHalves)),
        ]
    }

    private func legendItem(_ name: String, stacks: [HalfStack]) -> LegendItem {
        for (year, stack) in zip(years, stacks).reversed() {
            guard let total = stack.total else { continue }
            return LegendItem(
                title: name, color: total < 0 ? Theme.negative : ChartStyle.primaryBar, shape: .bar,
                detail: LegendItem.valueText(Format.autoYen(total, currency: currency), year: year))
        }
        return LegendItem(title: name, color: ChartStyle.primaryBar, shape: .bar)
    }
}

/// 積み上げ棒の寸法と描き方。売上高・純利益のグラフ、年度の文字、凡例で共通に使う。
private enum HalfStackStyle {
    /// 左の目盛りの文字と、グラフとの間。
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

    static func color(_ value: Double) -> Color {
        value < 0 ? Theme.negative : ChartStyle.primaryBar
    }

    static func centerX(index: Int, count: Int, width: CGFloat, axisWidth: CGFloat) -> CGFloat {
        let plotLeft = axisWidth + axisGap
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
    var axisWidth: CGFloat

    static func tickValues(_ stacks: [HalfStack]) -> [Double] {
        let values = stacks.flatMap(\.values)
        return NiceTicks.make(lower: values.min() ?? 0, upper: values.max() ?? 0, count: 3)
    }

    static func tickLabels(_ stacks: [HalfStack], currency: String?) -> [String] {
        let scale = Format.commonScale(for: stacks.flatMap(\.values), currency: currency)
        return tickValues(stacks).map { Format.axisYen($0, scale: scale) }
    }

    private var scale: Format.YenScale? {
        Format.commonScale(for: stacks.flatMap(\.values), currency: currency)
    }

    private var ticks: [Double] { Self.tickValues(stacks) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.footnote)
                .foregroundStyle(Theme.text)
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
        let axisWidth = self.axisWidth
        return Canvas { context, size in
            guard let lower = ticks.first, let upper = ticks.last, upper > lower else { return }
            let top = HalfStackStyle.verticalInset
            let height = size.height - HalfStackStyle.verticalInset * 2
            func y(_ value: Double) -> CGFloat { top + height * CGFloat(1 - (value - lower) / (upper - lower)) }

            // 目盛りの線と文字。0 の線だけ実線。
            for tick in ticks {
                var line = Path()
                line.move(to: CGPoint(x: axisWidth + HalfStackStyle.axisGap, y: y(tick)))
                line.addLine(to: CGPoint(x: size.width, y: y(tick)))
                if tick == 0 {
                    context.stroke(line, with: .color(ChartStyle.zeroLine), lineWidth: 1)
                } else {
                    context.stroke(line, with: .color(ChartStyle.gridColor), style: ChartStyle.grid)
                }
                let text = Format.axisYen(tick, scale: scale)
                context.draw(
                    Text(text).font(.caption2).foregroundStyle(Theme.textMuted),
                    at: CGPoint(x: axisWidth - 4, y: y(tick)), anchor: .trailing)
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
                let leftCenter = HalfStackStyle.centerX(index: index, count: stacks.count, width: size.width, axisWidth: axisWidth)
                let rightCenter = HalfStackStyle.centerX(index: next, count: stacks.count, width: size.width, axisWidth: axisWidth)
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
                let center = HalfStackStyle.centerX(index: index, count: stacks.count, width: size.width, axisWidth: axisWidth)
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
    var axisWidth: CGFloat

    var body: some View {
        Canvas { context, size in
            for (index, year) in years.enumerated() {
                let center = HalfStackStyle.centerX(
                    index: index, count: years.count, width: size.width, axisWidth: axisWidth)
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

/// 凡例。上期（塗り）・下期（斜線）の 2 つだけ。赤字の棒があるときは、その下に「赤字の場合は赤く表示します。」の一文を添える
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
                Text("赤字の場合は赤く表示します。")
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

// MARK: - 利益率

/// 売上高に対する粗利率・事業利益率・純利益率の推移。面は積み上げず、0 からそれぞれ重ねて描く
/// （奥から粗利率 → 事業利益率 → 純利益率）。年をタップするとその年を選び、凡例に値を添える。
/// 売上原価・販管費を開示しない会社（NTT など）は事業利益を作れないので、営業利益率と純利益率の 2 層にする。
struct BusinessProfitSection: View {
    var years: [FinancialsYear]
    var currency: String?
    /// 銀行は凡例を業務粗利益・業務純益（÷経常収益）にする。
    var isBank = false
    /// タップで選んだ年（`Format.fy` の表記）。無いときは最新の年。
    @State private var selectedLabel: String?

    private struct MarginSeries: Identifiable {
        var id: String
        var title: String
        var color: Color
        var value: (FinancialsYear) -> Double?
    }

    private static let businessProfitColor = Color(red: 0.28, green: 0.78, blue: 0.66)

    /// 出す層。値が 1 年度でもあるものだけ。
    private var series: [MarginSeries] {
        let hasBusinessProfit = years.contains { $0.businessProfit != nil }
        var result: [MarginSeries] = []
        if years.contains(where: { $0.grossProfitMargin != nil }) && hasBusinessProfit {
            result.append(MarginSeries(id: "gross", title: isBank ? "業務粗利益÷経常収益" : "粗利率", color: ChartStyle.line) { $0.grossProfitMargin })
        }
        if hasBusinessProfit {
            result.append(
                MarginSeries(id: "business", title: isBank ? "業務純益÷経常収益" : "事業利益率", color: Self.businessProfitColor) { $0.businessProfitMargin })
        } else if years.contains(where: { Format.operatingProfitMargin($0) != nil }) {
            result.append(
                MarginSeries(id: "business", title: "営業利益率", color: Self.businessProfitColor) {
                    Format.operatingProfitMargin($0)
                })
        }
        if years.contains(where: { Format.netProfitMargin($0) != nil }) {
            result.append(
                MarginSeries(id: "net", title: "純利益率", color: Theme.growthTint) { Format.netProfitMargin($0) })
        }
        return result
    }

    private var labels: [String] { years.map { Format.fy($0.fyEnd) } }

    private func year(of label: String) -> FinancialsYear? {
        years.first { Format.fy($0.fyEnd) == label }
    }

    /// 選んでいる年。既定は値のある最新の年。
    private func selected(_ series: [MarginSeries]) -> String? {
        if let selectedLabel, labels.contains(selectedLabel) { return selectedLabel }
        return years.last { year in series.contains { $0.value(year) != nil } }.map { Format.fy($0.fyEnd) }
    }

    var body: some View {
        let layers = series
        let current = selected(layers)
        AnalysisCard(title: "利益率") {
            if !layers.isEmpty {
                Text(isBank ? "経常収益に対する割合" : "売上高に対する割合")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                marginChart(layers, selected: current)
                ChartLegend(items: layers.map { layer -> LegendItem in
                    let shown = current.flatMap { year(of: $0) }
                    let detail: String? = shown.flatMap { year in
                        layer.value(year).map { LegendItem.valueText(Format.percent($0), year: year) }
                    }
                    return LegendItem(
                        title: layer.title,
                        color: layer.color,
                        shape: .bar,
                        detail: detail)
                })
            }
        }
    }

    private static let maxPercent = 100.0

    private func marginChart(_ layers: [MarginSeries], selected: String?) -> some View {
        let values = layers.flatMap { layer in years.compactMap { layer.value($0) } }
        // 軸の上端は常に 100%。下端は固定せず、負の値があればその分だけ広げる。100% を超える値は上端に止める。
        let ticks = NiceTicks.make(lower: values.min() ?? 0, upper: Self.maxPercent, count: 4)
            .filter { $0 <= Self.maxPercent }
        let lower = ticks.first ?? 0
        let upper = Self.maxPercent
        return Chart {
            RuleMark(y: .value("zero", 0))
                .foregroundStyle(ChartStyle.zeroLine)
                .lineStyle(ChartStyle.zeroLineStroke)
            if let selected {
                RuleMark(x: .value("年度", selected))
                    .foregroundStyle(Theme.textMuted.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                if let selectedYear = year(of: selected) {
                    ForEach(layers) { layer in
                        if let value = layer.value(selectedYear) {
                            PointMark(x: .value("年度", selected), y: .value("比率", min(value, Self.maxPercent)))
                                .foregroundStyle(value < 0 ? Theme.negative : layer.color)
                                .symbolSize(48)
                                .accessibilityLabel("\(selected) \(layer.title)")
                                .accessibilityValue(Format.percent(value))
                        }
                    }
                }
            }
        }
        .chartXScale(domain: labels)
        .chartYScale(domain: lower...upper)
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let label = value.as(String.self) {
                        Text(label)
                            .font(.caption2.weight(label == selected ? .bold : .regular))
                            .foregroundStyle(label == selected ? Theme.text : Theme.textMuted)
                    }
                }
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
        .chartBackground { proxy in
            // 面と線は同じ曲線から自前で描く。面は「線と 0% の間」だけを塗り、0% をまたぐ区間でも縁が線に重なる。
            ZStack {
                ForEach(layers) { layer in
                    CurveFillLayer(
                        proxy: proxy,
                        runs: ChartMath.linePoints(years, value: layer.value).map {
                            CurveSample(run: $0.run, label: $0.label, value: min($0.value, Self.maxPercent))
                        },
                        color: layer.color,
                        lineWidth: 2)
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plotFrame = proxy.plotFrame else { return }
                        let x = location.x - geo[plotFrame].origin.x
                        if let label: String = proxy.value(atX: x) {
                            selectedLabel = label
                        }
                    }
            }
        }
        .frame(height: ChartStyle.height)
    }
}

// MARK: - 資本効率と EPS

/// 資本効率の率と EPS を 1 枚にまとめる。上に率の折れ線（右軸・％）、下に EPS の棒（左軸）を置き、年の軸を共有する。
/// 線と棒は重ねない。率は ROIC がある会社は ROIC だけ、無い会社と銀行は ROE。
struct EfficiencyEpsSection: View {
    var years: [FinancialsYear]
    var currency: String?
    /// 銀行は「RORA」、それ以外は「ROIC」（API キーはどちらも `roic`）。
    var ratioName: String = "ROIC"

    var body: some View {
        AnalysisCard(title: "資本効率とEPS") {
            if hasRatio || hasEps {
                EfficiencyEpsChart(years: years, currency: currency, ratioName: ratioName, series: shownSeries)
                ChartLegend(items: legendItems)
                notes
            } else {
                AnalysisNote(text: "資本効率と EPS の開示がありません。")
            }
        }
    }

    private var hasRatio: Bool {
        shownSeries.contains { series in years.contains { series.value($0) != nil } }
    }

    private var hasEps: Bool { years.contains { $0.eps != nil } }

    /// 値はグラフに注記せず、凡例に直近値を添える。
    private var legendItems: [LegendItem] {
        var items: [LegendItem] = shownSeries.map { series -> LegendItem in
            LegendItem(
                title: series.title(ratioName),
                color: series.color,
                shape: .line,
                detail: LegendItem.latestDetail(years, value: series.value) { Format.percent($0) })
        }
        if years.contains(where: { $0.eps != nil }) {
            let detail = LegendItem.latestDetail(years, value: \.eps) { eps in
                Format.groupedNumber(eps, fractionDigits: 2) + Format.currencyName(currency)
            }
            items.append(LegendItem(title: "EPS", color: ChartStyle.secondaryBar, shape: .bar, detail: detail))
        }
        return items
    }

    /// 指標の説明（ROE・ROIC・EPS）。表示している指標の分だけ出す。
    private var notes: some View {
        VStack(spacing: 8) {
            if shownSeries.contains(.roe), years.contains(where: { $0.roe != nil }) {
                AnalysisExplainerNote(
                    title: "ROE（自己資本利益率）",
                    text: "純利益を株主の持ち分（自己資本）で割った比率です。株主から預かったお金で、1年にどれだけ利益を生んだかを表します。")
            }
            if shownSeries.contains(.roic), years.contains(where: { $0.roic != nil }) {
                AnalysisExplainerNote(
                    title: "ROIC（投下資本利益率）",
                    text: "本業の利益（税引き後の営業利益）を、事業に投じたお金（自己資本＋有利子負債）で割った比率です。借入を含めた事業全体のお金が、どれだけ効率よく利益を生んでいるかを表します。")
            }
            if hasEps {
                AnalysisExplainerNote(
                    title: "EPS（1株あたり純利益）",
                    text: "純利益を発行済み株式数で割った、1株あたりの利益です。純利益が増えるか、株数が減る（自社株買い・消却）と大きくなります。")
            }
        }
    }

    /// 出す指標。銀行（API の `roic` が RORA）は ROE だけ。それ以外は ROIC があれば ROIC だけ、無ければ ROE。
    /// ROIC が一部の年だけ欠ける会社は ROIC のままにし、欠けた年は空ける。
    static func shownSeries(_ years: [FinancialsYear], ratioName: String) -> [RatioSeries] {
        if ratioName == "RORA" { return [.roe] }
        return years.contains { $0.roic != nil } ? [.roic] : [.roe]
    }

    private var shownSeries: [RatioSeries] { Self.shownSeries(years, ratioName: ratioName) }

    enum RatioSeries: String, CaseIterable, Identifiable {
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
}

/// 上下 2 段のグラフ。2 段の年の位置を必ずそろえるため、1 枚の Canvas に描く。
private struct EfficiencyEpsChart: View {
    var years: [FinancialsYear]
    var currency: String?
    var ratioName: String
    var series: [EfficiencyEpsSection.RatioSeries]

    private static let inset: CGFloat = 8
    private static let ratioHeight: CGFloat = 92
    private static let gap: CGFloat = 38
    private static let epsHeight: CGFloat = 132
    private static let labelHeight: CGFloat = 28
    private static let barWidth: CGFloat = 18

    private static var height: CGFloat { inset + ratioHeight + gap + epsHeight + labelHeight }

    /// 0 を含む目盛り。値がすべて 0 でも幅を持たせる。
    private static func ticks(_ values: [Double]) -> [Double] {
        let ticks = ChartMath.niceTicks(lower: values.min() ?? 0, upper: values.max() ?? 0, count: 3)
        return ticks.count > 1 ? ticks : [0, 1]
    }

    var body: some View {
        canvas
            .frame(height: Self.height)
            .accessibilityElement()
            .accessibilityLabel("資本効率の折れ線と EPS の棒グラフ")
            .accessibilityValue(accessibilityText)
    }

    private var accessibilityText: String {
        years.compactMap { year -> String? in
            var parts: [String] = []
            for item in series {
                if let value = item.value(year) {
                    parts.append("\(item.title(ratioName)) \(Format.percent(value, digits: 2))")
                }
            }
            if let eps = year.eps {
                let adjusted: String = year.epsSplitFactor != nil ? "（分割補正済み）" : ""
                parts.append("EPS \(Format.groupedNumber(eps, fractionDigits: 2))\(Format.currencyName(currency))\(adjusted)")
            }
            guard !parts.isEmpty else { return nil }
            return "\(Format.fy(year.fyEnd)) " + parts.joined(separator: "、")
        }
        .joined(separator: "。")
    }

    private var canvas: some View {
        let years = self.years
        let series = self.series
        let ratioValues: [Double] = series.flatMap { item in years.compactMap { item.value($0) } }
        let epsValues: [Double] = years.compactMap(\.eps)
        let ratioTicks = Self.ticks(ratioValues)
        let epsTicks = Self.ticks(epsValues)
        let unit = Format.currencyName(currency)
        func number(_ value: Double) -> String {
            Format.groupedNumber(value, fractionDigits: value == value.rounded() ? 0 : 1)
        }
        let leftWidth = AxisText.width(epsTicks.map { number($0) + unit })
        let rightWidth = AxisText.width(ratioTicks.map { number($0) + "%" })
        return Canvas { context, size in
            let left = leftWidth
            let right = size.width - rightWidth
            let slot = (right - left) / CGFloat(max(years.count, 1))
            func centerX(_ index: Int) -> CGFloat { left + slot * (CGFloat(index) + 0.5) }

            func scale(_ ticks: [Double], top: CGFloat, height: CGFloat) -> (Double) -> CGFloat {
                let lower = ticks.first ?? 0
                let upper = ticks.last ?? 1
                return { value in top + height * CGFloat(1 - (value - lower) / (upper - lower)) }
            }
            func gridLine(_ y: CGFloat, color: Color, style: StrokeStyle) {
                var line = Path()
                line.move(to: CGPoint(x: left, y: y))
                line.addLine(to: CGPoint(x: right, y: y))
                context.stroke(line, with: .color(color), style: style)
            }
            func label(_ text: String, at point: CGPoint, anchor: UnitPoint) {
                context.draw(Text(text).font(.caption2).foregroundStyle(Theme.textMuted), at: point, anchor: anchor)
            }
            let epsTop = Self.inset + Self.ratioHeight + Self.gap
            let ratioY = scale(ratioTicks, top: Self.inset, height: Self.ratioHeight)
            let epsY = scale(epsTicks, top: epsTop, height: Self.epsHeight)

            // 率の段。0 の線は目立たせない。マイナスがある会社だけ、0 の位置が分かるように同じ濃さの実線にする。
            if !ratioValues.isEmpty {
                let hasNegative = ratioValues.contains { $0 < 0 }
                for tick in ratioTicks {
                    let style = tick == 0 && hasNegative ? StrokeStyle(lineWidth: 0.5) : ChartStyle.grid
                    gridLine(ratioY(tick), color: ChartStyle.gridColor, style: style)
                    label(number(tick) + "%", at: CGPoint(x: size.width, y: ratioY(tick)), anchor: .trailing)
                }
            }

            // EPS の段。棒の根元になる 0 の線はほかのグラフと同じ。
            if !epsValues.isEmpty {
                for tick in epsTicks {
                    if tick == 0 {
                        gridLine(epsY(tick), color: ChartStyle.zeroLine, style: ChartStyle.zeroLineStroke)
                    } else {
                        gridLine(epsY(tick), color: ChartStyle.gridColor, style: ChartStyle.grid)
                    }
                    label(number(tick) + unit, at: CGPoint(x: 0, y: epsY(tick)), anchor: .leading)
                }
                for (index, year) in years.enumerated() {
                    guard let eps = year.eps else { continue }
                    let zero = epsY(0)
                    let end = epsY(eps)
                    let bar = CGRect(
                        x: centerX(index) - Self.barWidth / 2, y: min(zero, end),
                        width: Self.barWidth, height: max(abs(end - zero), 1))
                    context.fill(
                        Path(roundedRect: bar, cornerRadius: 3),
                        with: .color(eps < 0 ? Theme.negative : ChartStyle.secondaryBar))
                }
            }

            // 率の折れ線（実際の値を超えない曲線）。値の無い年で線を切る。
            for item in series {
                var runs: [[(point: CGPoint, color: Color)]] = [[]]
                for (index, year) in years.enumerated() {
                    guard let value = item.value(year) else {
                        runs.append([])
                        continue
                    }
                    let point = CGPoint(x: centerX(index), y: ratioY(value))
                    // マイナスの年は赤（赤字の色）。
                    let color: Color = value < 0 ? Theme.negative : item.color
                    runs[runs.count - 1].append((point, color))
                }
                for run in runs {
                    for (i, controls) in Path.monotoneControls(run.map(\.point)).enumerated() {
                        let from = run[i]
                        let to = run[i + 1]
                        var segment = Path()
                        segment.move(to: from.point)
                        segment.addCurve(to: to.point, control1: controls.0, control2: controls.1)
                        // 両端の色が違う区間は、点の色から点の色へのグラデーションになる。
                        context.stroke(
                            segment,
                            with: .linearGradient(
                                Gradient(colors: [from.color, to.color]), startPoint: from.point, endPoint: to.point),
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    }
                }
                for (point, color) in runs.flatMap({ $0 }) {
                    let dot = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: dot), with: .color(color))
                }
            }

            // 年の軸は 2 段で共通。分割・併合の補正をした年度には印を付ける。
            let labelTop = epsTop + Self.epsHeight + 6
            for (index, year) in years.enumerated() {
                label(Format.fy(year.fyEnd), at: CGPoint(x: centerX(index), y: labelTop), anchor: .top)
                if year.epsSplitFactor != nil {
                    context.draw(
                        Text("補正").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textMuted),
                        at: CGPoint(x: centerX(index), y: labelTop + 14), anchor: .top)
                }
            }
        }
    }
}

// MARK: - 従業員数

/// 従業員数の推移（棒・左軸）と、従業員 1 人あたり売上高の推移（折れ線・右軸）を 1 枚に重ねる。
struct ProductivitySection: View {
    var years: [FinancialsYear]
    var currency: String?
    /// 売上高の呼び名。銀行は「経常収益」。
    var salesName = "売上高"

    private var hasEmployees: Bool { years.contains { $0.employees != nil } }
    private var hasSalesPerEmployee: Bool { years.contains { Self.salesPerEmployee($0) != nil } }

    var body: some View {
        AnalysisCard(title: "従業員数") {
            if hasEmployees || hasSalesPerEmployee {
                chart
                ChartLegend(items: legendItems)
            }
        }
    }

    private var legendItems: [LegendItem] {
        let employees = LegendItem.latestDetail(years, value: { $0.employees.map(Double.init) }) {
            Format.groupedNumber($0) + "人"
        }
        let sales = LegendItem.latestDetail(years, value: Self.salesPerEmployee) {
            Format.autoYen($0, currency: currency)
        }
        return [
            LegendItem(title: "従業員数（左軸）", color: ChartStyle.primaryBar, shape: .bar, detail: employees),
            LegendItem(
                title: "1人あたり\(salesName)（右軸）",
                color: ChartStyle.line, shape: .line, detail: sales),
        ]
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
                    y: .value("1人あたり\(salesName)", point.value * factor),
                    series: .value("線", "sales-\(point.run)")
                )
                .foregroundStyle(ChartStyle.line)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .interpolationMethod(.monotone)
                PointMark(x: .value("年度", point.label), y: .value("1人あたり\(salesName)", point.value * factor))
                    .foregroundStyle(ChartStyle.line)
                    .symbolSize(40)
                    .accessibilityLabel("\(point.label) 従業員あたりの\(salesName)")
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
                        Text(Format.axisYen(amount, scale: scale))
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
