import SwiftUI

/// ストーリーで開く会社の並び。最近の有報のレール・リスト・検索のどこから開いたかで中身が変わる。
struct StorySession: Identifiable, Equatable {
    /// ストーリーを開いたアイコンの場所。閉じるときは、ここのアイコンへ縮んで戻る。
    enum Source: Equatable {
        case rail
        case list
        case other
    }

    var id = UUID()
    var companies: [CompanyRef]
    var index: Int
    var source: Source = .other
    /// 別の会社へは左右のスワイプでだけ移る（検索候補から開いたとき）。タップと自動送りはその会社の中に留まる。
    var swipeOnlyBetweenCompanies = false
}

/// ホームのアイコンの画面上の位置（グローバル座標）。スクロールのたびに書き換わるので、観測しない入れ物に置く。
final class StoryIconFrames {
    private var frames: [String: CGRect] = [:]

    func set(_ frame: CGRect, source: StorySession.Source, code: String) {
        frames["\(source)|\(code)"] = frame
    }

    func remove(source: StorySession.Source, code: String) {
        frames["\(source)|\(code)"] = nil
    }

    func frame(source: StorySession.Source, code: String) -> CGRect? {
        frames["\(source)|\(code)"]
    }
}

/// ストーリーのカード（9 枚）。並びは銘柄ページの縦の並びと同じ。
enum StoryCardKind: Int, CaseIterable, Identifiable {
    case performance
    case businessProfit
    case segment
    case region
    case efficiency
    case health
    case productivity

    var id: Int { rawValue }

    var title: String { title(salesName: "売上高") }

    /// `salesName` は売上高の呼び名（銀行は「経常収益」）。
    func title(salesName: String) -> String {
        switch self {
        case .performance: "\(salesName)・純利益"
        case .segment: "セグメント別売上高"
        case .region: "地域別\(salesName)"
        case .businessProfit: "利益率"
        case .efficiency: "資本効率とEPS"
        case .health: "財務の健全性"
        case .productivity: "従業員数"
        }
    }

    /// カードの上に会社の Overview を出すか。資本効率から後ろのカードでは出さない。
    var showsOverview: Bool {
        rawValue < StoryCardKind.efficiency.rawValue
    }

    /// 数値の表を付けるカード（財務のカード）。表は上へのスワイプで出す。
    var hasNumberTable: Bool {
        switch self {
        case .segment, .region: false
        default: true
        }
    }
}

/// 子のグラフが横にスライドしている間（事業利益の増減要因）は `true`。
/// ストーリーはこの間、左右のスワイプで会社を送らない（グラフのスライドと取り合うため）。
struct ChartScrollsHorizontallyKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// 子の世界地図を拡大している間は `true`。ストーリーはこの間、地図のドラッグでカードを動かさない
/// （左右の会社送り・下への閉じ・ページのスクロールをしない）。
struct StoryMapZoomedKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// 子のカードが、ストーリーのカードの自動送りを止めてほしい間は `true`（説明のシートを開いている間など）。
/// 送るとカードが入れ替わり、開いているシートも閉じてしまうため。
struct StoryHoldsAutoAdvanceKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// 有報の既読。開いた会社の、フィードに載っている有報（docId）を既読にする。
/// 新しい有報・半期報告書が出れば docId が変わるので、同じ会社でもまた未読になる。
@MainActor
@Observable
final class StoryReadState {
    private(set) var readDocIds: Set<String>
    /// 保存の順（古い順）。上限を超えたら古いものから捨てる。
    @ObservationIgnored private var order: [String]
    @ObservationIgnored private let defaults: UserDefaults

