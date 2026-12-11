import SwiftUI

/// 銘柄ページの「セグメント」「地域」カード。収益構造の次に並べる。
/// セグメントは `/waterfall/segment`（外部売上の年次推移）と `/breakdown?axis=segment`（最新期の利益）、
/// 地域は `/breakdown?axis=geography` を年ごとに取る。取れない会社は、単一セグメント・地域の開示省略（理由つき）
/// ではその旨のカードを出し、未算出・地域がセグメントそのものの会社ではカードを出さない。
struct BreakdownSections: View {
    /// 読み込み前・取得失敗は nil。読み込みは親が持つ（中身が空の View に付けた `.task` は動かないため）。
    var model: BreakdownModel?

    var body: some View {
        Group {
            SegmentSection(model: model)
            RegionSection(model: model)
        }
    }
}

/// セグメントカードだけ。ストーリーでは 1 枚ずつ見せるため、地域と分けて置けるようにしている。
struct SegmentSection: View {
    var model: BreakdownModel?

    /// このカードに出す中身があるか（ストーリーでカードを飛ばす判定に使う）。
    static func hasContent(_ model: BreakdownModel?) -> Bool {
        model?.segment != nil || model?.singleSegment == true
    }

    var body: some View {
        if let segment = model?.segment {
            SegmentCard(model: segment)
        } else if model?.singleSegment == true {
            SingleSegmentCard()
        }
    }
}

/// 地域カードだけ。
struct RegionSection: View {
    var model: BreakdownModel?

    static func hasContent(_ model: BreakdownModel?) -> Bool {
        model?.region != nil || model?.regionOmission != nil
    }

    var body: some View {
        if let region = model?.region {
            RegionCard(model: region)
        } else if let reason = model?.regionOmission {
            RegionOmittedCard(reason: reason)
        }
    }
}

// MARK: - 取得

struct SegmentCardModel {
    var columns: [BreakdownColumnInput]
    var layout: BreakdownLayout
    var rows: [SegmentSummaryRow]
    /// 最新期の `sales_basis`。`bank` は、売上高に代えて業務粗利益を載せた銀行。
    var salesBasis: String? = nil
}

struct RegionCardModel {
    var columns: [BreakdownColumnInput]
    var layout: BreakdownLayout
    var rows: [ShareSummaryRow]
}

struct BreakdownModel {
    var segment: SegmentCardModel?
    var region: RegionCardModel?
    /// 単一セグメントの会社（セグメントの内訳が無い）。カードに「単一セグメント」と出す。
    var singleSegment = false
    /// 地域のカードが組めない会社の理由（内訳 API の 404 reason。省略以外は `unavailable`）。カードに省略・未取得の旨を出す。
    var regionOmission: String?
    /// 地域がセグメントそのもの（セグメントカードで足りる）ので、地域カードは出さない。
    var regionIsSegment = false

    /// 直近 5 年（取れる分だけ）。
    static let years = APIClient.breakdownYears

    /// 失敗や 404 はカードを出さないだけ（分析ページ全体のエラーにしない）。
    /// 取れたところから `update` で順に渡す（セグメントの棒 → 利益 → 地域）。全部そろうのを待たない。
    static func load(code: String, update: @MainActor (BreakdownModel) -> Void) async {
        var latest = BreakdownModel()
        let missingReason = await loadCards(code: code) { model in
            latest = model
            update(model)
        }
        // 地域のカードが組めなかった会社は、省略の理由、または未取得の旨のカードを出す。
        guard latest.region == nil, !latest.regionIsSegment, let reason = missingReason
        else { return }
        latest.regionOmission = reason
        await update(latest)
    }

