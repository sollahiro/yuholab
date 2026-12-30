import OSLog
import SwiftUI

/// 銘柄ページの「地域」カード。利益率の次に並べる。事業別カードは出さない（最新年度だけで一貫性に欠けるため、12/25 そらひろ決定）。
/// 地域は `/waterfall/geography`、取れなければ `/breakdown?axis=geography` を年ごとに取る。取れない会社は、地域の開示省略（理由つき）
/// ではその旨のカードを出し、未算出・地域がセグメントそのものの会社ではカードを出さない。
struct BreakdownSections: View {
    /// 読み込み前・取得失敗は nil。読み込みは親が持つ（中身が空の View に付けた `.task` は動かないため）。
    var model: BreakdownModel?
    var isBank = false
    /// 取得に失敗したときの「再試行」。
    var onRetry: (() -> Void)?

    var body: some View {
        Group {
            RegionSection(model: model, isBank: isBank, onRetry: onRetry)
        }
    }
}

/// 地域カードだけ。
struct RegionSection: View {
    var model: BreakdownModel?
    var isBank = false
    var onRetry: (() -> Void)?

    /// 銀行の地域別は経常収益。報告セグメントが地域の会社はセグメントの値（銀行は業務粗利益）なので呼び替えない。
    private var salesName: String { isBank && model?.regionIsSegment != true ? "経常収益" : "売上高" }

    static func hasContent(_ model: BreakdownModel?) -> Bool {
        model?.region != nil || model?.regionOmission != nil || model?.regionLoadFailed == true
    }

    var body: some View {
        if let region = model?.region {
            RegionCard(model: region, salesName: salesName)
        } else if let reason = model?.regionOmission {
            RegionOmittedCard(reason: reason, salesName: salesName)
        } else if model?.regionLoadFailed == true {
            RegionFailedCard(salesName: salesName, onRetry: onRetry)
        }
    }
}

// MARK: - 取得

struct RegionCardModel {
    var columns: [BreakdownColumnInput]
    var layout: BreakdownLayout
    var rows: [ShareSummaryRow]
    /// 最新年度の世界地図。地理タグで塗れないとき（解けない行・国内/海外だけなど）は nil（グラフだけ）。
    var map: RegionMapModel?
}

struct BreakdownModel {
    var region: RegionCardModel?
    /// 地域のカードが組めない会社の理由（内訳 API の 404 reason。省略以外は `unavailable`）。カードに省略・未取得の旨を出す。
    var regionOmission: String?
    /// 報告セグメントが地域そのもの。地域の省略カードは出さない。
    var regionIsSegment = false
    /// 通信の失敗（タイムアウトを含む）で地域のカードが組めなかった。「開示がない」とは別に、再試行を出す。
    var regionLoadFailed = false

    /// 直近 5 年（取れる分だけ）。
    static let years = APIClient.breakdownYears

