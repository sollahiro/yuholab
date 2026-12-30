import SwiftUI

/// 大画面の会社画面のテーマ。
enum RegularTheme: String, CaseIterable, Identifiable {
    case earning
    case region
    case efficiency
    case safety

    var id: String { rawValue }

    var title: String {
        switch self {
        case .earning: "稼ぐ力"
        case .region: "地域"
        case .efficiency: "効率"
        case .safety: "お金と安全性"
        }
    }
}

/// 画面の半分（1 テーマの前半か後半）。iPhone と同じグラフを出し、その下に同じ年度を列にした数値の表を置く。
/// 1 画面に収まる量に分けてあり、左右のボタンで送る。収まらない小さい画面だけ縦に動く。
struct RegularThemePanel: View {
    var theme: RegularTheme
    /// テーマの前半（0）か後半（1）。
    var part: Int
    var data: StoryCompanyData
    /// 2 社比較の相手。グラフの目盛りをそろえる。
    var peer: StoryCompanyData? = nil
    /// グラフを左、表を右に置く（縦向きの 2 社比較と、縦向きの地域。上下に並べると高さが足りないため）。
    var sideBySide = false
    /// 地域の推移の切り替え（積み上げ / 100%）。
    @Binding var regionMode: BarMode

    /// 表の項目名の列の幅。グラフの左端もここにそろえる。
    private var leading: CGFloat { sideBySide ? 64 : 96 }