    /// 戻り値は直近の有報の地域別の省略・未取得の理由（実データがあれば nil）。
    private static func loadCards(
        code: String, update: @MainActor (BreakdownModel) -> Void
    ) async -> String? {
        // 利益（最新期）は積み上げの取得を待たずに始める。
        async let detail = try? APIClient.shared.breakdown(code: code, axis: "segment")
        // 地域の年次推移も同時に始める（セグメントの積み上げの完了を待たない）。
        // 年次推移の API は地域名を正規化済み。取れなければ、年ごとの内訳から組む。
        // 応答は直近の有報の地域別が省略・未取得かも伝える（その場合、古い年の地域カードは出さず、
        // `load` が理由のカードを出す）。
        async let regionResult = APIClient.shared.geographyWaterfallResult(code: code, years: years)
        guard let waterfall = try? await APIClient.shared.segmentWaterfall(code: code, years: years) else {
            // 内訳が「単一セグメントのため省略」と返る会社は、その旨のカードを出す。
            _ = await detail
            if await APIClient.shared.segmentNotFoundReason(code: code) == singleSegmentReason {
                await loadSingleSegment(
                    latestGeographyMissing: (await regionResult).missingReason,
                    regionWaterfall: (await regionResult).response, update: update)
            }
            return (await regionResult).missingReason
        }
        // 再編で統合された旧区分は、過去の年も 1 本にまとめる（流れを追う必要はない）。
        let columns = BreakdownBuilder.collapsingReorgs(
            BreakdownBuilder.segmentColumns(waterfall) { Format.fy($0.fyEnd) })
        // 区分が 1 つだけでは構成も推移も見えない。
        guard let latest = columns.last else { return (await regionResult).missingReason }
        guard latest.items.count >= 2 else {
            await loadSingleSegment(
                latestGeographyMissing: (await regionResult).missingReason,
                regionWaterfall: (await regionResult).response, update: update)
            return (await regionResult).missingReason
        }
        let layout = StackedLayout.make(columns: columns)
        func segmentModel(_ profitByKey: [String: Double]) -> SegmentCardModel {
            SegmentCardModel(
                columns: columns, layout: layout,
                rows: BreakdownSummary.segmentRows(columns: columns, layout: layout, profitByKey: profitByKey),
                salesBasis: waterfall.years.first?.salesBasis)
        }

        // 1 段目: 棒と、利益なしの表。
        await update(BreakdownModel(segment: segmentModel([:]), region: nil))

        // 2 段目: 利益。セグメントがすべて地域の会社は、地域カードを出さない。
        let detailRows = await detail?.breakdown?.rows ?? []
        var profitByKey: [String: Double] = [:]
        for row in detailRows {
            if let profit = row.profit?.value { profitByKey[row.segmentKey ?? row.label] = profit }
        }
        let segment = segmentModel(profitByKey)
        await update(BreakdownModel(segment: segment, region: nil))

        // 3 段目: 地域。
        // 事業名の区分が 1 つも無いときだけ（地域カードが同じ内容の繰り返しになる）。事業と地域が混ざる会社（日本ペイント）は出す。
        let segmentRows = detailRows.filter { $0.rowKind == "segment" }
        let geographic = !segmentRows.isEmpty
            && segmentRows.allSatisfy {
                $0.segmentBasis == "geographic" || BreakdownBuilder.isRegionalLabel($0.label)
            }
        var region: RegionCardModel?
        if !geographic, (await regionResult).missingReason != nil {
            // 直近の有報が省略・未取得: 古い年の実データを最新のように見せない。
        } else if !geographic {
            if let response = (await regionResult).response,
                let model = regionModel(
                    columns: BreakdownBuilder.geographyColumns(response) { Format.fy($0.fyEnd) })
            {
                region = model
            } else {
                let responses = await loadRegionResponses(code: code, waterfall: waterfall)
                region = regionModel(waterfall: waterfall, responses: responses)
            }
        }
        var final = BreakdownModel(segment: segment, region: region)
        final.regionIsSegment = geographic
        await update(final)
        return (await regionResult).missingReason
    }

    /// 内訳 API が単一セグメントと返す理由。
    private static let singleSegmentReason = "single_segment_disclosed"

    /// 単一セグメントの会社: 「単一セグメント」のカードを出し、地域は取れれば続けて出す。
    private static func loadSingleSegment(
        latestGeographyMissing: String?, regionWaterfall: GeographyWaterfallResponse?,
        update: @MainActor (BreakdownModel) -> Void
    ) async {
        await update(BreakdownModel(segment: nil, region: nil, singleSegment: true))
        // 直近の有報の地域別が省略・未取得なら、古い年の地域カードは出さない。
        guard latestGeographyMissing == nil else { return }
        if let response = regionWaterfall,
            let region = regionModel(columns: BreakdownBuilder.geographyColumns(response) { Format.fy($0.fyEnd) })
        {
            await update(BreakdownModel(segment: nil, region: region, singleSegment: true))
        }
    }

