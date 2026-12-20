import SwiftUI

/// 銘柄ページの「セグメント」「地域」カード。利益率の次に並べる。
/// セグメントは `/waterfall/segment`（外部売上の年次推移）と `/breakdown?axis=segment`（各年の利益）、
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
        model?.segment != nil || model?.businessBar != nil || model?.singleSegment == true
    }

    var body: some View {
        // 最新年度の事業別（横棒 1 本）。作れない会社は、年次推移のカードで補わず、その旨だけ出す。
        if let bar = model?.businessBar {
            BusinessBarCard(
                model: bar, salesBasis: model?.segment?.salesBasis, yearLabel: model?.businessBarYear)
        } else if model?.segment != nil {
            BusinessBarUnavailableCard(regionIsSegment: model?.regionIsSegment == true)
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
    /// 年（列のラベル）ごとのセグメント利益。キーは区分のキー。取れていない年は無い。
    var profitsByColumn: [String: [String: Double]] = [:]
    /// 最新期の `sales_basis`。`bank` は、売上高に代えて業務粗利益を載せた銀行。
    var salesBasis: String? = nil
}

struct RegionCardModel {
    var columns: [BreakdownColumnInput]
    var layout: BreakdownLayout
    var rows: [ShareSummaryRow]
    /// 最新年度の世界地図。地理タグで塗れないとき（解けない行・国内/海外だけなど）は nil（グラフだけ）。
    var map: RegionMapModel?
}

struct BreakdownModel {
    var segment: SegmentCardModel?
    /// 最新年度の事業別（横棒 1 本）。最新の有報の事業別の行から組む。
    var businessBar: BusinessBarModel?
    /// 事業別の年度（「26年2月期」）。最新の有報の期。
    var businessBarYear: String?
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
                    code: code,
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
                code: code,
                latestGeographyMissing: (await regionResult).missingReason,
                regionWaterfall: (await regionResult).response, update: update)
            return (await regionResult).missingReason
        }
        let layout = StackedLayout.make(columns: columns)
        // 過去の年の利益（棒をタップしたときの表）も、最新期と並べて取り始める。
        async let pastProfits = loadPastSegmentProfits(code: code, waterfall: waterfall, latestLabel: latest.label)
        func segmentModel(
            _ profitByKey: [String: Double], past: [String: [String: Double]] = [:]
        ) -> SegmentCardModel {
            var profits = past
            if !profitByKey.isEmpty { profits[latest.label] = profitByKey }
            return SegmentCardModel(
                columns: columns, layout: layout,
                rows: BreakdownSummary.segmentRows(columns: columns, layout: layout, profitByKey: profitByKey),
                profitsByColumn: profits,
                salesBasis: waterfall.years.first?.salesBasis)
        }

        // 最新年度の事業別（横棒 1 本）は、最新の有報の内訳の行から組む。最初の表示から出すため、ここで待つ。
        let detailResponse = await detail
        let detailRows = detailResponse?.breakdown?.rows ?? []
        let bar = BusinessBar.build(rows: detailRows)
        let barYear = waterfall.years.compactMap(\.fyEnd).max().map { Format.fyJapanese($0) }

        // 1 段目: 棒と、利益なしの表。
        await update(BreakdownModel(segment: segmentModel([:]), businessBar: bar, businessBarYear: barYear, region: nil))

        // 2 段目: 利益。セグメントがすべて地域の会社は、地域カードを出さない。
        var profitByKey: [String: Double] = [:]
        for row in detailRows {
            if let profit = row.profit?.value { profitByKey[row.segmentKey ?? row.label] = profit }
        }
        await update(BreakdownModel(segment: segmentModel(profitByKey), businessBar: bar, businessBarYear: barYear, region: nil))
        let segment = segmentModel(profitByKey, past: await pastProfits)
        await update(BreakdownModel(segment: segment, businessBar: bar, businessBarYear: barYear, region: nil))

        // 3 段目: 地域。
        // 事業名の区分が 1 つも無いときだけ（地域カードが同じ内容の繰り返しになる）。事業と地域が混ざる会社（日本ペイント）は出す。
        let segmentRows = detailRows.filter { $0.rowKind == "segment" }
        let geographic = !segmentRows.isEmpty
            && segmentRows.allSatisfy {
                $0.segmentBasis == "geographic" || BreakdownBuilder.isRegionalLabel($0.label)
            }
        var region: RegionCardModel?
        if geographic {
            // 報告セグメントが地域の会社は、報告セグメントの値で地域別を出す（事業別の欄は理由だけ残す）。
            region = regionModel(columns: columns)
        } else if (await regionResult).missingReason != nil {
            // 直近の有報が省略・未取得: 古い年の実データを最新のように見せない。
        } else {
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
        // 最新年度の世界地図（地理タグ込み）。取れない・塗れないときは地図なし（グラフだけ）。
        if region != nil {
            // 報告セグメントが地域の会社は、最新の内訳（segment 軸）の行がそのまま地図の行になる。
            async let geoRegions = try? APIClient.shared.geoRegions()
            let latestGeography: BreakdownResponse?
            if geographic {
                latestGeography = detailResponse
            } else {
                latestGeography = try? await APIClient.shared.breakdown(code: code, axis: "geography")
            }
            if let latest = latestGeography, let regions = await geoRegions {
                region?.map = RegionMapModel.make(response: latest, regions: regions)
            }
        }
        var final = BreakdownModel(segment: segment, businessBar: bar, businessBarYear: barYear, region: region)
        final.regionIsSegment = geographic
        await update(final)
        return (await regionResult).missingReason
    }

    /// 内訳 API が単一セグメントと返す理由。
    private static let singleSegmentReason = "single_segment_disclosed"

    /// 単一セグメントの会社: 「単一セグメント」のカードを出し、地域は取れれば続けて出す。
    private static func loadSingleSegment(
        code: String, latestGeographyMissing: String?, regionWaterfall: GeographyWaterfallResponse?,
        update: @MainActor (BreakdownModel) -> Void
    ) async {
        await update(BreakdownModel(segment: nil, region: nil, singleSegment: true))
        // 直近の有報の地域別が省略・未取得なら、古い年の地域カードは出さない。
        guard latestGeographyMissing == nil else { return }
        if let response = regionWaterfall,
            let region = regionModel(columns: BreakdownBuilder.geographyColumns(response) { Format.fy($0.fyEnd) })
        {
            await update(BreakdownModel(segment: nil, region: region, singleSegment: true))
            // 最新年度の世界地図。取れない・塗れないときは地図なし（グラフだけ）。
            async let geoRegions = try? APIClient.shared.geoRegions()
            let latest = try? await APIClient.shared.breakdown(code: code, axis: "geography")
            var mapped = region
            if let latest, let regions = await geoRegions {
                mapped.map = RegionMapModel.make(response: latest, regions: regions)
            }
            if mapped.map != nil {
                await update(BreakdownModel(segment: nil, region: mapped, singleSegment: true))
            }
        }
    }

    /// 最新期より前の年のセグメント利益を並列に取る。戻り値は列のラベル → 区分のキー → 利益。取れなかった年は無い。
    private static func loadPastSegmentProfits(
        code: String, waterfall: SegmentWaterfallResponse, latestLabel: String
    ) async -> [String: [String: Double]] {
        await withTaskGroup(of: (String, [String: Double]).self) { group in
            for year in waterfall.years {
                let label = Format.fy(year.fyEnd)
                guard label != latestLabel, let docId = year.docId else { continue }
                group.addTask {
                    let rows = (try? await APIClient.shared.breakdown(code: code, axis: "segment", docId: docId))?
                        .breakdown?.rows ?? []
                    var profits: [String: Double] = [:]
                    for row in rows {
                        if let profit = row.profit?.value { profits[row.segmentKey ?? row.label] = profit }
                    }
                    return (label, profits)
                }
            }
            var results: [String: [String: Double]] = [:]
            for await (label, profits) in group where !profits.isEmpty { results[label] = profits }
            return results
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

/// 収益構造カードの事業別。最新年度の外部売上を横棒 1 本で塗り分け、一覧に金額・構成比・前年値・前年比を出す。
private struct BusinessBarCard: View {
    var model: BusinessBarModel
    var salesBasis: String?
    var yearLabel: String?

    private var amountColumn: AmountColumn {
        AmountColumn(values: model.slices.flatMap { slice -> [Double] in
            if case .value(let prior) = slice.prior { return [slice.value, prior] }
            return [slice.value]
        })
    }

    var body: some View {
        let amounts = amountColumn
        AnalysisCard(title: "セグメント別売上高・利益率") {
            Text(yearLabel.map { "\($0)（最新年度）" } ?? "最新年度")
                .font(.subheadline)
                .foregroundStyle(Theme.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
            BusinessBarShape(slices: model.slices)
            BusinessColumnHeader(unit: amounts.unit)
            VStack(spacing: 12) {
                ForEach(model.slices) { slice in
                    BusinessSliceRow(slice: slice, amounts: amounts)
                }
            }
            AnalysisNote(text: "利益率は、区分の利益 ÷ 外部顧客への売上高です。")
            if salesBasis == "bank" {
                AnalysisNote(text: "銀行のため、一般企業の売上高に代えて業務粗利益を表示しています。")
            }
        }
    }
}

/// 一覧の列見出し（売上高・構成比）。
private struct BusinessColumnHeader: View {
    var unit: String

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 8)
            Text(unit.isEmpty ? "売上高" : "売上高（\(unit)）")
            Text("構成比").frame(width: 56, alignment: .trailing)
        }
        .font(.caption)
        .foregroundStyle(Theme.textMuted)
        .accessibilityHidden(true)
    }
}

