import SwiftData
import SwiftUI

/// 会社のストーリー。上に Overview を常に出し、下に分析カードを 1 枚ずつ出す。
/// 左 1/3 をタップで前のカード、それ以外をタップで次のカード（自動送りはしない）。
/// 最後のカードの次は次の会社。左右のスワイプで会社ごと送り、下へのスワイプで閉じる。
/// 株主構成の事業会社をタップするとその会社を開き、戻る（‹・右への大きなスライド・最後のカードで右をタップ）で元の会社の株主構成へ戻る。
struct StoryViewer: View {
    var feedItems: [FeedRSS.Item]
    var read: StoryReadState
    /// 表示中の会社が変わったとき（大画面へ切り替えたときに引き継ぐ）。
    var onCurrentChange: (CompanyRef) -> Void
    var onClose: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \WatchedCompany.sortOrder) private var watched: [WatchedCompany]
    /// 操作の説明を出したか。最初の 1 回だけ出す。
    @AppStorage("blt.story.coached") private var coached = false

    @State private var frame: StoryFrame
    /// 株主構成から別の会社を開いたときの、元の会社の位置。
    @State private var stack: [StoryFrame] = []
    @State private var cache = StoryDataCache()
    @State private var dragOffset: CGSize = .zero
    @State private var width: CGFloat = 0
    /// カードのスクロールが先頭か。先頭のときだけ、下へのスワイプで閉じる。
    @State private var scrollAtTop = true
    /// 収益構造の要因分解が横にスライドしている間は、左右のスワイプで会社を送らない。
    @State private var chartScrolls = false
    /// 会社を送るときに、次の画面が入ってくる向き。
    @State private var direction: Edge = .trailing
    @State private var watchToast: WatchToast?

    struct StoryFrame: Equatable {
        var companies: [CompanyRef]
        var index: Int
        var card: StoryCardKind
    }

    init(
        session: StorySession,
        feedItems: [FeedRSS.Item],
        read: StoryReadState,
        onCurrentChange: @escaping (CompanyRef) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.feedItems = feedItems
        self.read = read
        self.onCurrentChange = onCurrentChange
        self.onClose = onClose
        let index = min(max(session.index, 0), max(session.companies.count - 1, 0))
        _frame = State(initialValue: StoryFrame(companies: session.companies, index: index, card: .performance))
    }

    var body: some View {
        let company = currentCompany
        let data = cache.data(for: company.code)
        let cards = data.availableCards
        let card = effectiveCard(in: cards)
        VStack(spacing: 0) {
            progressBars(cards: cards, current: card)
            header(company: company, data: data)
            page(company: company, data: data, card: card)
                .id(company.code)
                .transition(reduceMotion ? .opacity : .push(from: direction))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.shell.ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            tap(at: location)
        }
        .simultaneousGesture(dragGesture)
        .overlay(alignment: .top) { toast }
        .overlay { coach }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .scaleEffect(1 - min(max(dragOffset.height, 0), 400) / 2000)
        .offset(dragOffset)
        .opacity(1 - Double(min(max(dragOffset.height, 0), 400)) / 800)
        .environment(\.openCompany, { company in openNested(company) })
        .task(id: company.code) {
            cache.data(for: company.code).start()
            if frame.index + 1 < frame.companies.count {
                cache.data(for: frame.companies[frame.index + 1].code).start()
            }
            read.markRead(code: company.code, in: feedItems)
            scrollAtTop = true
            onCurrentChange(company)
        }
        .task(id: "\(company.code)|\(data.sector)") {
            let shown = displayCompany(company, data: data)
            backfillWatchedSector(shown)
            CompanyHistory.record(shown)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "次のカード") { next() }
        .accessibilityAction(named: "前のカード") { previous() }
        .accessibilityAction(named: "次の会社") { nextCompany() }
        .accessibilityAction(named: "前の会社") { previousCompany() }
        .accessibilityAction(.escape) { closeOrReturn() }
    }

    // MARK: - 表示

    private var currentCompany: CompanyRef {
        let companies = frame.companies
        guard !companies.isEmpty else { return CompanyRef(code: "", name: "", sector: "") }
        return companies[min(max(frame.index, 0), companies.count - 1)]
    }

    /// 今のカード。読み込み後に外れたカード（セグメント・地域が無い会社）にいたら、その次のカードにする。
    private func effectiveCard(in cards: [StoryCardKind]) -> StoryCardKind {
        if cards.contains(frame.card) { return frame.card }
        return cards.first { $0.rawValue > frame.card.rawValue } ?? cards.last ?? .performance
    }

    private func displayCompany(_ company: CompanyRef, data: StoryCompanyData) -> CompanyRef {
        CompanyRef(
            code: company.code,
            name: company.name,
            sector: company.sector.isEmpty ? data.sector : company.sector,
            iconURL: company.iconURL
        )
    }

    private func progressBars(cards: [StoryCardKind], current: StoryCardKind) -> some View {
        let position = cards.firstIndex(of: current) ?? 0
        return HStack(spacing: 3) {
            ForEach(Array(cards.enumerated()), id: \.element) { offset, _ in
                Capsule()
                    .fill(offset <= position ? Theme.text : Color.white.opacity(0.25))
                    .frame(height: 3)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .animation(.snappy(duration: 0.2), value: position)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(current.title)、\(cards.count)枚中\(position + 1)枚目")
    }

    private func header(company: CompanyRef, data: StoryCompanyData) -> some View {
        let shown = displayCompany(company, data: data)
        let watchedNow = isWatched(company.code)
        return HStack(spacing: 10) {
            StoryCompanyIcon(company: shown, size: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.displayName(shown.name, fallback: shown.code))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(subtitle(for: shown))
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button {
                toggleWatch(shown)
            } label: {
                Image(systemName: watchedNow ? "bookmark.fill" : "bookmark")
                    .font(.title3)
                    .foregroundStyle(watchedNow ? Theme.accent : Theme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(watchedNow ? "リストから削除" : "リストに追加")
            Button {
                closeOrReturn()
            } label: {
                Image(systemName: stack.isEmpty ? "xmark" : "chevron.left")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(returnTarget.map { "\(Format.displayName($0.name, fallback: $0.code))に戻る" } ?? "閉じる")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func subtitle(for company: CompanyRef) -> String {
        var parts = [company.code]
        if !company.sector.isEmpty { parts.append(company.sector) }
        if let item = feedItems.first(where: { $0.code == company.code }) {
            let date = StoryRail.shortDate(item.submittedAt)
            if !date.isEmpty { parts.append("有報 \(date)提出") }
        }
        return parts.joined(separator: " · ")
    }

    private func page(company: CompanyRef, data: StoryCompanyData, card: StoryCardKind) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let overview = data.overview {
                CompanyInlineHeader(overview: overview)
                    .padding(.horizontal, 12)
                    // 文字の部品にタップを取られないよう、タップは外側（左右の送り）へ渡す。
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(overview)
            }
            ScrollView {
                StoryCardContent(kind: card, company: company, data: data)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .id(card)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top <= 1
            } action: { _, atTop in
                scrollAtTop = atTop
            }
            .frame(maxHeight: .infinity)
            Text(hint(card: card, cards: data.availableCards))
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 18)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
        .padding(.top, 4)
        .backgroundPreferenceValue(ChartScrollsHorizontallyKey.self) { scrolls in
            Color.clear
                .onChange(of: scrolls, initial: true) { _, value in chartScrolls = value }
        }
    }

    /// カードの下の小さな案内。最後のカードでは、右をタップしたときの行き先を出す。
    private func hint(card: StoryCardKind, cards: [StoryCardKind]) -> String {
        let isLast = card == cards.last
        let back = returnTarget.map { Format.displayName($0.name, fallback: $0.code) }
        guard isLast else {
            return back.map { "右へスライドで\($0)に戻る" } ?? ""
        }
        if frame.index + 1 < frame.companies.count {
            let next = frame.companies[frame.index + 1]
            return "右をタップで次の会社（\(Format.displayName(next.name, fallback: next.code))）へ"
        }
        if let back { return "右をタップで\(back)に戻る" }
        return "右をタップで閉じる"
    }

    /// 株主構成から別の会社を開いているときの、戻り先の会社。
    private var returnTarget: CompanyRef? {
        guard let last = stack.last, last.companies.indices.contains(last.index) else { return nil }
        return last.companies[last.index]
    }

    @ViewBuilder
    private var toast: some View {
        if let watchToast {
            WatchToastView(toast: watchToast)
                .padding(.horizontal, Theme.cardContentInset)
                .padding(.top, 56)
                .transition(.move(edge: .top).combined(with: .opacity))
                .id(watchToast.id)
                .allowsHitTesting(false)
                .task {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { self.watchToast = nil }
                }
        }
    }

    @ViewBuilder
    private var coach: some View {
        if !coached {
            ZStack {
                Color.black.opacity(0.72)
                    .ignoresSafeArea()
                    // 説明の外をタップしても、後ろのカードを送らない。
                    .contentShape(Rectangle())
                    .onTapGesture {}
                VStack(alignment: .leading, spacing: 10) {
                    Text("ストーリーの操作")
                        .font(.headline)
                    Text("右側をタップで次のカード、左側をタップで前のカードへ。最後のカードで右をタップすると次の会社へ進みます。")
                    Text("左右にスワイプすると会社ごと送り、下にスワイプすると閉じます。")
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { coached = true }
                    } label: {
                        Text("わかった")
                            .font(.body.weight(.bold))
                            .foregroundStyle(Color(red: 0.02, green: 0.07, blue: 0.12))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
                .font(.subheadline)
                .foregroundStyle(Theme.text)
                .padding(22)
                .frame(maxWidth: 320)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(24)
            }
            .transition(.opacity)
        }
    }

    // MARK: - 操作

    private func tap(at location: CGPoint) {
        guard coached, width > 0 else { return }
        if location.x < width / 3 {
            previous()
        } else {
            next()
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 15)
            .onChanged { value in
                guard coached else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if dy > 0, dy > abs(dx), scrollAtTop {
                    dragOffset = CGSize(width: 0, height: dy)
                } else if !stack.isEmpty, !chartScrolls, dx > 0, dx > abs(dy) {
                    dragOffset = CGSize(width: dx, height: 0)
                } else if dragOffset != .zero {
                    dragOffset = .zero
                }
            }
            .onEnded { value in
                guard coached else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let pageWidth = max(width, 1)
                if dy > 110, dy > abs(dx), scrollAtTop {
                    onClose()
                    return
                }
                withAnimation(.snappy(duration: 0.25)) { dragOffset = .zero }
                guard !chartScrolls else { return }
                if !stack.isEmpty {
                    // 別の会社を開いているときは、左から右への大きなスライドで元の会社へ戻る（会社送りはしない）。
                    if dx > max(90, pageWidth * 0.3), dx > abs(dy) {
                        returnToOrigin()
                    }
                    return
                }
                if abs(dx) > 60, abs(dx) > abs(dy) {
                    if dx < 0 { nextCompany() } else { previousCompany() }
                }
            }
    }

    private var currentCards: [StoryCardKind] {
        cache.data(for: currentCompany.code).availableCards
    }

    private func next() {
        let cards = currentCards
        let card = effectiveCard(in: cards)
        if let index = cards.firstIndex(of: card), index + 1 < cards.count {
            frame.card = cards[index + 1]
            return
        }
        if frame.index + 1 < frame.companies.count {
            moveCompany(by: 1)
        } else {
            closeOrReturn()
        }
    }

    private func previous() {
        let cards = currentCards
        let card = effectiveCard(in: cards)
        if let index = cards.firstIndex(of: card), index > 0 {
            frame.card = cards[index - 1]
            return
        }
        if frame.index > 0 {
            moveCompany(by: -1)
        }
    }

    private func nextCompany() {
        if frame.index + 1 < frame.companies.count {
            moveCompany(by: 1)
        } else if stack.isEmpty {
            onClose()
        }
    }

    private func previousCompany() {
        guard frame.index > 0 else { return }
        moveCompany(by: -1)
    }

    private func moveCompany(by delta: Int) {
        direction = delta > 0 ? .trailing : .leading
        withAnimation(.snappy(duration: 0.28)) {
            frame.index += delta
            frame.card = .performance
        }
    }

    /// 株主構成の事業会社を開く。今の位置（元の会社の株主構成）を戻り先として積む。
    private func openNested(_ company: CompanyRef) {
        guard company.code != currentCompany.code else { return }
        var origin = frame
        origin.card = effectiveCard(in: currentCards)
        stack.append(origin)
        direction = .trailing
        withAnimation(.snappy(duration: 0.28)) {
            frame = StoryFrame(companies: [company], index: 0, card: .performance)
        }
    }

    private func returnToOrigin() {
        guard let origin = stack.popLast() else { return }
        direction = .leading
        withAnimation(.snappy(duration: 0.28)) {
            frame = origin
        }
    }

    /// 閉じるボタン・最後の会社の最後のカード。別の会社を開いていれば元の会社へ戻る。
    private func closeOrReturn() {
        if stack.isEmpty {
            onClose()
        } else {
            returnToOrigin()
        }
    }

    // MARK: - リスト

    private func isWatched(_ code: String) -> Bool {
        watched.contains { $0.code == code }
    }

    private func toggleWatch(_ company: CompanyRef) {
        let matching = watched.filter { $0.code == company.code }
        let toast: WatchToast
        if matching.isEmpty {
            let row = WatchedCompany(
                code: company.code,
                name: company.name,
                sector: company.sector,
                iconURL: company.iconURL,
                sortOrder: WatchedCompany.nextSortOrder(among: watched)
            )
            modelContext.insert(row)
            toast = WatchToast(added: true)
        } else {
            for item in matching {
                modelContext.delete(item)
            }
            toast = WatchToast(added: false)
        }
        withAnimation(.spring(duration: 0.35)) { watchToast = toast }
        AccessibilityNotification.Announcement(AttributedString(toast.message)).post()
    }

    /// フィードから先に追加した会社も、あとから分かった業種でリストの行を埋める。
    private func backfillWatchedSector(_ company: CompanyRef) {
        guard !company.sector.isEmpty else { return }
        for item in watched where item.code == company.code && item.sector.isEmpty {
            item.sector = company.sector
        }
    }
}

/// ストーリーのカード 1 枚。分析カードは銘柄ページと同じ部品を使う。
private struct StoryCardContent: View {
    var kind: StoryCardKind
    var company: CompanyRef
    var data: StoryCompanyData

    var body: some View {
        switch kind {
        case .segment:
            if SegmentSection.hasContent(data.breakdown) {
                SegmentSection(model: data.breakdown)
            } else {
                StoryPlaceholderCard(title: kind.title, message: nil)
            }
        case .region:
            if RegionSection.hasContent(data.breakdown) {
                RegionSection(model: data.breakdown)
            } else {
                StoryPlaceholderCard(title: kind.title, message: nil)
            }
        case .shareholders:
            MajorShareholdersCard(code: company.code)
        default:
            if let response = data.response {
                financialCard(response)
            } else {
                StoryPlaceholderCard(title: kind.title, message: data.errorMessage)
            }
        }
    }

    @ViewBuilder
    private func financialCard(_ response: FinancialsResponse) -> some View {
        let years = Format.chronological(response.years)
        let currency = response.currency ?? Format.latestYear(response.years)?.currency
        switch kind {
        case .performance:
            PerformanceSection(years: years, currency: currency)
        case .businessProfit:
            BusinessProfitSection(years: years, currency: currency)
        case .efficiency:
            // 銀行は API の `roic` が RORA。キーは同じでラベルだけ変える。
            ManagementEfficiencySection(
                code: company.code, years: years, currency: currency,
                ratioName: response.sector == "銀行業" ? "RORA" : "ROIC")
        case .cashAllocation:
            CashAllocationSection(years: years, currency: currency)
        case .productivity:
            ProductivitySection(years: years, currency: currency)
        case .segment, .region, .shareholders:
            EmptyView()
        }
    }
}

/// 読み込み中・取得できなかったときのカード。
private struct StoryPlaceholderCard: View {
    var title: String
    var message: String?

    var body: some View {
        AnalysisCard(title: title) {
            if let message {
                AnalysisNote(text: message)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                ProgressView()
                    .tint(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
    }
}