    /// 年ごとの地域別売上を並列に取る。取れなかった年は nil。結果は `waterfall.years` と同じ並び（新しい年が先頭）。
    private static func loadRegionResponses(
        code: String, waterfall: SegmentWaterfallResponse
    ) async -> [BreakdownResponse?] {
        await withTaskGroup(of: (Int, BreakdownResponse?).self) { group in
            for (index, year) in waterfall.years.enumerated() {
                guard let docId = year.docId else { continue }
                group.addTask {
                    (index, try? await APIClient.shared.breakdown(code: code, axis: "geography", docId: docId))
                }
            }
            var results = [BreakdownResponse?](repeating: nil, count: waterfall.years.count)
            for await (index, response) in group { results[index] = response }
            return results
        }
    }

    private static func regionModel(
        waterfall: SegmentWaterfallResponse, responses: [BreakdownResponse?]
    ) -> RegionCardModel? {
        var columns: [BreakdownColumnInput] = []
        for (year, response) in zip(waterfall.years, responses).reversed() {
            guard let response else { continue }
            let previous = columns.last.map { Set($0.items.map(\.label)) }
            let column = BreakdownBuilder.geographyColumn(
                label: Format.fy(year.fyEnd), previousLabels: previous, response: response)
            if !column.items.isEmpty { columns.append(column) }
        }
        return regionModel(columns: columns)
    }

    private static func regionModel(columns: [BreakdownColumnInput]) -> RegionCardModel? {
        guard let latest = columns.last, latest.items.count >= 2 else { return nil }
        let layout = StackedLayout.make(columns: columns)
        return RegionCardModel(
            columns: columns, layout: layout, rows: BreakdownSummary.shareRows(columns: columns, layout: layout))
    }
}

// MARK: - カード

/// 単一セグメントの会社。報告セグメントが 1 つ（または省略）なので、内訳のグラフは出さない。
private struct SingleSegmentCard: View {
    var body: some View {
        AnalysisCard(title: "セグメント別売上高") {
            Text("単一セグメント")
                .font(.headline)
                .foregroundStyle(Theme.text)
            AnalysisNote(text: "この会社は報告セグメントが1つ（または省略）のため、セグメント別の内訳はありません。")
        }
    }
}

/// 地域ごとの情報を有報が省略している会社。理由は有報の記載（内訳 API の reason）に沿う。
private struct RegionOmittedCard: View {
    var reason: String

    private var note: String {
        switch reason {
        case "unavailable":
            return "地域別売上高は未取得です。"
        case "same_as_segment":
            return "有価証券報告書では、地域ごとの情報はセグメント情報と同じとして省略されています。セグメント別売上高をご覧ください。"
        case "domestic_dominant_90pct":
            return "本邦の外部顧客への売上高が連結売上高の90%を超えるため、有価証券報告書では地域ごとの売上高を開示していません。"
        case "region_not_disclosed":
            return "顧客の地域別に売上・収益を把握することが困難なため、有価証券報告書では地域ごとの売上高を開示していません。"
        case "no_country_over_10pct":
            return "一国の売上高が連結売上高の10%を超える国がないため、有価証券報告書では地域ごとの売上高を開示していません。"
        default:
            return "本邦以外の外部顧客への売上高がないため、有価証券報告書では地域ごとの売上高を開示していません。"
        }
    }

    private var headline: String {
        switch reason {
        case "unavailable": return "未取得"
        case "same_as_segment": return "セグメント情報に同じ"
        default: return "地域別の開示なし"
        }
    }

    var body: some View {
        AnalysisCard(title: "地域別売上高") {
            Text(headline)
                .font(.headline)
                .foregroundStyle(Theme.text)
            AnalysisNote(text: note)
        }
    }
}

/// 積み上げ棒（金額）と 100% 積み上げ棒（構成比）の切り替え。
private enum BarMode: String, CaseIterable, Identifiable {
    case amount = "積み上げ"
    case share = "100%"

    var id: String { rawValue }

    /// 切り替えにはアイコンを出す（読み上げ用の名前は `rawValue`）。
    var symbol: String {
        switch self {
        case .amount: return "chart.bar.fill"
        case .share: return "percent"
        }
    }
}

