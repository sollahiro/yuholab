import SwiftData
import SwiftUI
import UIKit

/// iPhone（compact 幅）のホーム。タブバーは無く 1 画面。
/// 上に「最近有報を提出した企業」のレール（丸いアイコンを横に並べ、未読は青の縁、既読はグレーの縁で後ろへ）、
/// その下にリスト（4 列。長押しで並べ替え、下のゴミ箱へ離すと外す）、画面下に検索ボタン。
/// アイコンをタップすると、その会社のストーリーを開く。
struct StoryHomeView: View {
    @Bindable var feed: FeedSession
    /// 開いているストーリー。大画面との切り替えで引き継ぐため、持ち主は `RootView`。
    @Binding var story: StorySession?
    /// ストーリーで表示中の会社。
    @Binding var storyCompany: CompanyRef?

    @Query(sort: \WatchedCompany.sortOrder) private var watched: [WatchedCompany]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var read = StoryReadState()
    /// レールの並び（銘柄コード）。既読の会社はストーリーを閉じたときに後ろへ回す（見ている間は並びを変えない）。
    @State private var railCodes: [String] = []
    @State private var searchPresented = false
    #if DEBUG
        @State private var showsSettings = false
    #endif

    // 並べ替え（今のリストタブと同じ動き）
    /// ドラッグ中のアイコンの銘柄コード。ゴミ箱の表示と並べ替えの目印。
    @State private var draggingCode: String?
    @State private var trashTargeted = false
    /// 指の位置（画面座標）。
    @State private var dragPoint: CGPoint = .zero
    /// つかんだ位置とアイコン中心のずれ。
    @State private var dragGrab: CGSize?
    /// 指に付いてくるアイコン。外した（削除した）あとも描けるよう、持ち上げた時点で控える。
    @State private var floatingCompany: CompanyRef?
    @State private var floatingUnread = false
    @State private var floatSize: CGSize = .zero
    @State private var floatScale: CGFloat = 1
    @State private var floatOpacity: Double = 1
    /// 指を離したあと、アイコンが着地する（ゴミ箱へ消える）アニメーションの間。
    @State private var isSettling = false
    /// ゴミ箱の表示（このあいだ検索ボタンの代わりに出す）。
    @State private var trashVisible = false
    /// 直前に入れ替えた相手。同じ相手との入れ替わりを繰り返さない。
    @State private var lastSwapTarget: String?
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var trashFrame: CGRect = .zero
    @State private var contentOrigin: CGPoint = .zero
    @State private var iconFrames = StoryIconFrames()
    /// 画面の位置（安全領域の内側）と安全領域。ストーリーの枠の計算に使う。
    @State private var screenFrame: CGRect = .zero
    @State private var screenInsets = EdgeInsets()
    /// ストーリーの枠の位置（グローバル座標、安全領域の外まで含む）。nil は全画面。
    @State private var cardRect: CGRect?
    /// 枠の角の丸み（画面上の pt）。
    @State private var cardCorner: CGFloat = 0
    /// 枠の不透明度。アイコンに吸い込まれる最後の一瞬だけ下げる。
    @State private var cardOpacity: Double = 1
    /// 後ろのホームを暗くする幕の濃さ。
    @State private var scrimOpacity: Double = 0
    /// 下へのスワイプで閉じかけているときの指の移動量。
    @State private var dismissDrag: CGSize = .zero
    /// 閉じるアニメーションの最中。
    @State private var isClosing = false

    /// 開閉の間だけ、ホームのアイコンが縁から抜け出して、ストーリーの見出しのアイコンへ移る（閉じるときは逆）。
    @State private var hero: StoryHero?
    /// 移るアイコンの進み具合。0 はホームのアイコンの位置、1 はストーリーの見出しの位置。
    @State private var heroProgress: CGFloat = 1
    /// ストーリーの見出しのアイコンの位置（ストーリーの座標）。測るまでは目安を使う。
    @State private var headerIconFrame = CGRect(x: 16, y: 21, width: 36, height: 36)

    /// 後ろのホームを暗くする幕の、全画面のときの濃さ。
    private static let scrimMax = 0.8
    /// 下へのスワイプで、いちばん下げたときのストーリーの透明度。
    private static let dragFade = 0.45
    /// 開く・閉じる動きの長さ（秒）。滑らかさより速さを取って短くしている。
    private static let openDuration = 0.16
    private static let closeDuration = 0.12
    /// 下へスワイプし始めたとき、アイコンが元の丸へ戻る（やめたときに見出しへ戻る）長さ。
    private static let heroReturnDuration = 0.1