    private static let key = "blt.story.read"
    private static let limit = 1_000

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: Self.key) ?? []
        order = stored
        readDocIds = Set(stored)
    }

    /// その会社の未読の書類の種類（複数あれば新しいほう）。未読が無い・フィードに無い会社は `nil`。
    func unreadKind(code: String, in items: [FeedRSS.Item]) -> FeedRSS.ReportKind? {
        FeedRSS.unreadKind(code: code, in: items, readDocIds: readDocIds)
    }

    /// その会社のフィード上の有報をすべて既読にする。
    func markRead(code: String, in items: [FeedRSS.Item]) {
        let docIds = items.filter { $0.code == code }.map(\.docId).filter { !readDocIds.contains($0) }
        guard !docIds.isEmpty else { return }
        readDocIds.formUnion(docIds)
        order.append(contentsOf: docIds)
        if order.count > Self.limit {
            let dropped = order.prefix(order.count - Self.limit)
            readDocIds.subtract(dropped)
            order.removeFirst(order.count - Self.limit)
        }
        defaults.set(order, forKey: Self.key)
    }
}

enum StoryRail {
    /// 1 社 1 つ（いちばん新しい書類）にして、未読を前・既読を後ろに並べる。それぞれの中はフィードの順（新しい順）。
    @MainActor
    static func order(items: [FeedRSS.Item], read: StoryReadState) -> [String] {
        let latest = latestPerCompany(items)
        let unread = latest.filter { read.unreadKind(code: $0.code, in: items) != nil }
        let done = latest.filter { read.unreadKind(code: $0.code, in: items) == nil }
        return (unread + done).map(\.code)
    }

    static func latestPerCompany(_ items: [FeedRSS.Item]) -> [FeedRSS.Item] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.code).inserted }
    }

    /// `2026-12-10 15:30` → `12/10`。
    static func shortDate(_ submittedAt: String) -> String {
        let date = submittedAt.prefix(10).split(separator: "-")
        guard date.count == 3, let month = Int(date[1]), let day = Int(date[2]) else { return "" }
        return "\(month)/\(day)"
    }
}

/// ストーリーで開いた会社のデータ。財務（Waterfall）・内訳・Overview を会社ごとに 1 度だけ取りにいく。
/// 次の会社の分も先に取り始め、送ったときに読み込み中を見せないようにする。
@MainActor
@Observable
final class StoryCompanyData {
    let code: String
    private(set) var response: FinancialsResponse?
    private(set) var errorMessage: String?
    private(set) var breakdown: BreakdownModel?
    /// 内訳を最後まで読み終えたか。終えて中身が無いと分かったセグメント・地域のカードは飛ばす。
    private(set) var breakdownFinished = false
    private(set) var overview: String?
    @ObservationIgnored private var started = false

    init(code: String) {
        self.code = code
    }

    var sector: String { response?.sector ?? "" }

    /// この会社で見せるカード。セグメント・地域と、売上高・利益率・従業員数は、読み終えて中身が無いときだけ外す。
    var availableCards: [StoryCardKind] {
        StoryCardKind.allCases.filter { kind in
            switch kind {
            case .segment:
                false
            case .region:
                !breakdownFinished || RegionSection.hasContent(breakdown)
            case .performance, .businessProfit, .productivity:
                hasFinancialContent(kind)
            default:
                true
            }
        }
    }

    /// 財務を読み終えるまでは出す（読み込み中・失敗の表示を載せるため）。
    private func hasFinancialContent(_ kind: StoryCardKind) -> Bool {
        guard let response else { return true }
        let years = Format.chronological(response.years)
        let currency = response.currency ?? Format.latestYear(response.years)?.currency
        switch kind {
        case .performance:
            let shown = PerformanceSection.shownYears(response.years, latestH1: response.latestH1, currency: currency)
            return PerformanceSection(years: shown, currency: currency).hasContent
        case .businessProfit:
            return BusinessProfitSection(years: years, currency: currency).hasContent
        case .productivity:
            return ProductivitySection(years: years, currency: currency).hasContent
        default:
            return true
        }
    }

    func start() {
        guard !started else { return }
        started = true
        Task { await loadFinancials() }
        Task { await loadBreakdown() }
        Task { await loadOverview() }
    }