    var body: some View {
        ScrollView {
            let layout = sideBySide ? AnyLayout(ChartTableColumns()) : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            layout {
                if let response = data.response {
                    content(Context(response))
                } else if let message = data.errorMessage {
                    AnalysisNote(text: message)
                } else {
                    ProgressView().tint(Theme.accent).frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(Theme.cardContentInset)
            .environment(\.analysisCardChrome, false)
            .environment(\.chartColumnLeading, leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .refreshable { await data.refresh() }
    }

    /// 1 社分の表示に使う値。
    private struct Context {
        var response: FinancialsResponse
        var years: [FinancialsYear]
        var performanceYears: [FinancialsYear]
        var currency: String?
        var isBank: Bool
        var salesName: String
        var ratioName: String
        var health: FinancialHealthKind

        init(_ response: FinancialsResponse) {
            self.response = response
            years = Array(Format.chronological(response.years).filter { !($0.fyEnd ?? "").isEmpty }.suffix(5))
            currency = response.currency ?? Format.latestYear(response.years)?.currency
            isBank = response.sector == "銀行業"
            salesName = isBank ? "経常収益" : "売上高"
            // 銀行は API の `roic` が RORA。
            ratioName = isBank ? "RORA" : "ROIC"
            health = FinancialHealthKind(sector: response.sector)
            performanceYears = PerformanceSection.shownYears(
                response.years, latestH1: response.latestH1, currency: currency)
        }
    }

    /// 相手の会社の値。通貨が違うときは目盛りをそろえない。
    private func peerContext(_ context: Context) -> Context? {
        guard let response = peer?.response else { return nil }
        let other = Context(response)
        return other.currency == context.currency ? other : nil
    }

    @ViewBuilder private func content(_ context: Context) -> some View {
        switch theme {
        case .earning: earning(context)
        case .region: region(context)
        case .efficiency: efficiency(context)
        case .safety: safety(context)
        }
    }

    // MARK: 稼ぐ力

    @ViewBuilder private func earning(_ c: Context) -> some View {
        // 上期だけの年度があれば、利益率のグラフと表も同じ列にする。
        let years = c.performanceYears
        let other = peerContext(c)?.performanceYears ?? []
        let rows = AnalysisTableRows(years: years, currency: c.currency)
        if part == 0 {
            PerformanceSection(years: years, currency: c.currency, salesName: c.salesName)
                .environment(\.chartPeerYears, other)
            let scale = rows.commonScale(\.sales, \.netProfit, \.businessProfit)
            let profit: AnalysisTableRow = rows.showsOperatingProfitOnly
                ? rows.amount("営業利益", scale: rows.commonScale(\.operatingProfit)) { $0.operatingProfit }
                : rows.amount(c.isBank ? "業務純益" : "事業利益", scale: scale) { $0.businessProfit }
            AlignedYearTable(
                years: years, leading: leading,
                rows: [
                    .init(rows.amount(c.salesName, scale: scale) { $0.sales }, color: ChartStyle.primaryBar),
                    .init(profit),
                    .init(rows.amount("純利益", scale: scale) { $0.netProfit }, color: ChartStyle.primaryBar),
                ])
        } else {
            BusinessProfitSection(years: years, currency: c.currency, isBank: c.isBank)
                .environment(\.chartPeerYears, other)
            AlignedYearTable(
                years: years, leading: leading,
                rows: rows.businessProfit(isBank: c.isBank).dropFirst().map { row in
                    AlignedYearTable.Row(row, color: Self.marginColor(row.label))
                })
        }
    }

    /// 利益率のグラフの線の色。
    private static func marginColor(_ label: String) -> Color {
        if label.hasPrefix("粗利") || label.hasPrefix("業務粗利") { return ChartStyle.line }
        if label.hasPrefix("純利益") { return Theme.growthTint }
        return BusinessProfitSection.businessProfitColor
    }

    // MARK: 地域

    @ViewBuilder private func region(_ c: Context) -> some View {
        let breakdown = data.breakdown
        let salesName = c.isBank && breakdown?.regionIsSegment != true ? "経常収益" : "売上高"
        if let own = breakdown?.region {
            // 2 社比較では、同じ名前の地域を左右で同じ色にする。
            let colors = sharedColors(own)
            let region = colors.map { own.recolored($0) } ?? own
            // 地図の下に年度の推移、右側に数値の表。横向きは前半と後半が左右（2 社比較は前後のページ）、
            // 縦向きは 1 画面の中で左右に分ける。
            // 縦向きの 2 社比較は 1 社の高さが半分なので、グラフを低くして間も詰める。
            let tight = sideBySide && peer != nil
            let charts = VStack(alignment: .leading, spacing: tight ? 8 : 16) {
                if let map = region.map {
                    AnalysisCard(title: "地域別\(salesName)") {
                        RegionMapPanel(model: map, salesName: salesName)
                    }
                }
                // マイナスの区分がある会社は 100% が定まらないので、切り替えを出さない。
                let canNormalize = !own.layout.hasNegative
                let shown =
                    regionMode == .share && canNormalize
                    ? normalizedLayout(own, colors: colors) : scaledLayout(own, context: c, colors: colors)
                AnalysisCard(
                    title: region.map == nil ? "地域別\(salesName)" : "年度の推移",
                    accessory: canNormalize ? AnyView(BarModePicker(mode: $regionMode)) : nil
                ) {
                    StackedBarChart(
                        layout: shown, accessibilityText: "地域別\(salesName)の年次推移",
                        axisRange: axisRange(region, context: c))
                }
            }
            .environment(\.tightCharts, tight)
            let table = RegionAmountTable(region: region, currency: c.currency, leading: leading)
            if sideBySide {
                charts
                table
            } else if part == 0 {
                charts
            } else {
                table
            }
        } else if part == 1 && !sideBySide {
            EmptyView()
        } else if RegionSection.hasContent(breakdown) {
            RegionSection(model: breakdown, isBank: c.isBank, onRetry: { data.retryBreakdown() })
        } else if data.breakdownFinished {
            AnalysisCard(title: "地域別\(salesName)") {
                AnalysisNote(text: "地域別の\(salesName)は開示されていません。")
            }
        } else {
            ProgressView().tint(Theme.accent).frame(maxWidth: .infinity, minHeight: 200)
        }
    }

    private func axisRange(_ region: RegionCardModel, context: Context) -> (min: Double, max: Double) {
        let other = peerContext(context) == nil ? nil : peer?.breakdown?.region?.layout
        return (
            min(region.layout.axisMin, other?.axisMin ?? 0),
            max(region.layout.axisMax, other?.axisMax ?? 0))
    }

    private func scaledLayout(_ region: RegionCardModel, context: Context, colors: [String: Int]?) -> BreakdownLayout {
        guard peer != nil else { return region.layout }
        var scaled = region
        scaled.layout = StackedLayout.make(columns: region.columns, range: axisRange(region, context: context))
        return colors.map { scaled.recolored($0).layout } ?? scaled.layout
    }

    private func normalizedLayout(_ region: RegionCardModel, colors: [String: Int]?) -> BreakdownLayout {
        var normalized = region
        normalized.layout = StackedLayout.make(columns: region.columns, normalized: true)
        return colors.map { normalized.recolored($0).layout } ?? normalized.layout
    }

    /// 2 社の地域名をまとめて色番号を振る。左右のどちらから呼んでも同じになる（日本を先頭に、残りは名前順）。
    private func sharedColors(_ region: RegionCardModel) -> [String: Int]? {
        guard let other = peer?.breakdown?.region else { return nil }
        let labels = Set((region.layout.series + other.layout.series).filter { $0.colorIndex >= 0 }.map(\.label))
        let ordered = labels.sorted { a, b in
            let (homeA, homeB) = (a == "日本" || a == "国内", b == "日本" || b == "国内")
            return homeA == homeB ? a < b : homeA
        }
        return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1, $0 % StackedLayout.paletteSize) })
    }

    // MARK: 効率

    @ViewBuilder private func efficiency(_ c: Context) -> some View {
        let other = peerContext(c)?.years ?? []
        let rows = AnalysisTableRows(years: c.years, currency: c.currency)
        if part == 0 {
            let capital = EfficiencyEpsSection(years: c.years, currency: c.currency, ratioName: c.ratioName)
            capital.environment(\.chartPeerYears, other)
            let series = EfficiencyEpsSection.shownSeries(c.years, ratioName: c.ratioName)
            // ROIC を出す会社も、表には ROE を並べる。
            let extraROE: [AlignedYearTable.Row] =
                !series.contains(where: { $0.title(c.ratioName) == "ROE" }) && c.years.contains(where: { $0.roe != nil })
                ? [AlignedYearTable.Row(rows.percent("ROE") { $0.roe })] : []
            let ratios = series.map { item in
                AlignedYearTable.Row(rows.percent(item.title(c.ratioName)) { item.value($0) }, color: item.color)
            } + extraROE
            let eps = rows.efficiencyEps(ratioName: c.ratioName).filter { $0.label == "EPS" }
            AlignedYearTable(
                years: c.years, leading: leading,
                rows: ratios + eps.map { AlignedYearTable.Row($0, color: ChartStyle.secondaryBar) })
            capital.notes
        } else {
            ProductivitySection(years: c.years, currency: c.currency, salesName: c.salesName)
                .environment(\.chartPeerYears, other)
            let productivity = rows.productivity(salesName: c.salesName)
            AlignedYearTable(
                years: c.years, leading: leading,
                rows: productivity.enumerated().map { index, row in
                    AlignedYearTable.Row(row, color: index == 0 ? ChartStyle.primaryBar : ChartStyle.line)
                })
        }
    }

    // MARK: お金と安全性

    @ViewBuilder private func safety(_ c: Context) -> some View {
        let other = peerContext(c)?.years ?? []
        let rows = AnalysisTableRows(years: c.years, currency: c.currency)
        let health = FinancialHealthSection(years: c.years, kind: c.health, currency: c.currency)
        // 左右に分けた狭い表では、銀行の長い項目名が省略されるので縮める。
        let name = c.health.ratioName(c.years)
        let ratio = rows.percent(sideBySide && name.contains("CET1") ? "CET1比率" : name) { c.health.ratio($0) }
        if part == 0 {
            health.environment(\.chartPeerYears, other)
            if c.health == .business {
                let flow = rows.commonScale(\.cfo, \.capex, \.leaseRepayment, \.freeCashFlow)
                AlignedYearTable(
                    years: c.years, leading: leading,
                    rows: [
                        .init(rows.amount("営業CF", scale: flow) { $0.cfo }),
                        .init(rows.amount("設備投資", scale: flow) { $0.capex }),
                        .init(rows.amount("リース返済", scale: flow) { $0.leaseRepayment }),
                        .init(rows.amount("フリーCF", scale: flow) { $0.freeCashFlow }, color: ChartStyle.line),
                    ])
            }
        } else {
            switch c.health {
            case .business:
                let stock = rows.commonScale(\.cashEquivalents, \.interestBearingDebt, \.netCash)
                AlignedYearTable(
                    years: c.years, leading: leading,
                    rows: [
                        .init(rows.amount("現金・\n同等物", scale: stock) { $0.cashEquivalents }),
                        .init(rows.amount("有利子負債", scale: stock) { $0.interestBearingDebt }),
                        .init(rows.amount("ネット\nキャッシュ", scale: stock) { $0.netCash }, color: Theme.growthTint),
                        .init(ratio),
                    ])
            case .bank:
                let scale = rows.commonScale(\.deposits, \.loans)
                AlignedYearTable(
                    years: c.years, leading: leading,
                    rows: [
                        .init(rows.amount("預金", scale: scale) { $0.deposits }, color: ChartStyle.secondaryBar),
                        .init(rows.amount("貸出金", scale: scale) { $0.loans }, color: ChartStyle.line),
                        .init(rows.percent("預貸率") { $0.loanToDepositRatio }),
                        .init(ratio),
                    ])
            case .insurance, .securities:
                AlignedYearTable(years: c.years, leading: leading, rows: [.init(ratio)])
            }
            health.notes
        }
    }
}

/// 1 つ目（グラフ）を左半分、残り（表と説明）を右半分に縦に積む。1 つだけのときは幅いっぱい。
private struct ChartTableColumns: Layout {
    private let spacing: CGFloat = 16

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        guard let first = subviews.first else { return CGSize(width: width, height: 0) }
        guard subviews.count > 1 else {
            return CGSize(width: width, height: first.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
        let column = ProposedViewSize(width: (width - spacing) / 2, height: nil)
        let right = subviews.dropFirst().reduce(0) { $0 + $1.sizeThatFits(column).height }
        return CGSize(
            width: width,
            height: max(first.sizeThatFits(column).height, right + spacing * CGFloat(subviews.count - 2)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        guard subviews.count > 1 else {
            first.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
            return
        }
        let width = (bounds.width - spacing) / 2
        let column = ProposedViewSize(width: width, height: nil)
        first.place(at: bounds.origin, proposal: column)
        var y = bounds.minY
        for view in subviews.dropFirst() {
            view.place(at: CGPoint(x: bounds.minX + width + spacing, y: y), proposal: column)
            y += view.sizeThatFits(column).height + spacing
        }
    }
}

/// 年度を列にした数値の表。列の中心は、上のグラフの年度の位置と合う（項目名の列の右を年数で等分する）。
/// いちばん新しい年度の列は明るい地と太字で示す。
struct AlignedYearTable: View {
    struct Row: Identifiable {
        var label: String
        var unit: String
        /// グラフの色。グラフに出ない項目は nil。
        var color: Color?
        var values: [String]
        var id: String { label }

        init(label: String, unit: String, color: Color?, values: [String]) {
            self.label = label
            self.unit = unit
            self.color = color
            self.values = values
        }

        fileprivate var source: AnalysisTableRow?

        init(_ row: AnalysisTableRow, color: Color? = nil) {
            self.init(label: row.label, unit: row.unit, color: color, values: [])
            source = row
        }
    }

    var headers: [(year: String, note: String?)]
    var leading: CGFloat
    var showsHeader = true
    var rows: [Row]

    init(headers: [(year: String, note: String?)], leading: CGFloat, showsHeader: Bool = true, rows: [Row]) {
        self.headers = headers
        self.leading = leading
        self.showsHeader = showsHeader
        self.rows = rows
    }

    init(years: [FinancialsYear], leading: CGFloat, showsHeader: Bool = true, rows: [Row]) {
        self.init(
            headers: years.map { (Format.fy($0.fyEnd), $0.isFirstHalfOnly ? "上期" : nil) },
            leading: leading, showsHeader: showsHeader,
            rows: rows.map { row in
                var row = row
                if let source = row.source { row.values = years.map(source.value) }
                return row
            })
    }

    var body: some View {
        if !rows.isEmpty, !headers.isEmpty {
            VStack(spacing: 0) {
                if showsHeader {
                    line(label: Text(""), color: nil) { index in
                        VStack(spacing: 0) {
                            Text(headers[index].year)
                            if let note = headers[index].note { Text(note) }
                        }
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                    }
                }
                ForEach(rows) { row in
                    Divider().overlay(Color.white.opacity(0.08))
                    line(
                        label: Text(row.unit.isEmpty ? row.label : "\(row.label)\n\(row.unit)"), color: row.color
                    ) { index in
                        let value = row.values.indices.contains(index) ? row.values[index] : "—"
                        Text(value)
                            .font(.footnote.monospacedDigit().weight(index == headers.count - 1 ? .bold : .regular))
                            .foregroundStyle(value.hasPrefix("-") ? Theme.negative : Theme.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func line<Cell: View>(
        label: Text, color: Color?, @ViewBuilder cell: @escaping (Int) -> Cell
    ) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(color ?? .clear)
                    .frame(width: 8, height: 8)
                label
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .frame(width: leading)
            ForEach(headers.indices, id: \.self) { index in
                cell(index)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(index == headers.count - 1 ? Color.white.opacity(0.07) : .clear)
            }
        }
        .frame(minHeight: 28)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 地域別の年度ごとの金額。列は積み上げ棒の年度と同じ。
private struct RegionAmountTable: View {
    var region: RegionCardModel
    var currency: String?
    var leading: CGFloat

    var body: some View {
        let columns = region.columns.indices.map { index in
            BreakdownSummary.columnRows(columns: region.columns, layout: region.layout, index: index)
        }
        // 新しい年度の並びを先に、過去だけにある区分を後ろに足す。
        var labels: [(label: String, colorIndex: Int)] = []
        for column in columns.reversed() {
            for row in column where !labels.contains(where: { $0.label == row.label }) {
                labels.append((row.label, row.colorIndex))
            }
        }
        let totals = columns.map { $0.reduce(0) { $0 + $1.value } }
        let scale = Format.commonScale(
            for: columns.flatMap { $0.map { Optional($0.value) } } + totals.map { Optional($0) }, currency: currency)
        func text(_ value: Double?) -> String {
            guard let scale, let value else { return "—" }
            return Format.scaledYen(value, scale: scale)
        }
        func amount(_ column: [BreakdownColumnRow], _ label: String) -> Double? {
            let matched = column.filter { $0.label == label }
            return matched.isEmpty ? nil : matched.reduce(0) { $0 + $1.value }
        }
        var rows = labels.map { item in
            AlignedYearTable.Row(
                label: item.label, unit: "", color: BreakdownPalette.color(item.colorIndex),
                values: columns.map { text(amount($0, item.label)) })
        }
        rows.append(.init(label: "合計", unit: scale?.unit ?? "", color: nil, values: totals.map { text($0) }))
        // 日本（国内）の行がある会社だけ、それ以外の割合を出す。
        if let home = labels.first(where: { $0.label == "日本" || $0.label == "国内" })?.label {
            rows.append(
                .init(
                    label: "海外の割合", unit: "%", color: nil,
                    values: zip(columns, totals).map { column, total in
                        guard let value = amount(column, home), total > 0 else { return "—" }
                        return Format.percent((total - value) / total * 100, includeUnit: false)
                    }))
        }
        return AlignedYearTable(
            headers: region.layout.columnLabels.map { ($0, nil) }, leading: leading, rows: rows)
    }
}

extension RegionCardModel {
    /// 地域名ごとの色番号に付け替える。棒・帯・地図・一覧で同じ番号を使う。
    fileprivate func recolored(_ colors: [String: Int]) -> RegionCardModel {
        var next: [Int: Int] = [:]
        for series in layout.series where series.colorIndex >= 0 && next[series.colorIndex] == nil {
            next[series.colorIndex] = colors[series.label]
        }
        func color(_ old: Int) -> Int { next[old] ?? old }
        var result = self
        for index in result.layout.series.indices {
            result.layout.series[index].colorIndex = color(result.layout.series[index].colorIndex)
        }
        for column in result.layout.bars.indices {
            for index in result.layout.bars[column].indices {
                result.layout.bars[column][index].colorIndex = color(result.layout.bars[column][index].colorIndex)
            }
        }
        for index in result.layout.ribbons.indices {
            result.layout.ribbons[index].colorIndex = color(result.layout.ribbons[index].colorIndex)
        }
        result.map?.fills = map?.fills.mapValues(color) ?? [:]
        if let items = map?.items {
            result.map?.items = items.map { item in
                var item = item
                item.id = color(item.id)
                return item
            }
        }
        return result
    }
}