    private static let railIconSize: CGFloat = 72
    private static let gridIconSize: CGFloat = 64

    var body: some View {
        ZStack {
            home
                .accessibilityHidden(story != nil || searchPresented)
            if searchPresented {
                StorySearchView { company in
                    searchPresented = false
                    open([company], at: 0)
                } onCancel: {
                    searchPresented = false
                }
                .transition(.opacity)
                .zIndex(1)
            }
            if story != nil {
                // ストーリーの後ろのホームを暗くする幕。枠が縮むほど薄くなる。
                Color.black
                    .opacity(scrimOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.identity)
                    .zIndex(1.5)
            }
            if let story {
                StoryViewer(
                    session: story,
                    feedItems: feed.items,
                    read: read,
                    onCurrentChange: { storyCompany = $0 },
                    onClose: closeStory,
                    onDismissDrag: dismissDragChanged,
                    hideHeaderIcon: hero != nil,
                    onHeaderIconFrame: { headerIconFrame = $0 }
                )
                .id(story.id)
                .modifier(
                    StoryCardFrame(
                        rect: currentCardRect, corner: currentCardCorner, screen: screenFrame, insets: screenInsets)
                )
                .opacity(cardOpacity)
                .allowsHitTesting(!isClosing)
                // 開くとき・閉じるときの動きは枠（StoryCardFrame）で描く。出し入れの瞬間は動かさない。
                .transition(.identity)
                .zIndex(2)
            }
            if story != nil, let hero {
                StoryHeroIcon(
                    company: hero.company,
                    from: hero.from,
                    header: headerIconFrame.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY),
                    card: hero.card ?? currentCardRect,
                    full: fullCardRect,
                    origin: screenFrame.origin,
                    progress: heroProgress
                )
                .allowsHitTesting(false)
                .transition(.identity)
                .zIndex(3)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { screenFrame = $0 }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { screenInsets = $0 }
        .animation(.easeInOut(duration: 0.2), value: searchPresented)
        .task { await feed.refresh() }
        .onAppear {
            if railCodes.isEmpty { rebuildRail() }
            WatchedCompany.repairSortOrderIfNeeded(watched)
            WatchedCompany.removeDuplicateCodes(watched, in: modelContext)
        }
        .onChange(of: feed.items) { rebuildRail() }
        .onChange(of: scenePhase) { _, _ in endDrag() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await refreshWatchedMetadata()
        }
    }

    // MARK: - ホーム

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                sectionHeader("最近有報を提出した企業") {
                    if feed.isFirstLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.textMuted)
                            .accessibilityLabel("有報を読み込み中")
                    }
                }
                rail
                sectionHeader("リスト") { EmptyView() }
                watchSection
                // 開発ラボとバージョン表記は Debug だけ。アーカイブ（Release）では出さない。
                #if DEBUG
                    debugLab
                    VersionMarkFooter()
                        .padding(.top, 16)
                #else
                    Color.clear.frame(height: 24)
                #endif
            }
            .padding(.top, 8)
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin in
                contentOrigin = origin
            }
            .overlay(alignment: .topLeading) { floatingTile }
            .background(
                LongPressDragBridge(
                    onBegan: gestureBegan,
                    onMoved: gestureMoved,
                    onEnded: gestureEnded
                )
            )
        }
        .scrollDisabled(draggingCode != nil)
        .scrollIndicators(.hidden)
        .background(Theme.shell.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
    }

    private func sectionHeader<Trailing: View>(
        _ title: String, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.textMuted)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    // MARK: - レール

    /// レールの会社（1 社 1 つ、いちばん新しい有報）。並びは `railCodes`。
    private var railItems: [FeedRSS.Item] {
        let latest = StoryRail.latestPerCompany(feed.items)
        let byCode = Dictionary(latest.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = railCodes.compactMap { byCode[$0] }
        // 並びを作ったあとに増えた会社は前に足す（新しい有報なので未読）。
        let known = Set(railCodes)
        return latest.filter { !known.contains($0.code) } + ordered
    }

    @ViewBuilder
    private var rail: some View {
        let items = railItems
        if items.isEmpty {
            if !feed.isFirstLoading {
                Text("まだ表示できる有報がありません")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.element.code) { index, item in
                        let company = CompanyRef(item)
                        let unread = read.hasUnread(code: item.code, in: feed.items)
                        Button {
                            open(items.map(CompanyRef.init), at: index, from: .rail)
                        } label: {
                            StoryAvatarTile(
                                company: company,
                                unread: unread,
                                caption: StoryRail.shortDate(item.submittedAt),
                                size: Self.railIconSize,
                                onIconFrame: iconFrameRecorder(.rail, code: item.code),
                                iconHidden: iconIsAway(.rail, code: item.code)
                            )
                            .frame(width: Self.railIconSize + 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            "\(Format.displayName(company.name, fallback: company.code))、"
                                + "\(StoryRail.shortDate(item.submittedAt))提出\(unread ? "" : "、既読")")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .padding(.bottom, 8)
        }
    }

    private func rebuildRail() {
        railCodes = StoryRail.order(items: feed.items, read: read)
    }

    // MARK: - リスト

    /// 縦向きは 4 列。横向き（高さが compact）は 8 列。
    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 6, alignment: .top),
            count: verticalSizeClass == .compact ? 8 : 4)
    }

    @ViewBuilder
    private var watchSection: some View {
        if watched.isEmpty {
            Text("まだリストに追加された会社はありません")
                .font(.subheadline)
                .foregroundStyle(Theme.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 20)
                .bltCardSurface()
                .padding(.horizontal, 12)
        } else {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(Array(watched.enumerated()), id: \.element.persistentModelID) { index, item in
                    let company = CompanyRef(item)
                    let unread = read.hasUnread(code: item.code, in: feed.items)
                    StoryAvatarTile(
                        company: company, unread: unread, caption: item.code, size: Self.gridIconSize,
                        onIconFrame: iconFrameRecorder(.list, code: item.code),
                        iconHidden: iconIsAway(.list, code: item.code)
                    )
                        // タイルはボタンにしない（長押しがボタンに取られて、並べ替えが始まらない）。
                        .onTapGesture {
                            open(watched.map(CompanyRef.init), at: index, from: .list)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            "\(Format.displayName(company.name, fallback: company.code))、\(item.code)"
                                + (unread ? "、新しい有報あり" : ""))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(named: "リストから外す") { remove(item) }
                        // ドラッグ中の元の場所は空白にする（指に付いてくるアイコンは別に描く）。
                        .opacity(draggingCode == item.code ? 0 : 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            tileFrames[item.code] = frame
                        }
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            // 並びが変わったとき、他のアイコンがなめらかに入れ替わる。
            .animation(.snappy(duration: 0.3), value: watched.map(\.code))
        }
    }

    // MARK: - 下の検索ボタン・ゴミ箱

    private var bottomBar: some View {
        ZStack {
            if trashVisible {
                trashZone
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                searchButton
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .animation(.snappy, value: trashVisible)
    }

    private var searchButton: some View {
        Button {
            searchPresented = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .accessibilityHidden(true)
                Text("会社名・銘柄コードで検索")
                Spacer(minLength: 0)
            }
            .font(.body)
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    private var trashZone: some View {
        Image(systemName: trashTargeted ? "trash.fill" : "trash")
            .font(.title2.weight(.semibold))
            .foregroundStyle(trashTargeted ? Color.white : Theme.negative)
            .frame(width: 72, height: 72)
            .background(
                trashTargeted ? Theme.negative : Theme.negative.opacity(0.18),
                in: Circle()
            )
            .overlay { Circle().stroke(Theme.negative.opacity(0.45), lineWidth: 1) }
            .frame(maxWidth: .infinity)
            .scaleEffect(trashTargeted ? 1.12 : 1)
            .animation(.snappy, value: trashTargeted)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                trashFrame = frame
            }
            .onDisappear { trashFrame = .zero }
            .accessibilityLabel("ゴミ箱。ここへドラッグするとリストから外します")
    }

    // MARK: - ストーリー

    private func open(_ companies: [CompanyRef], at index: Int, from source: StorySession.Source = .other) {
        guard companies.indices.contains(index), story == nil else { return }
        let company = companies[index]
        storyCompany = company
        // アイコンの場所から、角丸の枠が広がって全画面になる。アイコンが分からなければ、少し小さい枠から広げる。
        // ストーリーは透明から濃くなりながら広がり、アイコンは縁から抜け出して見出しのアイコンの位置へ移る。
        let icon = iconCardRect(source: source, code: company.code)
        let start = icon ?? fallbackCardRect(scale: 0.88)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            dismissDrag = .zero
            isClosing = false
            cardOpacity = 0
            cardRect = start
            cardCorner = icon == nil ? 28 : start.width / 2
            scrimOpacity = 0
            hero = iconImageFrame(source: source, code: company.code).map { StoryHero(company: company, from: $0) }
            heroProgress = 0
            story = StorySession(companies: companies, index: index, source: source)
        }
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? .linear(duration: 0.01) : .snappy(duration: Self.openDuration)) {
                cardRect = nil
                cardCorner = 0
                scrimOpacity = Self.scrimMax
                heroProgress = 1
            } completion: {
                // 見出しのアイコンに重なったら、移ってきたアイコンを見出しのアイコンに置き換える。
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { hero = nil }
            }
            // 広がりきるより先に不透明になる（広がる時間の 4 割ほど）。
            withAnimation(reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: Self.openDuration * 0.4)) {
                cardOpacity = 1
            }
        }
    }

    /// ホームのアイコン（縁の内側の丸）の画面上の位置。画面に無ければ nil。
    private func iconImageFrame(source: StorySession.Source, code: String) -> CGRect? {
        guard source != .other, let ring = iconFrames.frame(source: source, code: code) else { return nil }
        guard fullCardRect.insetBy(dx: -1, dy: -1).contains(CGPoint(x: ring.midX, y: ring.midY)) else { return nil }
        // StoryRingIcon は外径から縁と余白で 6pt ずつ内側にアイコンを置く。
        return ring.insetBy(dx: 6, dy: 6)
    }

    /// そのアイコンを今ストーリーへ移しているか（縁の中を空ける）。
    private func iconIsAway(_ source: StorySession.Source, code: String) -> Bool {
        guard let story, story.source == source else { return false }
        return storyCompany?.code == code
    }

    /// 安全領域の外まで含めた、全画面の枠。
    private var fullCardRect: CGRect {
        let frame = screenFrame.isEmpty ? CGRect(origin: .zero, size: CGSize(width: 390, height: 844)) : screenFrame
        return CGRect(
            x: frame.minX - screenInsets.leading, y: frame.minY - screenInsets.top,
            width: frame.width + screenInsets.leading + screenInsets.trailing,
            height: frame.height + screenInsets.top + screenInsets.bottom)
    }

    /// 下へのスワイプ中の枠。指に付いて動き、下げるほど小さくなる（最小 0.5 倍）。
    private var dragCardRect: CGRect {
        let full = fullCardRect
        let scale = dragScale
        let width = full.width * scale
        let height = full.height * scale
        return CGRect(
            x: full.midX + dismissDrag.width - width / 2,
            y: full.midY + dismissDrag.height * 0.9 - height / 2,
            width: width, height: height)
    }

    private var dragScale: CGFloat {
        let full = fullCardRect
        let progress = min(max(dismissDrag.height, 0) / max(full.height, 1), 1)
        return 1 - progress * 0.5
    }

    private var currentCardRect: CGRect {
        if let cardRect { return cardRect }
        return dismissDrag == .zero ? fullCardRect : dragCardRect
    }

    private var currentCardCorner: CGFloat {
        if cardRect != nil { return cardCorner }
        return dismissDrag == .zero ? 0 : min(1, (1 - dragScale) * 8) * 22
    }

    /// アイコンの位置に重なる小さな枠（縦長のまま、幅をアイコンの直径にそろえる）。
    private func iconCardRect(source: StorySession.Source, code: String) -> CGRect? {
        guard source != .other, let icon = iconFrames.frame(source: source, code: code) else { return nil }
        let full = fullCardRect
        guard full.insetBy(dx: -1, dy: -1).contains(CGPoint(x: icon.midX, y: icon.midY)) else { return nil }
        let width = icon.width
        let height = width * full.height / max(full.width, 1)
        return CGRect(x: icon.midX - width / 2, y: icon.midY - height / 2, width: width, height: height)
    }

    private func fallbackCardRect(scale: CGFloat) -> CGRect {
        let full = fullCardRect
        let width = full.width * scale
        let height = full.height * scale
        return CGRect(x: full.midX - width / 2, y: full.midY - height / 2, width: width, height: height)
    }

    private func dismissDragChanged(_ translation: CGSize?) {
        guard !isClosing else { return }
        if let translation {
            if dismissDrag == .zero, let story, !story.companies.isEmpty {
                // 下ろし始めた時点で、見出しのアイコンは画面から離れ、元の丸へまっすぐ戻る。
                let current = storyCompany ?? story.companies[min(max(story.index, 0), story.companies.count - 1)]
                if hero == nil, let from = iconImageFrame(source: story.source, code: current.code) {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        hero = StoryHero(company: current, from: from, card: fullCardRect)
                        heroProgress = 1
                    }
                }
                if hero != nil {
                    withAnimation(reduceMotion ? .linear(duration: 0.01) : .snappy(duration: Self.heroReturnDuration)) {
                        heroProgress = 0
                    }
                }
            }
            dismissDrag = translation
            let full = fullCardRect
            let progress = min(max(translation.height, 0) / max(full.height * 0.5, 1), 1)
            scrimOpacity = Self.scrimMax * (1 - progress * 0.6)
            // 下げるほど透けて、後ろのホームが見える。
            cardOpacity = 1 - progress * Self.dragFade
        } else {
            // 下げ足りなかったので、全画面へ戻す。アイコンも見出しへ戻る。
            withAnimation(.spring(duration: 0.15, bounce: 0.1)) {
                dismissDrag = .zero
                scrimOpacity = Self.scrimMax
                cardOpacity = 1
            }
            guard hero != nil else { return }
            withAnimation(reduceMotion ? .linear(duration: 0.01) : .snappy(duration: Self.heroReturnDuration)) {
                heroProgress = 1
            } completion: {
                // また下ろし始めていたら、そのまま離れたアイコンを使う。
                guard dismissDrag == .zero, !isClosing, heroProgress == 1 else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { hero = nil }
            }
        }
    }

    private func iconFrameRecorder(_ source: StorySession.Source, code: String) -> (CGRect?) -> Void {
        let frames = iconFrames
        return { frame in
            if let frame {
                frames.set(frame, source: source, code: code)
            } else {
                frames.remove(source: source, code: code)
            }
        }
    }

    /// 閉じる。今の枠（指で下げていればその位置）から、見ていた会社のアイコンへ縮んで吸い込まれる。
    /// アイコンが画面に無いとき（検索から開いた・スクロールで外れた）は、画面の中央へ縮める。
    private func closeStory() {
        guard let story, !isClosing else { return }
        let current = storyCompany ?? story.companies[min(max(story.index, 0), story.companies.count - 1)]
        let target = iconCardRect(source: story.source, code: current.code) ?? fallbackCardRect(scale: 0.14)
        isClosing = true
        // 指で下げた位置を起点に固定してから縮める（いったん全画面へ戻さない）。
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            cardCorner = currentCardCorner
            cardRect = currentCardRect
            dismissDrag = .zero
            // 見出しのアイコンが抜け出して、ホームのアイコンの位置へ戻る。縮んでいくストーリーには付いていかず、
            // 閉じ始めたときの見出しの位置から、ストーリーより少し早くまっすぐ戻る。
            // 下ろし始めた時点で離れていれば、そのまま戻り続ける。
            if hero == nil {
                hero = iconImageFrame(source: story.source, code: current.code).map {
                    StoryHero(company: current, from: $0, card: currentCardRect)
                }
                heroProgress = 1
            }
        }
        let duration = reduceMotion ? 0.01 : Self.closeDuration
        // ストーリーは縮んでいき、最後に透明になる。アイコンだけは透けずに戻る。
        withAnimation(.snappy(duration: duration)) {
            cardRect = target
            cardCorner = target.width / 2
            scrimOpacity = 0
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.story = nil
                hero = nil
                heroProgress = 1
                cardRect = nil
                cardCorner = 0
                cardOpacity = 1
                scrimOpacity = 0
                isClosing = false
            }
            storyCompany = nil
            // 見終わった（既読になった）会社をレールの後ろへ。
            withAnimation(.snappy(duration: 0.3)) { rebuildRail() }
        }
        // 開くときと逆に、縮み始めは透けずに、最後の 4 割ほどで一気に透明になる。
        withAnimation(reduceMotion ? .linear(duration: 0.01) : .easeIn(duration: duration * 0.4).delay(duration * 0.6)) {
            cardOpacity = 0
        }
        withAnimation(.snappy(duration: duration * 0.8)) {
            heroProgress = 0
        }
    }

    // MARK: - 並べ替え

    private func gestureBegan(_ point: CGPoint) {
        guard draggingCode == nil, !isSettling, story == nil, !searchPresented else { return }
        guard let item = watched.first(where: { tileFrames[$0.code]?.contains(point) == true }),
            let frame = tileFrames[item.code]
        else { return }
        ListHaptics.lift()
        floatingCompany = CompanyRef(item)
        floatingUnread = read.hasUnread(code: item.code, in: feed.items)
        floatSize = frame.size
        floatScale = 1
        floatOpacity = 1
        dragGrab = CGSize(width: point.x - frame.midX, height: point.y - frame.midY)
        dragPoint = point
        lastSwapTarget = nil
        draggingCode = item.code
        withAnimation(.snappy(duration: 0.2)) {
            floatScale = 1.12
            trashVisible = true
        }
    }

    private func gestureMoved(_ point: CGPoint) {
        guard let code = draggingCode, !isSettling else { return }
        dragPoint = point

        let overTrash = !trashFrame.isEmpty && trashFrame.insetBy(dx: -24, dy: -24).contains(point)
        if overTrash != trashTargeted {
            trashTargeted = overTrash
            if overTrash { ListHaptics.swap() }
        }
        if overTrash { return }

        if tileFrames[code]?.contains(point) == true {
            lastSwapTarget = nil
            return
        }
        let target = watched.first {
            $0.code != code && tileFrames[$0.code]?.contains(point) == true
        }?.code
        if let target, target != lastSwapTarget {
            lastSwapTarget = target
            withAnimation(.snappy(duration: 0.3)) { move(code, to: target) }
            ListHaptics.swap()
        }
    }

    /// 離したとき（動かさずに離したときも）。アイコンを空いた場所へ滑り込ませる。ゴミ箱の上なら縮んで消す。
    private func gestureEnded() {
        guard let code = draggingCode, !isSettling else { return }
        let grab = dragGrab ?? .zero
        if trashTargeted, !trashFrame.isEmpty, let item = watched.first(where: { $0.code == code }) {
            isSettling = true
            ListHaptics.delete()
            withAnimation(.snappy(duration: 0.28)) {
                dragPoint = CGPoint(x: trashFrame.midX + grab.width, y: trashFrame.midY + grab.height)
                floatScale = 0.2
                floatOpacity = 0
                remove(item)
            }
        } else if let frame = tileFrames[code] {
            isSettling = true
            // 跳ねない動きにする（跳ねの途中で打ち切ると、入れ替えの瞬間に位置が飛ぶ）。
            withAnimation(.smooth(duration: 0.28)) {
                dragPoint = CGPoint(x: frame.midX + grab.width, y: frame.midY + grab.height)
                floatScale = 1
                trashVisible = false
            }
        } else {
            endDrag()
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(340))
            endDrag()
        }
    }

    private func endDrag() {
        isSettling = false
        trashTargeted = false
        dragGrab = nil
        lastSwapTarget = nil
        floatingCompany = nil
        floatScale = 1
        floatOpacity = 1
        withAnimation(.snappy) { trashVisible = false }
        if draggingCode != nil {
            // アイコンは元の場所と同じ位置・大きさに着地している。入れ替えは一瞬で行い、フェードさせない。
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { draggingCode = nil }
        }
    }

    /// 指に付いてくるアイコン。元の場所は空白。
    @ViewBuilder
    private var floatingTile: some View {
        if draggingCode != nil, let company = floatingCompany {
            let grab = dragGrab ?? .zero
            StoryAvatarTile(company: company, unread: floatingUnread, caption: company.code, size: Self.gridIconSize)
                .frame(width: floatSize.width, height: floatSize.height)
                .scaleEffect(floatScale)
                .opacity(floatOpacity)
                .shadow(color: .black.opacity(0.4 * Double(max(floatScale - 1, 0)) / 0.12), radius: 12, y: 6)
                .position(
                    x: dragPoint.x - grab.width - contentOrigin.x,
                    y: dragPoint.y - grab.height - contentOrigin.y
                )
                .allowsHitTesting(false)
        }
    }

    /// `code` のアイコンを `target` の位置へ動かし、全体の並びを振り直す。
    private func move(_ code: String, to target: String) {
        var ordered = watched
        guard let from = ordered.firstIndex(where: { $0.code == code }),
            let to = ordered.firstIndex(where: { $0.code == target }),
            from != to
        else { return }
        ordered.insert(ordered.remove(at: from), at: to)
        for (index, item) in ordered.enumerated() {
            item.sortOrder = index
        }
    }

    /// ゴミ箱へドラッグして外す（アクセシビリティからも呼ぶ）。
    private func remove(_ item: WatchedCompany) {
        modelContext.delete(item)
    }

    /// 保存済みの行は追加時点のアイコン URL・業種を持つ。最新の検索応答で更新し、
    /// リストのアイコンが検索結果と食い違わないようにする（取れなかった銘柄は触らない）。
    private func refreshWatchedMetadata() async {
        let codes = Array(Set(watched.map(\.code)))
        for code in codes {
            if Task.isCancelled { return }
            guard let hits = try? await APIClient.shared.searchCompanies(query: code),
                let hit = hits.first(where: { $0.code == code })
            else { continue }
            for item in watched where item.code == code {
                item.refresh(from: hit)
            }
        }
    }

    // MARK: - 開発ラボ

    #if DEBUG
        private var debugLab: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text("開発ラボ")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textMuted)
                Button("サーバー / HAPIS") { showsSettings = true }
                ForEach(Self.debugTickers) { company in
                    Button(Format.displayName(company.name, fallback: company.code)) {
                        open([company], at: 0)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 24)
            .sheet(isPresented: $showsSettings) {
                NavigationStack {
                    SettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完了") { showsSettings = false }
                            }
                        }
                }
            }
        }

        /// 通信なしで開ける会社。リストやフィードには入れない。社名の長さだけ変えて見出しの 1 行を見る。
        static let debugTickers: [CompanyRef] = [
            CompanyRef(code: "7751", name: "キヤノン", sector: "電気機器"),
            CompanyRef(code: "7203", name: "トヨタ自動車", sector: "輸送用機器"),
            CompanyRef(code: "9076", name: "守谷輸送機工業", sector: "倉庫・運輸関連"),
            CompanyRef(code: "9983", name: "ファーストリテイリング", sector: "小売業"),
            CompanyRef(code: "6544", name: "ジャパンエレベーターサービスホールディングス", sector: "サービス業"),
        ]
    #endif
}