    private func loadFinancials() async {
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
            errorMessage = message.isEmpty ? "財務データがまだありません" : message
        } catch {
            if response == nil {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 内訳の取得に失敗したときの「再試行」。読み込み中のカードに戻して取り直す。
    func retryBreakdown() {
        breakdown = nil
        breakdownFinished = false
        Task {
            await APIClient.shared.invalidateCompanyCache(code: code)
            await loadBreakdown()
        }
    }

    /// 端末のキャッシュに頼らず取り直す（大画面の引っ張って更新）。
    func refresh() async {
        await APIClient.shared.invalidateCompanyCache(code: code)
        await loadFinancials()
        await loadBreakdown()
    }

    private func loadBreakdown() async {
        await BreakdownModel.load(code: code) { [weak self] model in
            self?.breakdown = model
        }
        breakdownFinished = true
    }

    private func loadOverview() async {
        func clean(_ text: String) -> String? {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        if let cached = await APIClient.shared.cachedOverview(code: code) {
            overview = clean(cached.overview)
        }
        if let loaded = try? await APIClient.shared.overview(code: code) {
            overview = clean(loaded.overview)
        }
    }
}

/// 会社ごとのデータの置き場。描画中に作っても再描画を起こさないよう、辞書そのものは観測しない。
@MainActor
final class StoryDataCache {
    private var items: [String: StoryCompanyData] = [:]

    func data(for code: String) -> StoryCompanyData {
        if let existing = items[code] { return existing }
        let created = StoryCompanyData(code: code)
        items[code] = created
        return created
    }
}

/// ホームに出た会社の、ストーリーの最初のカード（財務と Overview）を開く前に読み込んでおく。
/// 読み込んだ結果は API の応答キャッシュに入り、開いたときは `StoryCompanyData` がそこからすぐに出す。
@MainActor
final class StoryPrefetcher {
    static let shared = StoryPrefetcher()

    private var requested: Set<String> = []

    func prefetch(code: String) {
        guard !code.isEmpty, requested.insert(code).inserted else { return }
        APIClient.$isAhead.withValue(true) {
            Task(priority: .utility) { _ = try? await APIClient.shared.waterfall(code: code) }
            Task(priority: .utility) { _ = try? await APIClient.shared.overview(code: code) }
        }
    }
}

// MARK: - 丸いアイコン

/// 丸い会社アイコン。ロゴがあれば白地にロゴ、無ければ水色の丸に社名の頭文字。
struct StoryCompanyIcon: View {
    var company: CompanyRef
    var size: CGFloat
    /// 先に読み込んであるロゴ。新しく描くアイコン（開閉で移るアイコン）が、読み込みを待つ間に空の丸にならないようにする。
    var preloaded: CompanyIcon? = nil

    @State private var icon: CompanyIcon?
    @State private var finished = false

    static let fallbackFill = Color(red: 0.56, green: 0.82, blue: 0.97)
    static let fallbackInk = Color(red: 0.04, green: 0.16, blue: 0.29)

    var body: some View {
        ZStack {
            if let icon = icon ?? preloaded {
                Color.white
                Image(uiImage: icon.image)
                    .resizable()
                    .scaledToFit()
                    // 丸に収める。端まで色がある画像は丸で切り抜くだけにする。
                    .padding(icon.fillsFrame ? 0 : size * 0.16)
            } else if finished {
                Self.fallbackFill
                Text(initial)
                    .font(.system(size: size * 0.42, weight: .heavy))
                    .foregroundStyle(Self.fallbackInk)
                    .minimumScaleFactor(0.5)
            } else {
                Theme.elevated
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: "\(company.code)|\(company.iconURL ?? "")") {
            icon = await CompanyIconLoader.shared.icon(code: company.code, preferredURL: company.iconURL)
            finished = true
        }
    }

    private var initial: String {
        String(Format.displayName(company.name, fallback: company.code).prefix(1))
    }
}

/// 丸いアイコンを縁で囲う。未読は有報が青、半期報告書が緑のグラデーションで下に NEW のバッジ、既読はグレー。
struct StoryRingIcon: View {
    var company: CompanyRef
    /// 未読の書類の種類。既読は `nil`。
    var unreadKind: FeedRSS.ReportKind?
    /// 縁を含めた外径。
    var size: CGFloat
    /// 中のアイコンを隠す（ストーリーの開閉で、アイコンが縁から抜け出して動いている間）。
    var iconHidden = false

    private static let annualGradient = gradient([
        Color(red: 0.12, green: 0.37, blue: 0.88),
        Color(red: 0.24, green: 0.61, blue: 0.94),
        Color(red: 0.56, green: 0.88, blue: 1.0),
    ])

    /// 明るい側は黄緑に寄せて、青の縁の水色と離す。
    private static let halfGradient = gradient([
        Color(red: 0.04, green: 0.52, blue: 0.27),
        Color(red: 0.25, green: 0.75, blue: 0.34),
        Color(red: 0.74, green: 0.95, blue: 0.42),
    ])

    private static func gradient(_ colors: [Color]) -> LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var ringStyle: AnyShapeStyle {
        switch unreadKind {
        case .annual: AnyShapeStyle(Self.annualGradient)
        case .half: AnyShapeStyle(Self.halfGradient)
        case nil: AnyShapeStyle(Theme.idleTab)
        }
    }

    var body: some View {
        StoryCompanyIcon(company: company, size: size - 12)
            .opacity(iconHidden ? 0 : 1)
            .padding(3)
            .background(Theme.shell, in: Circle())
            .padding(3)
            .background(ringStyle, in: Circle())
            .overlay(alignment: .bottom) { newBadge }
    }

    /// 未読の目印。縁の下端にまたがせて中のロゴに掛けない。読み上げはタイルのラベルが伝える。
    @ViewBuilder
    private var newBadge: some View {
        if let unreadKind {
            Text("NEW")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(height: 10)
                .background(unreadKind == .annual ? Self.annualBadge : Self.halfBadge, in: Capsule())
                .padding(2)
                .background(Theme.shell, in: Capsule())
                .fixedSize()
                .alignmentGuide(.bottom) { $0[VerticalAlignment.center] }
                .accessibilityHidden(true)
        }
    }

    /// 白い文字が読めるよう、縁のグラデーションの濃い側の色にする。
    private static let annualBadge = Color(red: 0.12, green: 0.37, blue: 0.88)
    private static let halfBadge = Color(red: 0.04, green: 0.52, blue: 0.27)
}

/// ホームのレール・リストの 1 社。縁つきのアイコン、社名、その下の小さな 1 行（提出日や銘柄コード）。
struct StoryAvatarTile: View {
    var company: CompanyRef
    var unreadKind: FeedRSS.ReportKind?
    var caption: String
    var size: CGFloat = 72
    /// 丸いアイコンの画面上の位置を知らせる。ストーリーを開閉するときのアイコンの出入り口に使う。
    var onIconFrame: ((CGRect?) -> Void)?
    /// 縁の中のアイコンを隠す（そのアイコンがストーリーの見出しへ移っている間）。
    var iconHidden = false

    var body: some View {
        // 縁の下に出る NEW のバッジが社名に掛からない間隔。既読でも同じにして行をそろえる。
        VStack(spacing: 10) {
            StoryRingIcon(company: company, unreadKind: unreadKind, size: size, iconHidden: iconHidden)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    onIconFrame?(frame)
                }
                .onDisappear { onIconFrame?(nil) }
            Text(Format.displayName(company.name, fallback: company.code))
                .font(.caption)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(caption)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
                // 「有報 12/25」が幅 76pt のレールで切れないよう、文字の拡大は xxxLarge までにして縮める。
                .minimumScaleFactor(0.7)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}