private struct BarModePicker: View {
    @Binding var mode: BarMode

    var body: some View {
        Picker("棒グラフの表示", selection: $mode) {
            ForEach(BarMode.allCases) { mode in
                Image(systemName: mode.symbol)
                    .accessibilityLabel(mode.rawValue)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

private struct SegmentCard: View {
    var model: SegmentCardModel
    @State private var mode: BarMode = .amount

    /// マイナスの区分がある会社は合計が定まらないので、100% 棒には切り替えない。
    private var canNormalize: Bool { !model.layout.hasNegative }
    private var layout: BreakdownLayout {
        mode == .share && canNormalize
            ? StackedLayout.make(columns: model.columns, normalized: true) : model.layout
    }

    private let profitWidth: CGFloat = 88
    private let marginWidth: CGFloat = 64

    /// 利益の列は 1 つの単位にそろえる（行ごとに億円・百万円が混ざらない）。
    private var profitScale: Format.YenScale? {
        Format.commonScale(for: model.rows.map(\.profit))
    }

    private func profitText(_ profit: Double?) -> String {
        guard let profit, let scale = profitScale else { return "—" }
        let scaled = profit / scale.divisor
        // 単位に比べて小さい値は小数 1 桁まで出す（0 に丸めて見えなくしない）。
        let small = model.rows.contains { row in
            guard let value = row.profit else { return false }
            return value != 0 && abs(value / scale.divisor) < 10
        }
        return Format.groupedNumber(scaled, fractionDigits: small ? max(scale.fractionDigits, 1) : scale.fractionDigits)
    }

    /// 利益率。小数 1 桁で 0 になる値は符号を付けない（-0.0% を出さない）。
    private func marginText(_ ratio: Double?) -> String {
        guard let ratio else { return "—" }
        let percent = (ratio * 1000).rounded() / 10
        return Format.percent(percent == 0 ? 0 : ratio * 100)
    }

    var body: some View {
        AnalysisCard(
            title: "セグメント別売上高",
            accessory: canNormalize ? AnyView(BarModePicker(mode: $mode)) : nil
        ) {
            StackedBarChart(layout: layout, accessibilityText: "セグメント別の外部売上の年次推移")
            segmentTable
            if model.salesBasis == "bank" {
                AnalysisNote(
                    text: "同社は売上高に代えて、セグメント別の業務粗利益を開示しています。")
            }
            AnalysisNote(
                text: (layout.isNormalized ? "棒は外部売上の構成比（各年の合計を100%、棒の上の数字は合計 \(model.layout.unitName)）。" : "棒は外部売上（\(model.layout.unitName)）。")
                    + (model.layout.hasNegative
                        ? "マイナスの区分は 0 から下向きに積み、折れ線と棒の上の数字は区分の合計（マイナスを差し引いた値）です。"
                        : "")
                    + "利益は最新期のセグメント利益（消去・全社を除く）です。")
        }
    }

    /// 長いセグメント名は折り返して全部見せる。数字の列は幅を固定して左に揃える。
    private var segmentTable: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(model.layout.columnLabels.last ?? "")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(profitScale.map { "利益（\($0.unit)）" } ?? "利益").frame(width: profitWidth, alignment: .leading)
                Text("利益率").frame(width: marginWidth, alignment: .leading)
            }
            .font(.caption)
            .foregroundStyle(Theme.textMuted)
            ForEach(model.rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    SeriesLabel(label: row.label, colorIndex: row.colorIndex, mark: row.mark)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(profitText(row.profit))
                        .foregroundStyle(BreakdownFormat.signColor(row.profit, neutralPositive: true))
                        .frame(width: profitWidth, alignment: .leading)
                    // `.font(nil)` は親の footnote を引き継がず本文の既定サイズに戻るので、利益と同じフォントを明示する。
                    Text(row.mark == .noSales ? "売上なし" : marginText(row.margin))
                        .font(row.mark == .noSales ? .caption2 : .footnote.monospacedDigit())
                        .foregroundStyle(row.mark == .noSales ? Theme.textMuted : Theme.text)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: marginWidth, alignment: .leading)
                }
                .font(.footnote.monospacedDigit())
            }
        }
    }
}