/// 横棒 1 本。区分の構成比の長さで、色を塗り分ける。
private struct BusinessBarShape: View {
    var slices: [BusinessSlice]

    var body: some View {
        GeometryReader { proxy in
            let gap: CGFloat = 1
            let available = max(0, proxy.size.width - gap * CGFloat(max(0, slices.count - 1)))
            HStack(spacing: gap) {
                ForEach(slices) { slice in
                    Rectangle()
                        .fill(BreakdownPalette.color(slice.colorIndex))
                        .frame(width: available * slice.share)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .frame(height: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "セグメント別の外部売上の構成比。"
                + slices.map { "\($0.label) \(shareText($0.share))" }.joined(separator: "、"))
    }
}

/// 一覧の 1 行。上段は区分・金額・構成比、下段は前年値と前年比。
private struct BusinessSliceRow: View {
    var slice: BusinessSlice
    var amounts: AmountColumn

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(BreakdownPalette.color(slice.colorIndex))
                    .frame(width: 10, height: 10)
                Text(slice.label)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Text(amounts.text(slice.value))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Theme.text)
                Text(shareText(slice.share))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
                    .frame(width: 56, alignment: .trailing)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                priorLine
                Spacer(minLength: 8)
                if let margin = slice.margin {
                    Text("利益率 \(Format.percent(margin * 100))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(margin < 0 ? Theme.negative : Theme.textMuted)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var priorLine: some View {
        switch slice.prior {
        case .value(let prior):
            HStack(spacing: 8) {
                Text("前年 \(amounts.text(prior))")
                    .foregroundStyle(Theme.textMuted)
                if let yoy = slice.yoy {
                    Text(BreakdownFormat.signedPercent(yoy))
                        .foregroundStyle(BreakdownFormat.signColor(yoy))
                }
            }
            .font(.footnote.monospacedDigit())
            .padding(.leading, 18)
        case .newSegment:
            Text("前年なし")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
                .padding(.leading, 18)
        case .unavailable:
            EmptyView()
        }
    }
}

/// 最新年度の事業別が組めない会社（内訳が取れない・区分の外部売上が足りない・報告セグメントが地域）。
private struct BusinessBarUnavailableCard: View {
    var regionIsSegment: Bool

    var body: some View {
        AnalysisCard(title: "セグメント別売上高") {
            AnalysisNote(
                text: regionIsSegment
                    ? "報告セグメントが地域別のため、事業別の内訳はありません。"
                    : "最新の有価証券報告書から事業別の内訳を表示できません。")
        }
    }
}

/// 単一セグメントの会社。報告セグメントが 1 つ（または省略）なので、内訳のグラフは出さない。
private struct SingleSegmentCard: View {
    var body: some View {
        AnalysisCard(title: "セグメント別売上高") {
            Text("単一セグメント")
                .font(.headline)
                .foregroundStyle(Theme.text)
            AnalysisNote(text: "報告セグメントは1つです。")
        }
    }
}

/// 地域ごとの情報を有報が省略している会社。理由は有報の記載（内訳 API の reason）に沿う。
private struct RegionOmittedCard: View {
    var reason: String

    private var note: String {
        switch reason {
        case "unavailable":
            return "まだ取り込んでいません。"
        case "same_as_segment":
            return "セグメント別売上高と同じです。"
        case "domestic_dominant_90pct":
            return "国内売上が9割超のため、地域別の内訳は開示されていません。"
        case "region_not_disclosed":
            return "地域別の集計が難しいため開示なし。"
        case "no_country_over_10pct":
            return "売上の1割を超える国がないため開示なし。"
        default:
            return "海外売上がないため開示なし。"
        }
    }

    private var headline: String {
        switch reason {
        case "unavailable": return "未取得"
        case "same_as_segment": return "セグメント情報に同じ"
        default: return "地域別の開示はありません"
        }
    }

    /// 日本だけの会社は、地図を出さず日本の割合を横棒で示す（グラフだけ。切り替えボタンは出さない）。
    private var domestic: DomesticShare? {
        switch reason {
        case "domestic_dominant_90pct": return .over90
        case "no_overseas_sales": return .all
        default: return nil
        }
    }

    var body: some View {
        AnalysisCard(title: "地域別売上高") {
            if let domestic {
                DomesticShareBar(share: domestic)
                AnalysisNote(text: note)
            } else {
                Text(headline)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                AnalysisNote(text: note)
            }
        }
    }
}

/// 日本の割合の開示のしかた。9 割超は「90%+」と「<10%」（斜線）、全部が国内は「100%」。
private enum DomesticShare {
    case over90
    case all

    var domesticText: String { self == .over90 ? "90%+" : "100%" }
    var overseasText: String? { self == .over90 ? "<10%" : nil }
    var domesticShare: Double { self == .over90 ? 0.9 : 1 }
}

private struct DomesticShareBar: View {
    var share: DomesticShare

    var body: some View {
        let color = BreakdownPalette.color(0)
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                let split = proxy.size.width * share.domesticShare
                ZStack(alignment: .leading) {
                    Rectangle().fill(color).frame(width: split)
                    if share.overseasText != nil {
                        Canvas { context, size in
                            let rect = CGRect(x: split, y: 0, width: size.width - split, height: size.height)
                            var clipped = context
                            clipped.clip(to: Path(rect))
                            var path = Path()
                            var x = rect.minX - rect.height
                            while x < rect.maxX {
                                path.move(to: CGPoint(x: x, y: rect.maxY))
                                path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                                x += 5
                            }
                            clipped.stroke(path, with: .color(Theme.textMuted), lineWidth: 1.5)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: 28)
            HStack(spacing: 16) {
                legend(color: color, name: "日本", value: share.domesticText, hatched: false)
                if let overseas = share.overseasText {
                    legend(color: Theme.textMuted, name: "海外", value: overseas, hatched: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "地域別売上の構成。日本 \(share.domesticText)"
                + (share.overseasText.map { "、海外 \($0)" } ?? ""))
    }

    private func legend(color: Color, name: String, value: String, hatched: Bool) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(hatched ? color.opacity(0.35) : color)
                .frame(width: 10, height: 10)
            Text("\(name) \(value)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.text)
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
    /// 棒をタップして選んだ年（列の番号）。nil は最新期。
    @State private var selected: Int?

    /// マイナスの区分がある会社は合計が定まらないので、100% 棒には切り替えない。
    private var canNormalize: Bool { !model.layout.hasNegative }
    private var layout: BreakdownLayout {
        mode == .share && canNormalize
            ? StackedLayout.make(columns: model.columns, normalized: true) : model.layout
    }

    private var selectedIndex: Int {
        let last = model.columns.count - 1
        guard let selected, model.columns.indices.contains(selected) else { return last }
        return selected
    }

    var body: some View {
        AnalysisCard(
            title: "セグメント別売上高",
            accessory: canNormalize ? AnyView(BarModePicker(mode: $mode)) : nil
        ) {
            StackedBarChart(
                layout: layout, accessibilityText: "セグメント別の外部売上の年次推移",
                selected: selectedIndex, onSelect: { selected = $0 })
            YearTables(count: model.columns.count, selected: selectedIndex) { index in
                SegmentYearTable(model: model, index: index)
            }
            if model.salesBasis == "bank" {
                AnalysisNote(text: "銀行のため、一般企業の売上高に代えて業務粗利益を表示しています。")
            }
            if model.layout.hasNegative {
                AnalysisNote(text: "マイナスの区分は0から下向きに積んでいます。")
            }
        }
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

/// セグメントの 1 年分の表（区分・売上高・構成比・利益と合計）。
private struct SegmentYearTable: View {
    var model: SegmentCardModel
    var index: Int

    private let salesWidth: CGFloat = 76
    private let shareWidth: CGFloat = 50
    private let profitWidth: CGFloat = 76

    private var rows: [BreakdownColumnRow] {
        BreakdownSummary.columnRows(columns: model.columns, layout: model.layout, index: index)
    }

    private var label: String {
        model.columns.indices.contains(index) ? model.columns[index].label : ""
    }

    private var profits: [String: Double] { model.profitsByColumn[label] ?? [:] }

    /// 銀行はセグメント別に業務粗利益を開示するので、表の見出しもそれに合わせる。
    private var salesTitle: String { model.salesBasis == "bank" ? "業務粗利益" : "売上高" }

    private var salesColumn: AmountColumn {
        AmountColumn(values: model.columns.flatMap { $0.items.map(\.value) })
    }

    private var profitsColumn: AmountColumn {
        AmountColumn(values: model.profitsByColumn.values.flatMap { $0.values })
    }

    var body: some View {
        let sales = salesColumn
        let profitColumn = profitsColumn
        let total = rows.reduce(0) { $0 + $1.value }
        let shown = rows.compactMap { profits[$0.key] }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 8) {
                Text(label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(tableHeader(salesTitle, unit: sales.unit))
                    .frame(width: salesWidth, alignment: .trailing)
                Text("構成比").frame(width: shareWidth, alignment: .trailing)
                Text(tableHeader("利益", unit: profitColumn.unit))
                    .frame(width: profitWidth, alignment: .trailing)
            }
            // 見出しは縮めず同じ大きさにそろえる。単位は名前の下の行に置く。
            .font(.caption)
            .foregroundStyle(Theme.textMuted)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SeriesLabel(label: row.label, colorIndex: row.colorIndex, mark: row.mark)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.mark == .noSales ? "売上なし" : sales.text(row.value))
                        .foregroundStyle(row.mark == .noSales ? Theme.textMuted : BreakdownFormat.signColor(row.value, neutralPositive: true))
                        .frame(width: salesWidth, alignment: .trailing)
                    Text(shareText(row.share))
                        .frame(width: shareWidth, alignment: .trailing)
                    Text(profitColumn.text(profits[row.key]))
                        .foregroundStyle(BreakdownFormat.signColor(profits[row.key], neutralPositive: true))
                        .frame(width: profitWidth, alignment: .trailing)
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
                Text(shown.isEmpty ? "—" : profitColumn.text(shown.reduce(0, +)))
                    .foregroundStyle(BreakdownFormat.signColor(shown.isEmpty ? nil : shown.reduce(0, +), neutralPositive: true))
                    .frame(width: profitWidth, alignment: .trailing)
            }
            .font(.footnote.monospacedDigit().bold())
            .lineLimit(1)
        }
    }
}

private struct RegionCard: View {
    var model: RegionCardModel
    @State private var mode: BarMode = .amount
    /// 棒をタップして選んだ年（列の番号）。nil は最新期。
    @State private var selected: Int?
    /// 地図があるときは地図から始める（切り替えでグラフ＝年次推移）。
    @State private var showMap = true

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
        AnalysisCard(title: "地域別売上高", accessory: accessory) {
            if showMap, let map = model.map {
                RegionMapPanel(model: map)
            } else {
                StackedBarChart(
                    layout: layout, accessibilityText: "地域別売上の年次推移",
                    selected: selectedIndex, onSelect: { selected = $0 })
                YearTables(count: model.columns.count, selected: selectedIndex) { index in
                    RegionYearTable(model: model, index: index)
                }
                if model.columns.contains(where: \.isMissingYear) {
                    MissingYearLegend()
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
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.textMuted.opacity(0.55))
                .frame(width: 10, height: 10)
            Text("内訳なし（連結売上高）")
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 地域の 1 年分の表（地域・売上高・構成比と合計）。
private struct RegionYearTable: View {
    var model: RegionCardModel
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
                Text(tableHeader("売上高", unit: sales.unit))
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
    /// 選んでいる年（列の番号）。ほかの年の棒は薄くする。
    var selected: Int? = nil
    /// 棒（年）をタップしたとき。
    var onSelect: ((Int) -> Void)? = nil
    @State private var width: CGFloat = 0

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