// MARK: - 検索

/// 下の検索ボタンから開く検索。入力欄は画面下。未入力なら最近見た会社、入力があれば候補を出す。
/// 候補を選ぶと、その 1 社だけのストーリーを開く。
private struct StorySearchView: View {
    var onSelect: (CompanyRef) -> Void
    var onCancel: () -> Void

    @State private var query = ""
    @FocusState private var focused: Bool
    @State private var results: [CompanyHit] = []
    @State private var searchError: String?
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var generation = 0
    @State private var history: [CompanyRef] = []

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                if trimmed.isEmpty {
                    if history.isEmpty {
                        Section {
                            Text("会社名か銘柄コードを入れてください")
                                .font(.footnote)
                                .foregroundStyle(Theme.textMuted)
                        }
                    } else {
                        Section {
                            ForEach(history) { company in row(company) }
                        } header: {
                            sectionTitle("最近見た会社")
                        }
                    }
                } else {
                    Section {
                        if isSearching && results.isEmpty && searchError == nil {
                            ProgressView()
                        }
                        if let searchError {
                            Text(searchError)
                                .foregroundStyle(Theme.textMuted)
                        }
                        ForEach(results) { hit in row(CompanyRef(hit)) }
                    } header: {
                        sectionTitle("検索候補")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            searchBar
        }
        .background(Theme.shell.ignoresSafeArea())
        .onAppear {
            history = CompanyHistory.load()
            focused = true
        }
        .onChange(of: query) { _, newValue in
            schedule(newValue)
        }
        .onDisappear { searchTask?.cancel() }
        .accessibilityAction(.escape) { onCancel() }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(Theme.textMuted)
            .textCase(nil)
    }