    /// 失敗や 404 はカードを出さないだけ（分析ページ全体のエラーにしない）。
    /// 取れたところから `update` で順に渡す（地域）。全部そろうのを待たない。
    static func load(code: String, update: @MainActor (BreakdownModel) -> Void) async {
        var latest = BreakdownModel()
        let outcome = await loadCards(code: code) { model in
            latest = model
            update(model)
        }
        let missingReason = outcome.missingReason
        if latest.region == nil, !latest.regionIsSegment, missingReason == nil, outcome.failed {
            latest.regionLoadFailed = true
            await update(latest)
            return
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
    ) async -> (missingReason: String?, failed: Bool) {
        // 遅いときにどの通信で待ったかを後から見られるよう、段ごとの経過時間を残す（Console.app の subsystem で絞る）。
        let started = ContinuousClock.now
        func mark(_ step: String) {
            Logger(subsystem: "BlueTicker", category: "region-card")
                .info("\(code, privacy: .public) \(step, privacy: .public) \(String(describing: started.duration(to: .now)), privacy: .public)")
        }
        defer { mark("done") }
        // 地図の材料は、グラフの通信を待たずに先頭から並行で取る（取れなければ nil）。
        let mapInputs = Task { () -> (regions: GeoRegionsResponse?, latest: BreakdownResponse?) in
            async let regions = try? APIClient.shared.geoRegions()
            async let latest = try? APIClient.shared.breakdown(code: code, axis: "geography")
            return (await regions, await latest)
        }
        // 事業別カードは出さない。報告セグメントが地域の会社かの判定にだけ、最新年度のセグメント内訳（`breakdown?axis=segment`）を使う。
        async let detail = try? APIClient.shared.breakdown(code: code, axis: "segment")
        // 年度の見出しと、地域の年ごとの取得に使う決算期（最新が先頭）。
        async let financials = try? APIClient.shared.financials(code: code)
        // 地域の年次推移も同時に始める。年次推移の API は地域名を正規化済み。取れなければ、年ごとの内訳から組む。
        // 応答は直近の有報の地域別が省略・未取得かも伝える（その場合、古い年の地域カードは出さず、
        // `load` が理由のカードを出す）。
        async let regionResult = APIClient.shared.geographyWaterfallOutcome(code: code, years: years)
        let detailResponse = await detail
        mark("segment")
        let detailRows = detailResponse?.breakdown?.rows ?? []
        let segmentRows = detailRows.filter { $0.rowKind == "segment" }
        // 決算期の新しい順（直近 `years` 年）。
        let fyYears = Array(
            ((await financials)?.years ?? []).filter { $0.fyEnd != nil }
                .sorted { ($0.fyEnd ?? "") > ($1.fyEnd ?? "") }.prefix(years))
        // 報告セグメントが全部地域名の会社（事業名の区分が無い）。事業と地域が混ざる会社（日本ペイント）は含めない。
        // 区分が 2 つ未満（単一セグメント・連結合計だけ）は対象外。
        let geographic = segmentRows.count >= 2
            && segmentRows.allSatisfy {
                $0.segmentBasis == "geographic" || BreakdownBuilder.isRegionalLabel($0.label)
            }
        var region: RegionCardModel?
        if geographic {
            // 報告セグメントが地域の会社は、報告セグメントの値で地域別を出す。
            // 年次推移（`waterfall/geography`）が読み替えた年と地理タグのつなぎ（帯）を返すときはそれで組む。
            // 古いサーバー・取れないときは、最新年度の 1 列だけ（過去年度の報告セグメントは取らない）。
            if let response = (await regionResult).response,
                let model = regionModel(
                    columns: BreakdownBuilder.geographyColumns(response) { Format.fy($0.fyEnd) })
            {
                region = model
            } else {
                region = regionModel(
                    columns: [
                        BreakdownBuilder.segmentRowsColumn(
                            label: Format.fy(fyYears.first?.fyEnd), rows: segmentRows)
                    ])
            }
        } else if (await regionResult).missingReason != nil {
            // 直近の有報が省略・未取得: 古い年の実データを最新のように見せない。
        } else {
            if let response = (await regionResult).response,
                let model = regionModel(
                    columns: BreakdownBuilder.geographyColumns(response) { Format.fy($0.fyEnd) })
            {
                region = model
            } else {
                let responses = await loadRegionResponses(code: code, years: fyYears)
                region = regionModel(years: fyYears, responses: responses)
            }
        }
        // 地図の材料（展開表・最新年度の地域別）は先頭から並行で取っている。グラフが組めたら、地図の材料を少しだけ待つ。
        // 間に合えば地図つきで、間に合わなければグラフだけで先に表示し、材料が届いたら地図を足す（通信が止まっても出ない状態にしない）。
        func makeMap(_ inputs: (regions: GeoRegionsResponse?, latest: BreakdownResponse?)) -> RegionMapModel? {
            guard let regions = inputs.regions else { return nil }
            // 地域別の開示（geography 軸）があれば、グラフ・表と同じ項目の行で地図を作る。
            // 報告セグメントが地域の会社でも、地域別の方が細かいことが多い（オークマ: 4 → 6）。
            // 地域別が無い・塗れないときだけ、最新の報告セグメントの行（segment 軸）を地図の行にする。
            var map = inputs.latest.flatMap { RegionMapModel.make(response: $0, regions: regions) }
            if map == nil, geographic, let detailResponse {
                map = RegionMapModel.make(response: detailResponse, regions: regions)
            }
            return map
        }
        if region != nil {
            let inputsReady = await Self.waitOrTimeout(seconds: Self.mapGraceSeconds) { _ = await mapInputs.value }
            if inputsReady { region?.map = makeMap(await mapInputs.value) }
            var early = BreakdownModel(region: region)
            early.regionIsSegment = geographic
            await update(early)
            mark(inputsReady ? "map-and-chart-shown" : "chart-shown")
            if !inputsReady {
                region?.map = makeMap(await mapInputs.value)
                mark("map-added")
            }
        }
        var final = BreakdownModel(region: region)
        final.regionIsSegment = geographic
        await update(final)
        let outcome = await regionResult
        return (outcome.missingReason, outcome.failed && region == nil)
    }

    /// グラフが組めてから地図の材料を待つ長さ。これを過ぎたらグラフだけで先に出す。
    private static let mapGraceSeconds = 2.5

    /// `operation` が終わるのを `seconds` 秒まで待つ。終わったら true、時間切れなら false（`operation` は止めない）。
    private static func waitOrTimeout(seconds: Double, _ operation: @escaping @Sendable () async -> Void) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = OneShot(continuation)
            Task { await operation(); once.resume(true) }
            Task { try? await Task.sleep(for: .seconds(seconds)); once.resume(false) }
        }
    }

    /// 年ごとの地域別売上を並列に取る。取れなかった年は nil。結果は `years` と同じ並び（新しい年が先頭）。
    private static func loadRegionResponses(
        code: String, years: [FinancialsYear]
    ) async -> [BreakdownResponse?] {
        await withTaskGroup(of: (Int, BreakdownResponse?).self) { group in
            for (index, year) in years.enumerated() {
                guard let docId = year.docId else { continue }
                group.addTask {
                    (index, try? await APIClient.shared.breakdown(code: code, axis: "geography", docId: docId))
                }
            }
            var results = [BreakdownResponse?](repeating: nil, count: years.count)
            for await (index, response) in group { results[index] = response }
            return results
        }
    }

    private static func regionModel(
        years: [FinancialsYear], responses: [BreakdownResponse?]
    ) -> RegionCardModel? {
        var columns: [BreakdownColumnInput] = []
        for (year, response) in zip(years, responses).reversed() {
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

/// 継続を 1 回だけ再開する（時間切れと完了の早いほう）。
private final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

    func resume(_ value: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

/// 通信に失敗して地域別が出せなかったとき。開示がないこととは別に、読み込めなかった旨と再試行を出す。
private struct RegionFailedCard: View {
    var salesName: String
    var onRetry: (() -> Void)?

    var body: some View {
        AnalysisCard(title: "地域別\(salesName)") {
            VStack(spacing: 12) {
                AnalysisNote(text: "読み込めませんでした。")
                if let onRetry {
                    Button("再試行", action: onRetry)
                        .buttonStyle(.bordered)
                        .tint(Theme.accent)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
        }
    }
}

/// 地域ごとの情報を有報が省略している会社。理由は有報の記載（内訳 API の reason）に沿う。
private struct RegionOmittedCard: View {
    var reason: String
    var salesName: String

    /// 文中の「売上」。銀行は「経常収益」。
    private var sales: String { salesName == "売上高" ? "売上" : salesName }

    private var note: String {
        switch reason {
        case "unavailable":
            // 未取り込みと「有報に記載が見つからない」の両方がここに来るので、見出しだけ出す。
            return ""
        case "same_as_segment":
            return "事業の区分と同じためです。"
        case "domestic_dominant_90pct":
            return "国内\(sales)が9割超のため、地域別の内訳は開示されていません。"
        case "region_not_disclosed":
            return "地域別の集計が難しいため開示なし。"
        case "no_country_over_10pct":
            return "\(sales)の1割を超える国がないため開示なし。"
        case "domestic_immaterial_overseas":
            return "海外の割合が小さいため、地域別の内訳は開示されていません。"
        default:
            return "海外\(sales)がないため開示なし。"
        }
    }

    private var headline: String {
        switch reason {
        case "unavailable": return "地域別の内訳は表示できません"
        default: return "地域別の開示はありません"
        }
    }

    var body: some View {
        AnalysisCard(title: "地域別\(salesName)") {
            if reason == "domestic_dominant_90pct" || reason == "no_overseas_sales"
                || reason == "domestic_immaterial_overseas"
            {
                // 国内だけの会社は、地図の日本だけを大きく塗り、「90%+」「≤100%」「100%」を載せる（切り替えボタンは出さない）。
                RegionMapPanel(model: .domesticDominant(
                    share: reason == "domestic_dominant_90pct" ? .over90
                        : reason == "domestic_immaterial_overseas" ? .upTo100 : .all),
                    salesName: salesName)
                AnalysisNote(text: note)
            } else {
                Text(headline)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                if !note.isEmpty {
                    AnalysisNote(text: note)
                }
            }
        }
    }
}

/// 積み上げ棒（金額）と 100% 積み上げ棒（構成比）の切り替え。
enum BarMode: String, CaseIterable, Identifiable {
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

struct BarModePicker: View {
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

/// 年ごとの表を重ねて置き、選んだ年だけを見せる。いちばん行の多い年の高さでそろうので、年を変えてもカードの高さが変わらない。
private struct YearTables<Table: View>: View {
    var count: Int
    var selected: Int
    @ViewBuilder var table: (Int) -> Table

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<count, id: \.self) { index in
                table(index)
                    .opacity(index == selected ? 1 : 0)
                    .accessibilityHidden(index != selected)
                    .allowsHitTesting(index == selected)
            }
        }
    }
}

/// 金額の列の単位と桁。全年度・全区分で 1 つの単位にそろえ、単位に比べて小さい値があるときは小数 1 桁まで出す。
private struct AmountColumn {
    var scale: Format.YenScale?
    var fractionDigits: Int

    init(values: [Double]) {
        scale = Format.commonScale(for: values)
        guard let scale else { fractionDigits = 0; return }
        let small = values.contains { $0 != 0 && abs($0 / scale.divisor) < 10 }
        fractionDigits = small ? max(scale.fractionDigits, 1) : scale.fractionDigits
    }

    var unit: String { scale?.unit ?? "" }

    func text(_ value: Double?) -> String {
        guard let value, let scale else { return "—" }
        return Format.groupedNumber(value / scale.divisor, fractionDigits: fractionDigits)
    }
}

/// 構成比。小数 1 桁で 0 になる値は符号を付けない（-0.0% を出さない）。
private func shareText(_ ratio: Double?) -> String {
    guard let ratio else { return "—" }
    let percent = (ratio * 1000).rounded() / 10
    return Format.percent(percent == 0 ? 0 : ratio * 100)
}

private struct RegionCard: View {
    var model: RegionCardModel
    var salesName: String
    @State private var mode: BarMode = .amount
    /// 棒をタップして選んだ年（列の番号）。nil は最新期。
    @State private var selected: Int?
    /// 地図があるときは地図から始める（切り替えでグラフ＝年次推移）。
    @State private var showMap: Bool
    @Environment(\.shortCharts) private var short

    /// 右の欄に出す、選んでいる年の構成比。
    private var sideItems: [StorySideItem] {
        BreakdownSummary.columnRows(columns: model.columns, layout: model.layout, index: selectedIndex).map {
            StorySideItem(title: $0.label, color: BreakdownPalette.color($0.colorIndex), value: shareText($0.share))
        }
    }

    init(model: RegionCardModel, salesName: String) {
        self.model = model
        self.salesName = salesName
        // 最初から地図があるときだけ地図で始める。あとから地図が届いても、見ているグラフを勝手に切り替えない（切り替えボタンは出る）。
        _showMap = State(initialValue: model.map != nil)
    }

    private var canNormalize: Bool { !model.layout.hasNegative }
    private var layout: BreakdownLayout {
        mode == .share && canNormalize
            ? StackedLayout.make(columns: model.columns, normalized: true) : model.layout
    }

    private var accessory: AnyView? {
        guard model.map != nil else { return canNormalize ? AnyView(BarModePicker(mode: $mode)) : nil }
        return AnyView(
            HStack(spacing: 8) {
                if !showMap && canNormalize { BarModePicker(mode: $mode) }
                RegionViewToggle(showMap: $showMap)
            })
    }

    private var selectedIndex: Int {
        let last = model.columns.count - 1
        guard let selected, model.columns.indices.contains(selected) else { return last }
        return selected
    }

    var body: some View {
        AnalysisCard(title: "地域別\(salesName)", accessory: accessory) {
            if showMap, let map = model.map {
                // 横長の小さい画面は下が空くので、地図を少し下げる。
                RegionMapPanel(model: map, salesName: salesName)
                    .padding(.top, short ? 56 : 0)
            } else {
                StackedBarChart(
                    layout: layout, accessibilityText: "地域別\(salesName)の年次推移",
                    axisRange: (model.layout.axisMin, model.layout.axisMax),
                    selected: selectedIndex, onSelect: { selected = $0 })
                if short {
                    Color.clear.frame(height: 0).preference(key: StorySideItemsKey.self, value: sideItems)
                } else {
                    YearTables(count: model.columns.count, selected: selectedIndex) { index in
                        RegionYearTable(model: model, salesName: salesName, index: index)
                    }
                }
                if !short, model.columns.contains(where: \.isMissingYear) {
                    MissingYearLegend(salesName: salesName)
                }
            }
        }
    }
}

/// 表の列見出し。単位があれば名前の下の行に「（十億円）」のように置く。
private func tableHeader(_ name: String, unit: String) -> String {
    unit.isEmpty ? name : "\(name)\n（\(unit)）"
}

/// 灰色の棒の凡例。地域別の内訳が無い年は、連結売上高を灰色で出す。
private struct MissingYearLegend: View {
    var salesName: String

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.textMuted.opacity(0.55))
                .frame(width: 10, height: 10)
            Text("内訳なし（全体の\(salesName)）")
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 地域の 1 年分の表（地域・売上高・構成比と合計）。
private struct RegionYearTable: View {
    var model: RegionCardModel
    var salesName: String
    var index: Int

    private let salesWidth: CGFloat = 76
    private let shareWidth: CGFloat = 56

    private var rows: [BreakdownColumnRow] {
        BreakdownSummary.columnRows(columns: model.columns, layout: model.layout, index: index)
    }

    var body: some View {
        let sales = AmountColumn(values: model.columns.flatMap { $0.items.map(\.value) })
        let total = rows.reduce(0) { $0 + $1.value }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 8) {
                Text(model.columns.indices.contains(index) ? model.columns[index].label : "")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(tableHeader(salesName, unit: sales.unit))
                    .frame(width: salesWidth, alignment: .trailing)
                Text("構成比").frame(width: shareWidth, alignment: .trailing)
            }
            // 見出しは縮めず同じ大きさにそろえる。単位は名前の下の行に置く。
            .font(.caption)
            .foregroundStyle(Theme.textMuted)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SeriesLabel(label: row.label, colorIndex: row.colorIndex, mark: .none)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(sales.text(row.value))
                        .foregroundStyle(BreakdownFormat.signColor(row.value, neutralPositive: true))
                        .frame(width: salesWidth, alignment: .trailing)
                    Text(shareText(row.share))
                        .frame(width: shareWidth, alignment: .trailing)
                }
                .font(.footnote.monospacedDigit())
            }
            Divider().overlay(Color.white.opacity(0.12))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("合計")
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(sales.text(total))
                    .frame(width: salesWidth, alignment: .trailing)
                // 合計の構成比（100%）は出さない。列の幅だけ取って、ほかの列をそろえる。
                Text("")
                    .frame(width: shareWidth, alignment: .trailing)
            }
            .font(.footnote.monospacedDigit().bold())
            .lineLimit(1)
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
        // 「その他」は地図の一覧と同じ薄い灰色。
        if index == StackedLayout.othersColorIndex { return Theme.textMuted.opacity(0.35) }
        return index < 0 ? Theme.textMuted.opacity(0.55) : colors[index % colors.count]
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
struct StackedBarChart: View {
    var layout: BreakdownLayout
    var accessibilityText: String
    /// 金額の縦軸の下端と上端。100% 棒に切り替えてもグラフの幅を変えないために、左の余白はこの金額の目盛りで決める。
    var axisRange: (min: Double, max: Double)
    /// 選んでいる年（列の番号）。ほかの年の棒は薄くする。
    var selected: Int? = nil
    /// 棒（年）をタップしたとき。
    var onSelect: ((Int) -> Void)? = nil
    @State private var width: CGFloat = 0
    @Environment(\.chartColumnLeading) private var columnLeading
    @Environment(\.shortCharts) private var short
    @Environment(\.tightCharts) private var tight

    private var chartHeight: CGFloat { short ? 250 : (columnLeading == nil ? 220 : (tight ? 110 : 150)) }
    /// 低いグラフは、いちばん高い棒の上の金額が切れないように上を空ける。
    private var topBand: CGFloat { tight ? 10 : 0 }
    private let baseLabelBand: CGFloat = 22
    /// 年ラベルの下に「再編」を出す年があるときだけ、下の余白を広げる。
    private var labelBand: CGFloat { layout.columnReorged.contains(true) ? baseLabelBand + 12 : baseLabelBand }
    /// 縦軸の文字を置く左の余白。金額と構成比で同じ幅にする。
    private var axisInset: CGFloat {
        if let columnLeading { return columnLeading }
        let axis = Format.yenAxis([axisRange.min, axisRange.max])
        return AxisText.width(axis.ticks.map { axis.label($0) } + ["100%"])
    }

    var body: some View {
        Canvas { context, size in
            let plotHeight = size.height - labelBand - topBand
            context.translateBy(x: 0, y: topBand)
            let plotWidth = size.width - axisInset
            // 100% 棒の縦軸は構成比。棒の上の合計の単位は金額の最大から決める。
            let amountAxis = Format.yenAxis(
                layout.isNormalized ? [layout.columnNets.max() ?? 0] : [layout.axisMin, layout.axisMax])
            func x(_ value: Double) -> CGFloat { axisInset + CGFloat(value) * plotWidth }
            func w(_ value: Double) -> CGFloat { CGFloat(value) * plotWidth }
            func y(_ value: Double) -> CGFloat { CGFloat(value) * plotHeight }

            // 目盛り線（他のグラフと同じ破線・色）と縦軸の文字（共通の単位を各目盛りに付ける）。
            if layout.axisMax - layout.axisMin > 0 {
                let ticks = layout.isNormalized
                    ? NiceTicks.make(lower: layout.axisMin, upper: layout.axisMax) : amountAxis.ticks
                for rawTick in ticks {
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
                        : amountAxis.label(tick)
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

            for (columnIndex, column) in layout.bars.enumerated() {
                let dimmed = selected != nil && selected != columnIndex
                for bar in column {
                    let rect = CGRect(x: x(bar.x), y: y(bar.y), width: w(bar.width), height: y(bar.height))
                    context.fill(
                        Path(rect), with: .color(BreakdownPalette.color(bar.colorIndex).opacity(dimmed ? 0.4 : 1)))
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
                let isSelected = selected == index
                context.draw(
                    context.resolve(
                        Text(layout.columnLabels[index])
                            .font(isSelected ? .caption2.bold() : .caption2)
                            .foregroundStyle(isSelected ? Theme.text : Theme.textMuted)),
                    at: CGPoint(x: x(center), y: plotHeight + baseLabelBand / 2 + 2), anchor: .center)
                if index < layout.columnReorged.count, layout.columnReorged[index] {
                    let changed = index < layout.columnBasisChanged.count && layout.columnBasisChanged[index]
                    context.draw(
                        context.resolve(
                            Text(changed ? "分け方変更" : "再編").font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.textMuted.opacity(0.8))),
                        at: CGPoint(x: x(center), y: plotHeight + baseLabelBand + 6), anchor: .center)
                }
                // 棒の上の数字は区分の合計（マイナスの区分を差し引いた値）。折れ線の点と同じ値。
                let top = layout.bars[index].filter { $0.value > 0 }.map(\.y).min() ?? layout.zeroY
                let net = index < layout.columnNets.count ? layout.columnNets[index] : layout.columnTotals[index]
                let total = context.resolve(
                    Text(amountAxis.text(net)).font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.text))
                // 端の棒の数字は、枠の外で切れないよう内側へ寄せる。
                let half = total.measure(in: size).width / 2
                // 大画面で金額が隣と詰まる幅のときは、最新の年だけに出す（ほかの年は表にある）。
                let crowded =
                    columnLeading != nil && plotWidth / CGFloat(max(layout.columnCenters.count, 1)) < half * 2 + 10
                if !crowded || index == layout.columnCenters.count - 1 {
                    context.draw(
                        total, at: CGPoint(x: min(x(center), size.width - half), y: y(top) - 9), anchor: .center)
                }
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
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            guard let onSelect, let index = column(at: location.x) else { return }
            onSelect(index)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(selectedLabel.map { "\($0) を選択中" } ?? "")
        .accessibilityHint(onSelect == nil ? "" : "上下にスワイプで年度を選びます")
        .accessibilityAdjustableAction { direction in
            guard let onSelect, !layout.columnCenters.isEmpty else { return }
            let current = selected ?? layout.columnCenters.count - 1
            switch direction {
            case .increment: onSelect(min(current + 1, layout.columnCenters.count - 1))
            case .decrement: onSelect(max(current - 1, 0))
            @unknown default: break
            }
        }
    }

    private var selectedLabel: String? {
        guard let selected, layout.columnLabels.indices.contains(selected) else { return nil }
        return layout.columnLabels[selected]
    }

    /// タップした位置にいちばん近い年（列の番号）。縦軸の文字の上は年を選ばない。
    private func column(at locationX: CGFloat) -> Int? {
        let plotWidth = width - axisInset
        guard plotWidth > 0, locationX >= axisInset - 4, !layout.columnCenters.isEmpty else { return nil }
        let value = Double((locationX - axisInset) / plotWidth)
        return layout.columnCenters.enumerated().min { abs($0.element - value) < abs($1.element - value) }?.offset
    }
}