private struct RegionCard: View {
    var model: RegionCardModel
    @State private var mode: BarMode = .amount

    private var canNormalize: Bool { !model.layout.hasNegative }
    private var layout: BreakdownLayout {
        mode == .share && canNormalize
            ? StackedLayout.make(columns: model.columns, normalized: true) : model.layout
    }

    var body: some View {
        AnalysisCard(
            title: "地域別売上高",
            accessory: canNormalize ? AnyView(BarModePicker(mode: $mode)) : nil
        ) {
            StackedBarChart(layout: layout, accessibilityText: "地域別売上の年次推移")
            // 表は出さず、凡例（最新期の地域）だけ。
            WrappingLayout(spacing: 14, lineSpacing: 8) {
                ForEach(model.rows) { row in
                    SeriesLabel(label: row.label, colorIndex: row.colorIndex, mark: .none)
                        .font(.footnote)
                }
            }
            AnalysisNote(
                text: layout.isNormalized
                    ? "棒は地域別売上高の構成比（各年の合計を100%、棒の上の数字は合計 \(model.layout.unitName)）。"
                    : "棒は地域別売上高（\(model.layout.unitName)）。")
            if model.columns.contains(where: \.isMissingYear) {
                AnalysisNote(text: "灰色の棒は、地域別の内訳が無い年の連結売上高です。")
            }
        }
    }
}

/// 子を左から並べ、幅を超えたら次の行に折り返す（凡例用）。
private struct WrappingLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { rows.append([]); x = 0 }
            rows[rows.count - 1].append(index)
            x += size.width + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let grouped = rows(subviews, width: width)
        let heights = grouped.map { $0.map { subviews[$0].sizeThatFits(.unspecified).height }.max() ?? 0 }
        let height = heights.reduce(0, +) + lineSpacing * CGFloat(max(grouped.count - 1, 0))
        return CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            var rowHeight: CGFloat = 0
            for index in row {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            y += rowHeight + lineSpacing
        }
    }
}

private struct SeriesLabel: View {
    var label: String
    var colorIndex: Int
    var mark: BreakdownMark

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(BreakdownPalette.color(colorIndex))
                .frame(width: 10, height: 10)
            Text(label)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let text = BreakdownPalette.markText(mark) {
                Text(text)
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }
}

// MARK: - 表示の部品

extension BreakdownLayout {
    /// 縦軸の単位名（最大の合計から決める。例: 億円）。
    var unitName: String {
        Format.commonScale(for: [max(axisMax, -axisMin)])?.unit ?? "円"
    }
}

enum BreakdownPalette {
    private static let colors: [Color] = [
        Color(red: 0.29, green: 0.64, blue: 1.00),
        Color(red: 1.00, green: 0.62, blue: 0.04),
        Color(red: 0.19, green: 0.82, blue: 0.35),
        Color(red: 0.75, green: 0.35, blue: 0.95),
        Color(red: 0.39, green: 0.82, blue: 1.00),
        Color(red: 1.00, green: 0.84, blue: 0.04),
        Color(red: 1.00, green: 0.39, blue: 0.51),
        Color(red: 0.56, green: 0.56, blue: 0.58),
        // 1 列に 9 区分ある会社（日立など）でも色がかぶらないよう、`StackedLayout.paletteSize` まで足す。
        Color(red: 0.00, green: 0.70, blue: 0.67),
        Color(red: 0.64, green: 0.52, blue: 0.37),
        Color(red: 0.37, green: 0.36, blue: 0.90),
        Color(red: 0.78, green: 0.88, blue: 0.20),
    ]

    static func ribbonOpacity(_ style: BreakdownFlow.Style) -> Double {
        switch style {
        case .solid: return 0.28
        case .restated: return 0.14
        case .split: return 0.55
        }
    }

    /// 負の番号（単一セグメントの棒）は系列の色を持たず、中立色。
    static func color(_ index: Int) -> Color {
        index < 0 ? Theme.textMuted.opacity(0.55) : colors[index % colors.count]
    }