    private func row(_ company: CompanyRef) -> some View {
        Button {
            onSelect(company)
        } label: {
            HStack {
                // 検索候補・最近見た会社のアイコンも、ホームやストーリーと同じ丸にする。
                HStack(spacing: 12) {
                    StoryCompanyIcon(company: company, size: 40)
                    CompanyRowView(company: company, showsIcon: false)
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textMuted)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.textMuted)
                    .accessibilityHidden(true)
                TextField("会社名・銘柄コード", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .foregroundStyle(Theme.text)
                    .focused($focused)
                    .onSubmit { focused = false }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("クリア")
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .glassEffect(.regular.interactive(), in: Capsule())
            Button {
                focused = false
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel("検索を閉じる")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func schedule(_ raw: String) {
        searchTask?.cancel()
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1
        let current = generation
        if text.isEmpty {
            results = []
            searchError = nil
            isSearching = false
            searchTask = nil
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            await run(text, generation: current)
        }
    }

    private func run(_ text: String, generation current: Int) async {
        guard current == generation else { return }
        isSearching = true
        defer {
            if current == generation { isSearching = false }
        }
        do {
            let found = try await APIClient.shared.searchCompanies(query: text)
            guard current == generation, !Task.isCancelled else { return }
            results = found
            searchError = found.isEmpty ? "該当する会社はありません" : nil
        } catch is CancellationError {
            return
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            results = []
            searchError = error.localizedDescription
        }
    }
}

/// ストーリーの枠。全画面のストーリーを、`rect`（グローバル座標、安全領域の外まで含む）の位置と大きさへ
/// 縦横同じ倍率で縮め、角を丸めて切り抜く。開く・閉じる・下へのスワイプの動きはすべてこの枠で描く。
private struct StoryCardFrame: ViewModifier, Animatable {
    var rect: CGRect
    var corner: CGFloat
    var screen: CGRect
    var insets: EdgeInsets

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>> {
        get {
            AnimatablePair(
                AnimatablePair(rect.midX, rect.midY),
                AnimatablePair(AnimatablePair(rect.width, rect.height), corner))
        }
        set {
            let width = newValue.second.first.first
            let height = newValue.second.first.second
            rect = CGRect(
                x: newValue.first.first - width / 2, y: newValue.first.second - height / 2,
                width: width, height: height)
            corner = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        let full = CGRect(
            x: screen.minX - insets.leading, y: screen.minY - insets.top,
            width: max(screen.width + insets.leading + insets.trailing, 1),
            height: max(screen.height + insets.top + insets.bottom, 1))
        let scale = rect.width / full.width
        let localWidth = max(screen.width, 1)
        let localHeight = max(screen.height, 1)
        // 全画面の中心（ストーリー側の座標）を軸に縮める。
        let anchor = UnitPoint(
            x: (full.midX - screen.minX) / localWidth,
            y: (full.midY - screen.minY) / localHeight)
        content
            .mask {
                RoundedRectangle(cornerRadius: corner / max(scale, 0.01), style: .continuous)
                    .frame(width: full.width, height: full.height)
                    .position(x: full.midX - screen.minX, y: full.midY - screen.minY)
            }
            .scaleEffect(scale, anchor: anchor)
            .offset(x: rect.midX - full.midX, y: rect.midY - full.midY)
    }
}

/// 開閉の間、ホームとストーリーの見出しの間を移る会社アイコン。
private struct StoryHero {
    var company: CompanyRef
    /// ホームのアイコン（縁の内側の丸）の画面上の位置。
    var from: CGRect
    /// 見出しの位置を写すストーリーの枠を固定するとき（閉じるとき）。nil なら動いている枠に付いていく（開くとき）。
    var card: CGRect? = nil
}

/// ホームのアイコンの位置（progress 0）と、ストーリーの見出しのアイコンの位置（progress 1）の間を移る会社アイコン。
/// 見出しの位置は、縮んだり指に付いて動いたりしているストーリーの枠（`card`）に合わせて写す。
private struct StoryHeroIcon: View, Animatable {
    var company: CompanyRef
    var from: CGRect
    /// 全画面のときの見出しのアイコン（グローバル座標）。
    var header: CGRect
    var card: CGRect
    var full: CGRect
    var origin: CGPoint
    var progress: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>> {
        get { AnimatablePair(progress, AnimatablePair(AnimatablePair(card.midX, card.midY), card.width)) }
        set {
            progress = newValue.first
            let width = newValue.second.second
            let height = width * full.height / max(full.width, 1)
            card = CGRect(
                x: newValue.second.first.first - width / 2, y: newValue.second.first.second - height / 2,
                width: width, height: height)
        }
    }

    var body: some View {
        let scale = card.width / max(full.width, 1)
        let headerX = card.minX + (header.midX - full.minX) * scale
        let headerY = card.minY + (header.midY - full.minY) * scale
        let headerSize = header.width * scale
        let x = from.midX + (headerX - from.midX) * progress
        let y = from.midY + (headerY - from.midY) * progress
        let size = from.width + (headerSize - from.width) * progress
        let base = max(from.width, header.width, 1)
        StoryCompanyIcon(company: company, size: base)
            .scaleEffect(size / base)
            .position(x: x - origin.x, y: y - origin.y)
    }
}