    static func markText(_ mark: BreakdownMark) -> String? {
        switch mark {
        case .none: return nil
        case .reorg: return "再編"
        // 「新規」「終了」は断定しない（地域名の表記ゆれや再編で出がち）ので棒の中には出さない。
        // サーバーが終了・分割と判定した区分だけ文字を出す。
        case .new, .ended: return nil
        case .closed: return "終了"
        case .split: return "分割"
        // 単一セグメントの年は棒に文字を出さない（凡例の灰色で足りる）。
        case .single: return nil
        // 売上なしは利益率の列に出す（名前の横には出さない）。
        case .noSales: return nil
        case .missing: return nil
        }
    }
}

enum BreakdownFormat {
    static func signedPercent(_ ratio: Double?) -> String {
        guard let ratio else { return "—" }
        return String(format: "%+.1f%%", ratio * 100)
    }

    static func signedPoints(_ points: Double?) -> String {
        guard let points else { return "—" }
        return String(format: "%+.1fpt", points)
    }

    /// 増減は緑・赤。値なしと 0 は文字色。利益（`neutralPositive`）は黒字を文字色のままにし、赤字だけ赤にする。
    static func signColor(_ value: Double?, neutralPositive: Bool = false) -> Color {
        guard let value, value != 0 else { return Theme.text }
        if value < 0 { return Theme.negative }
        return neutralPositive ? Theme.text : Theme.positive
    }
}

/// 年次の積み上げ棒。棒と、年の間の帯（サーバーの `reorg_flows`）と、棒の中の印（再編・終了・分割）を `Canvas` で描く。
/// 配置は `StackedLayout`（`swift test` 済み）が決める。0 の線は太く明るくする。
private struct StackedBarChart: View {
    var layout: BreakdownLayout
    var accessibilityText: String

    private let chartHeight: CGFloat = 220
    private let baseLabelBand: CGFloat = 22
    /// 年ラベルの下に「再編」を出す年があるときだけ、下の余白を広げる。
    private var labelBand: CGFloat { layout.columnReorged.contains(true) ? baseLabelBand + 12 : baseLabelBand }
    /// 縦軸の文字を置く左の余白。
    private let axisInset: CGFloat = 40

    var body: some View {
        Canvas { context, size in
            let plotHeight = size.height - labelBand
            let plotWidth = size.width - axisInset
            // 100% 棒の縦軸は構成比。棒の上の合計の単位は金額の最大から決める。
            let totalUnit = Format.commonScale(
                for: [layout.isNormalized ? (layout.columnNets.max() ?? 0) : max(layout.axisMax, -layout.axisMin)])
            func x(_ value: Double) -> CGFloat { axisInset + CGFloat(value) * plotWidth }
            func w(_ value: Double) -> CGFloat { CGFloat(value) * plotWidth }
            func y(_ value: Double) -> CGFloat { CGFloat(value) * plotHeight }

            // 目盛り線（他のグラフと同じ破線・色）と縦軸の文字（共通の単位、単位名は注記）。
            if layout.axisMax - layout.axisMin > 0 {
                let unit = totalUnit
                for rawTick in NiceTicks.make(lower: layout.axisMin, upper: layout.axisMax) {
                    // -0.0 を「-0.0」と描かない。
                    let tick = rawTick == 0 ? 0 : rawTick
                    let position = layout.y(forValue: tick)
                    guard position >= 0, position <= 1 else { continue }
                    var line = Path()
                    line.move(to: CGPoint(x: axisInset, y: y(position)))
                    line.addLine(to: CGPoint(x: size.width, y: y(position)))
                    context.stroke(line, with: .color(ChartStyle.gridColor), style: ChartStyle.grid)
                    let text = layout.isNormalized
                        ? String(format: "%.0f%%", tick * 100)
                        : (unit.map { Format.scaledYen(tick, scale: $0) } ?? Format.autoYen(tick))
                    context.draw(
                        context.resolve(Text(text).font(.caption2).foregroundStyle(Theme.textMuted)),
                        at: CGPoint(x: axisInset - 6, y: y(position)), anchor: .trailing)
                }
            }

            // 年の間の帯（棒の下に描く）。組み替えられた区分は薄く、分割の枝は細く濃いめに。
            for ribbon in layout.ribbons {
                var path = Path()
                let midX = (x(ribbon.leftX) + x(ribbon.rightX)) / 2
                path.move(to: CGPoint(x: x(ribbon.leftX), y: y(ribbon.leftTop)))
                path.addCurve(
                    to: CGPoint(x: x(ribbon.rightX), y: y(ribbon.rightTop)),
                    control1: CGPoint(x: midX, y: y(ribbon.leftTop)),
                    control2: CGPoint(x: midX, y: y(ribbon.rightTop)))
                path.addLine(to: CGPoint(x: x(ribbon.rightX), y: y(ribbon.rightBottom)))
                path.addCurve(
                    to: CGPoint(x: x(ribbon.leftX), y: y(ribbon.leftBottom)),
                    control1: CGPoint(x: midX, y: y(ribbon.rightBottom)),
                    control2: CGPoint(x: midX, y: y(ribbon.leftBottom)))
                path.closeSubpath()
                context.fill(
                    path,
                    with: .color(
                        BreakdownPalette.color(ribbon.colorIndex)
                            .opacity(BreakdownPalette.ribbonOpacity(ribbon.style))))
            }

            for column in layout.bars {
                for bar in column {
                    let rect = CGRect(x: x(bar.x), y: y(bar.y), width: w(bar.width), height: y(bar.height))
                    context.fill(Path(rect), with: .color(BreakdownPalette.color(bar.colorIndex)))
                    context.stroke(Path(rect), with: .color(Theme.card), lineWidth: 1.5)
                    // 終了・分割はサーバーの判定なので、低めの棒でも文字を出す。
                    let minimum: CGFloat = bar.mark == .closed || bar.mark == .split ? 11 : 14
                    if let text = BreakdownPalette.markText(bar.mark), rect.height >= minimum {
                        let label = context.resolve(
                            Text(text).font(.system(size: 10, weight: .bold)).foregroundStyle(Color.black.opacity(0.78)))
                        context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
                    }
                }
            }

            // 0 の線。
            var zero = Path()
            zero.move(to: CGPoint(x: axisInset, y: y(layout.zeroY)))
            zero.addLine(to: CGPoint(x: size.width, y: y(layout.zeroY)))
            context.stroke(zero, with: .color(Theme.text.opacity(0.85)), lineWidth: 1.5)

            for (index, center) in layout.columnCenters.enumerated() {
                context.draw(
                    context.resolve(
                        Text(layout.columnLabels[index]).font(.caption2).foregroundStyle(Theme.textMuted)),
                    at: CGPoint(x: x(center), y: plotHeight + baseLabelBand / 2 + 2), anchor: .center)
                if index < layout.columnReorged.count, layout.columnReorged[index] {
                    let changed = index < layout.columnBasisChanged.count && layout.columnBasisChanged[index]
                    context.draw(
                        context.resolve(
                            Text(changed ? "切り方変更" : "再編").font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.textMuted.opacity(0.8))),
                        at: CGPoint(x: x(center), y: plotHeight + baseLabelBand + 6), anchor: .center)
                }
                // 棒の上の数字は区分の合計（マイナスの区分を差し引いた値）。折れ線の点と同じ値。
                let top = layout.bars[index].filter { $0.value > 0 }.map(\.y).min() ?? layout.zeroY
                let net = index < layout.columnNets.count ? layout.columnNets[index] : layout.columnTotals[index]
                context.draw(
                    context.resolve(
                        Text(totalUnit.map { Format.scaledYen(net, scale: $0) } ?? Format.autoYen(net)).font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.text)),
                    at: CGPoint(x: x(center), y: y(top) - 9), anchor: .center)
            }

            // マイナスの区分がある会社だけ、区分合計の折れ線を重ねる（無いときは棒の上端と同じ高さで重複する）。
            if layout.hasNegative, layout.columnNets.count == layout.columnCenters.count {
                let points = zip(layout.columnCenters, layout.columnNets).map {
                    CGPoint(x: x($0), y: y(layout.y(forValue: $1)))
                }
                var line = Path()
                line.addLines(points)
                context.stroke(line, with: .color(Theme.text), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                for point in points {
                    let dot = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
                    context.fill(Path(ellipseIn: dot), with: .color(Theme.text))
                    context.stroke(Path(ellipseIn: dot), with: .color(Theme.card), lineWidth: 1.5)
                }
            }
        }
        .frame(height: chartHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}
