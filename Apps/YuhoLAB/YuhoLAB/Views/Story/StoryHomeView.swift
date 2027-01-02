import SwiftData
import SwiftUI
import UIKit

/// iPhone（compact 幅）のホーム。タブバーは無く 1 画面。
/// 上に「最近、有報・半期報が出た会社」のレール（丸いアイコンを横に並べ、未読は有報が青・半期報告書が緑の縁、既読はグレーの縁で後ろへ）、
/// その下にリスト（4 列。長押しで並べ替え、下のゴミ箱へ離すと外す）、画面下に検索ボタン。
/// アイコンをタップすると、その会社のストーリーを開く。
struct StoryHomeView: View {
    @Bindable var feed: FeedSession
    /// 開いているストーリー。大画面との切り替えで引き継ぐため、持ち主は `RootView`。
    @Binding var story: StorySession?
    /// ストーリーで表示中の会社。
    @Binding var storyCompany: CompanyRef?
    /// 大画面の右半分に置くとき。会社はストーリーではなくこちらで開き、下の検索ボタンは出さない（検索は左にある）。
    var onOpenCompany: ((CompanyRef) -> Void)? = nil

    @Query(sort: \WatchedCompany.sortOrder) private var watched: [WatchedCompany]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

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
    @State private var floatingUnreadKind: FeedRSS.ReportKind?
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
    /// 枠の不透明度。開くときに透明から不透明にする（閉じるときの透け方は枠の大きさで決める。`closeFade`）。
    @State private var cardOpacity: Double = 1
    /// 後ろのホームを暗くする幕の濃さ。
    @State private var scrimOpacity: Double = 0
    /// 下へのスワイプで閉じかけているときの指の移動量。
    @State private var dismissDrag: CGSize = .zero
    /// 閉じるアニメーションの最中。
    @State private var isClosing = false
    /// 閉じるとき、枠がこの幅の比（全画面に対する）まで縮んだら透け始め、`upper`〜`lower` の間で消える。
    @State private var closeFade: StoryCardFrame.Fade?
    /// 閉じるとき、枠が `upper` から `lower` へ縮む間に黒い幕が消える。
    @State private var scrimFade: StoryCardFrame.Fade?

    /// 開閉の間だけ、ホームのアイコンが縁から抜け出して、ストーリーの見出しのアイコンへ移る（閉じるときは逆）。
    @State private var hero: StoryHero?
    /// 移るアイコンの進み具合。0 はホームのアイコンの位置、1 はストーリーの見出しの位置。
    @State private var heroProgress: CGFloat = 1
    /// 見ている会社のロゴ。移るアイコンに最初から絵を出すため、先に読み込んでおく。
    @State private var storyIcon: (code: String, icon: CompanyIcon)?
    /// ストーリーの見出しのアイコンの位置（ストーリーの座標）。測るまでは目安を使う。
    @State private var headerIconFrame = CGRect(x: 16, y: 21, width: 36, height: 36)

    // レールの出し入れ（リストを引き上げるとレールが画面の外へ出て、引き下げると戻る）
    /// レール（見出しと上の余白を含む）の高さ。
    @State private var trayHeight: CGFloat = 0
    /// レールを隠しているか。切り替わるたびに Haptic を鳴らす（スクロール中は `sensoryFeedback` が当てにならないので UIKit で鳴らす）。
    @State private var trayHidden = false
    /// リストを指で動かしているか、指を離したあと流れているか。
    @State private var homeScrolling = false
    /// リストのスクロール位置（レールを出したときに先頭へ戻す）。
    @State private var listPosition = ScrollPosition(edge: .top)
    /// リストの先頭より下へ引き下げている量（0 以下）。この分だけ中身を戻して、引き下げても行を動かさない。
    @State private var listPullDown: CGFloat = 0
    /// リストが先頭より先へ送られているか。並べ替えの端の自動スクロールは、レールが出たままでもリストを送る。
    @State private var listScrolledDown = false
    /// これだけ引き上げる（引き下げる）とレールを隠し切る（出し切る）。それまでは遊び。
    private static let trayToggleDistance: CGFloat = 36

    /// ストーリーを開いている間、後ろのホームを隠す幕の濃さ。開いている間と下へ下ろしている間はホームを見せない。
    private static let scrimMax = 1.0
    /// 開く・閉じる動きの長さ（秒）。滑らかさより速さを取って短くしている。
    private static let openDuration = 0.16
    private static let closeDuration = 0.12

    private static let railIconSize: CGFloat = 72
    private static let gridIconSize: CGFloat = 64
    /// 横長の画面は、下の検索に 3 段目が隠れないようアイコンを小さくする。
    private var railSize: CGFloat { isWide ? 56 : Self.railIconSize }
    private var gridSize: CGFloat { isWide ? 56 : Self.gridIconSize }

    var body: some View {
        ZStack {
            home
                .accessibilityHidden(story != nil || searchPresented)
            // 検索はストーリーを開いても残す。閉じると、検索語・結果・スクロール位置がそのままの検索に戻る。
            if searchPresented {
                StorySearchView { companies, index in
                    // 大画面の会社画面へ渡すときは、従来どおり検索を閉じる。
                    if onOpenCompany != nil { searchPresented = false }
                    open(companies, at: index, fromSearch: true)
                } onCancel: {
                    searchPresented = false
                }
                .accessibilityHidden(story != nil)
                .transition(.opacity)
                .zIndex(1)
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
                .ignoresSafeArea(.keyboard)
                // 枠より先に掛ける（移るアイコンは透かさない）。
                .opacity(cardOpacity)
                .modifier(
                    StoryCardFrame(
                        rect: currentCardRect, corner: currentCardCorner, screen: screenFrame, insets: screenInsets,
                        fade: closeFade,
                        // 後ろのホームを隠す黒い幕も枠と一緒に描き、閉じるときの濃さは枠の大きさで決める。
                        scrim: scrimOpacity,
                        scrimFade: scrimFade,
                        // 移るアイコンは枠と一緒に描く。別の View にすると、閉じ始めに枠より遅れて動き、枠の角から離れる。
                        hero: hero,
                        heroHeader: headerIconFrame.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY),
                        heroProgress: heroProgress,
                        heroSticksToCard: isClosing,
                        heroIcon: storyIcon?.code == hero?.company.code ? storyIcon?.icon : nil)
                )
                .allowsHitTesting(!isClosing)
                // 開くとき・閉じるときの動きは枠（StoryCardFrame）で描く。出し入れの瞬間は動かさない。
                .transition(.identity)
                .zIndex(2)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { screenFrame = $0 }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { screenInsets = $0 }
        .animation(.easeInOut(duration: 0.2), value: searchPresented)
        .task { await feed.refresh() }
        .task(id: storyCompany?.code) {
            guard let company = storyCompany else { return }
            if let icon = await CompanyIconLoader.shared.icon(code: company.code, preferredURL: company.iconURL) {
                storyIcon = (company.code, icon)
            }
        }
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

    /// 横長の小さい画面は、左に最近の有報、右にリストを並べる。
    private var isWide: Bool { verticalSizeClass == .compact && onOpenCompany == nil }

    private var home: some View {
        Group {
            if isWide {
                HStack(alignment: .top, spacing: 0) {
                    railColumn
                        .containerRelativeFrame(.horizontal) { length, _ in length * 0.42 }
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        sectionHeader("リスト") { EmptyView() }
                        listScroll
                    }
                }
            } else {
                // 上からレール、「リスト」の見出し、リストの順。見出しまでは動かさず、リストだけが見出しの下を縦にスクロールする。
                VStack(alignment: .leading, spacing: 0) {
                    tray
                    sectionHeader("リスト") { EmptyView() }
                    listScroll
                }
            }
        }
        .background(Theme.shell.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
    }

    /// 横長の画面の左側。最近の有報を並べて縦に送る。
    private var railColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("最近、有報・半期報が出た会社") {
                if feed.isFirstLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.textMuted)
                        .accessibilityLabel("提出書類を読み込み中")
                }
            }
            ScrollView {
                let items = railItems
                if items.isEmpty {
                    rail
                } else {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 3),
                        spacing: 8
                    ) {
                        ForEach(Array(items.enumerated()), id: \.element.code) { index, item in
                            railButton(item, at: index, in: items)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var listScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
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
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin in
                contentOrigin = origin
            }
            .overlay(alignment: .topLeading) { floatingTile }
            .background(
                LongPressDragBridge(
                    onBegan: gestureBegan,
                    onMoved: gestureMoved,
                    onEnded: gestureEnded,
                    holdsScroll: { trashTargeted }
                )
            )
            // 先頭で引き下げても（弾んでも）リストの行は動かさない。引き下げた量はレールを出すかどうかにだけ使う。
            .offset(y: isWide ? 0 : listPullDown)
        }
        // レールが出ている間はリストを動かさない（引き上げはレールを隠すだけ。リストの先頭の行が見えたまま隠れる）。
        // ただしリストが途中の位置にあれば止めない（並べ替えやゴミ箱へのドラッグで送られたあと、指で戻せなくなる）。
        // VoiceOver ではリストを読み進められるよう、レールが出ていても動かせる。
        // 引き下げてレールを出した直後は、弾んで先頭へ戻り切るまで止めない（途中で止めると、ずれた位置のまま固まる）。
        .scrollDisabled(
            draggingCode != nil
                || (!isWide && !trayHidden && !voiceOverEnabled && !homeScrolling && !listScrolledDown))
        .scrollPosition($listPosition)
        .scrollIndicators(.hidden)
        // リストが短くても、隠したあと先頭で引き下げられるように、いつも弾ませる。
        .scrollBounceBehavior(.always, axes: .vertical)
        .simultaneousGesture(trayHideGesture)
        .onScrollPhaseChange { _, phase in
            homeScrolling = phase != .idle
            guard phase == .idle else { return }
            // 止まった位置は先頭より上にはならない。引き下げた量が残っていると行が上へずれたままになるので消す。
            if listPullDown != 0 { listPullDown = 0 }
            // レールが出ている間は、リストを先頭に置く（VoiceOver では読み進めた位置のまま）。
            if !isWide, !trayHidden, !voiceOverEnabled { listPosition.scrollTo(edge: .top) }
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
            let pull = min(y, 0)
            if pull != listPullDown { listPullDown = pull }
            let scrolledDown = y > 0.5
            if scrolledDown != listScrolledDown { listScrolledDown = scrolledDown }
            trayScrolled(to: y)
        }
    }

    /// レール。隠すときは高さを 0 へ縮め、上から画面の外へ出ていくように見せる。
    /// レール。隠すときは高さを 0 へ縮め、上から画面の外へ出ていくように見せる。
    private var tray: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("最近、有報・半期報が出た会社") {
                if feed.isFirstLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.textMuted)
                        .accessibilityLabel("提出書類を読み込み中")
                }
            }
            rail
        }
        .padding(.top, 8)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { trayHeight = $0 }
        .frame(height: trayHidden ? 0 : (trayHeight > 0 ? trayHeight : nil), alignment: .bottom)
        .clipped()
        .opacity(trayHidden ? 0 : 1)
        .allowsHitTesting(!trayHidden)
        .accessibilityHidden(trayHidden)
    }

    /// レールが出ている間、リストの上で遊びの分だけ上へ動かしたらレールを隠し切る。振動した時点で、指を離すのを待たずに最後まで動かす。
    private var trayHideGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard !trayHidden, draggingCode == nil else { return }
                let dy = value.translation.height
                guard dy < -Self.trayToggleDistance, abs(dy) > abs(value.translation.width) else { return }
                setTrayHidden(true)
            }
    }

    /// レールを隠したあと、リストの先頭で遊びの分だけ引き下げたら出し切る。振動した時点で、指を離すのを待たずに最後まで動かす。
    private func trayScrolled(to y: CGFloat) {
        guard homeScrolling, draggingCode == nil, trayHidden, y < -Self.trayToggleDistance else { return }
        setTrayHidden(false)
    }

    private func setTrayHidden(_ hide: Bool) {
        guard hide != trayHidden else { return }
        ListHaptics.trayToggled()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.28)) {
            trayHidden = hide
        }
        // レールを出したらリストは先頭から。指で動かしている最中は止まってから先頭へ置く（`onScrollPhaseChange`）。
        if !hide, !homeScrolling { listPosition.scrollTo(edge: .top) }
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

    /// レールの会社（1 社 1 つ、いちばん新しい書類）。並びは `railCodes`。
    private var railItems: [FeedRSS.Item] {
        let latest = StoryRail.latestPerCompany(feed.items)
        let byCode = Dictionary(latest.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = railCodes.compactMap { byCode[$0] }
        // 並びを作ったあとに増えた会社は前に足す（新しい書類なので未読）。
        let known = Set(railCodes)
        return latest.filter { !known.contains($0.code) } + ordered
    }

    @ViewBuilder
    private var rail: some View {
        let items = railItems
        if items.isEmpty {
            if !feed.isFirstLoading {
                Text("まだ表示できる書類がありません")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.element.code) { index, item in
                        railButton(item, at: index, in: items)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .padding(.bottom, 8)
        }
    }

    private func railButton(_ item: FeedRSS.Item, at index: Int, in items: [FeedRSS.Item]) -> some View {
        let company = CompanyRef(item)
        let unreadKind = read.unreadKind(code: item.code, in: feed.items)
        return Button {
            open(items.map(CompanyRef.init), at: index, from: .rail)
        } label: {
            StoryAvatarTile(
                company: company,
                unreadKind: unreadKind,
                caption: "\(item.reportKind.shortName) \(StoryRail.shortDate(item.submittedAt))",
                size: railSize,
                onIconFrame: iconFrameRecorder(.rail, code: item.code),
                iconHidden: iconIsAway(.rail, code: item.code)
            )
            .frame(width: railSize + 4)
        }
        .buttonStyle(.plain)
        // 画面に出た会社は、開く前に最初のカードの分を読み込んでおく。
        .onAppear { StoryPrefetcher.shared.prefetch(code: item.code) }
        .accessibilityLabel(
            "\(Format.displayName(company.name, fallback: company.code))、\(item.reportKind.fullName)、"
                + "\(StoryRail.shortDate(item.submittedAt))提出\(unreadKind == nil ? "、既読" : "")")
    }

    private func rebuildRail() {
        railCodes = StoryRail.order(items: feed.items, read: read)
    }

    // MARK: - リスト

    /// 4 列。横長の画面はリストが右半分に入るので、同じ 4 列。
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 4)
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
            LazyVGrid(columns: columns, spacing: isWide ? 8 : 14) {
                ForEach(Array(watched.enumerated()), id: \.element.persistentModelID) { index, item in
                    let company = CompanyRef(item)
                    let unreadKind = read.unreadKind(code: item.code, in: feed.items)
                    StoryAvatarTile(
                        company: company, unreadKind: unreadKind, caption: item.code, size: gridSize,
                        onIconFrame: iconFrameRecorder(.list, code: item.code),
                        iconHidden: iconIsAway(.list, code: item.code)
                    )
                        // タイルはボタンにしない（長押しがボタンに取られて、並べ替えが始まらない）。
                        .onTapGesture {
                            open(watched.map(CompanyRef.init), at: index, from: .list)
                        }
                        .onAppear { StoryPrefetcher.shared.prefetch(code: item.code) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            "\(Format.displayName(company.name, fallback: company.code))、\(item.code)"
                                + (unreadKind.map { "、新しい\($0.fullName)あり" } ?? ""))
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
            } else if onOpenCompany == nil {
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
                // 幅に収まらない端末・文字サイズでは「コード」を省く。
                ViewThatFits(in: .horizontal) {
                    Text("会社名・コード・キーワードで検索")
                    Text("会社名・キーワードで検索")
                }
                .lineLimit(1)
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
            // 判定に使うのは丸の位置だけ。横幅いっぱいに広げた後で測ると、下の帯全体がゴミ箱になる。
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                trashFrame = frame
            }
            .frame(maxWidth: .infinity)
            .scaleEffect(trashTargeted ? 1.12 : 1)
            .animation(.snappy, value: trashTargeted)
            .onDisappear { trashFrame = .zero }
            .accessibilityLabel("ゴミ箱。ここへドラッグするとリストから外します")
    }

    // MARK: - ストーリー

    private func open(
        _ companies: [CompanyRef], at index: Int, from source: StorySession.Source = .other,
        fromSearch: Bool = false
    ) {
        guard companies.indices.contains(index), story == nil else { return }
        let company = companies[index]
        if let onOpenCompany {
            read.markRead(code: company.code, in: feed.items)
            onOpenCompany(company)
            return
        }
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
            story = StorySession(
                companies: companies, index: index, source: source,
                fromSearch: fromSearch)
        }
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? .linear(duration: 0.01) : .snappy(duration: Self.openDuration)) {
                cardRect = nil
                cardCorner = 0
                heroProgress = 1
            } completion: {
                // 見出しのアイコンに重なったら、移ってきたアイコンを見出しのアイコンに置き換える。
                // 開いている間は後ろを幕で隠す（開く途中ではホームを暗くしない。全画面になってからなので見た目は変わらない）。
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    hero = nil
                    if !isClosing { scrimOpacity = Self.scrimMax }
                }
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

    /// 下へのスワイプ中の枠。大きさは変えずに下へ動く（縮むのは指を離して閉じるときから）。
    /// 横と、引き始めより上へは動かさない（枠の外に黒いすき間を出さない）。
    private var dragCardRect: CGRect {
        fullCardRect.offsetBy(dx: 0, dy: dragDrop)
    }

    /// 指で下げている枠の下がり幅。`dragFollowLimit` までは指と同じだけ動き、その先はだんだん重くなって
    /// `dragDropLimit` を超えない。閉じるかどうかは指の下がり幅で決める（`StoryViewer`）。
    private var dragDrop: CGFloat {
        let drag = max(dismissDrag.height, 0)
        guard drag > Self.dragFollowLimit else { return drag }
        let room = Self.dragDropLimit - Self.dragFollowLimit
        return Self.dragFollowLimit + room * (1 - exp(-(drag - Self.dragFollowLimit) / room))
    }

    private static let dragFollowLimit: CGFloat = 80
    private static let dragDropLimit: CGFloat = 130

    private var currentCardRect: CGRect {
        if let cardRect { return cardRect }
        return dismissDrag == .zero ? fullCardRect : dragCardRect
    }

    private var currentCardCorner: CGFloat {
        if cardRect != nil { return cardCorner }
        // 下げ始めから角を丸くする（指と同じだけ動く範囲の終わりで最大）。
        return min(1, dragDrop / Self.dragFollowLimit) * 22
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

    /// `card` と同じ大きさで、見出しのアイコンがホームの丸（`icon`）に重なる枠。
    private func landingCardRect(_ card: CGRect, icon: CGRect?) -> CGRect {
        guard let icon else { return card }
        let full = fullCardRect
        let scale = card.width / max(full.width, 1)
        // `headerIconFrame` はストーリーの座標。全画面の枠の左上からの位置へ直す。
        let headerX = headerIconFrame.midX + screenInsets.leading
        let headerY = headerIconFrame.midY + screenInsets.top
        return CGRect(
            x: icon.midX - headerX * scale, y: icon.midY - headerY * scale,
            width: card.width, height: card.height)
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
            // 下げている間、ストーリーは透けず、後ろは黒い幕のまま（ホームは閉じ始めてから見せる）。
            dismissDrag = translation
        } else {
            // 下げ足りなかったので、全画面へ戻す。アイコンは見出しに付いたまま一緒に戻る。
            withAnimation(.smooth(duration: 0.15)) {
                dismissDrag = .zero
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
        let image = iconImageFrame(source: story.source, code: current.code)
        // 丸があるときは、縮み切った枠の見出しのアイコンが丸に重なる位置へ縮める。アイコンは枠の角に付いたまま丸に着き、
        // 下げて離した枠が丸へ向かうときに上へ跳ね返らない（Instagram の閉じ方に合わせる）。
        let target =
            iconCardRect(source: story.source, code: current.code).map { landingCardRect($0, icon: image) }
            ?? fallbackCardRect(scale: 0.14)
        isClosing = true
        // 指で下げた位置を起点に固定してから縮める（いったん全画面へ戻さない）。
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            cardCorner = currentCardCorner
            cardRect = currentCardRect
            dismissDrag = .zero
            // 縮み始めと同時に透け始め、アイコンがホームの丸に着くときに消える（縮む動きに合わせて透ける）。
            // 途中まで濃いままにすると、消えるまでが長く見える。
            let full = fullCardRect.width
            let end = target.width / max(full, 1)
            closeFade = StoryCardFrame.Fade(upper: currentCardRect.width / max(full, 1), lower: end)
            // 後ろの黒い幕は縮み始めと同時に薄くなり、枠が縮み切る少し前に消える。時間で薄くすると、
            // 薄くなり切る前に閉じ終わって、一覧が 1 コマで明るくなる。
            scrimFade = StoryCardFrame.Fade(
                upper: currentCardRect.width / max(full, 1), lower: end + 0.1)
            // 見出しのアイコンはストーリーから離れず、縮んでいくストーリーと同じ動きで、同時にホームのアイコンの位置へ入る。
            hero = image.map { StoryHero(company: current, from: $0) }
            heroProgress = 1
        }
        let duration = reduceMotion ? 0.01 : Self.closeDuration
        // 一定の速さで縮める。出だしの速い動きにすると、下の段の丸へ閉じるときに枠が 1 コマで大きく飛ぶ。
        let shrink: Animation = .linear(duration: duration)
        // ストーリーは縮んでいき、最後に透明になる。アイコンだけは透けない。
        withAnimation(shrink) {
            cardRect = target
            // 丸くしすぎると、角に付いたアイコンが枠の外に浮いて見える。
            cardCorner = min(target.width / 2, 12)
            heroProgress = 0
        } completion: {
            // 縮み切った絵が画面に出てから片付ける。すぐ片付けると、片付けで画面の更新が止まる間（約 3 コマ）、
            // アイコンがホームの丸の少し手前に残り、そのあと丸へ跳んで見える。
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeSettle) {
                finishClosing()
            }
        }
    }

    private static let closeSettle: TimeInterval = 0.05

    /// 閉じ終わったストーリーを片付ける。
    private func finishClosing() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            story = nil
            hero = nil
            heroProgress = 1
            cardRect = nil
            cardCorner = 0
            cardOpacity = 1
            scrimOpacity = 0
            closeFade = nil
            scrimFade = nil
            isClosing = false
        }
        storyCompany = nil
        // 見終わった（既読になった）会社をレールの後ろへ。
        withAnimation(.snappy(duration: 0.3)) { rebuildRail() }
    }

    // MARK: - 並べ替え

    private func gestureBegan(_ point: CGPoint) {
        guard draggingCode == nil, !isSettling, story == nil, !searchPresented else { return }
        guard let item = watched.first(where: { tileFrames[$0.code]?.contains(point) == true }),
            let frame = tileFrames[item.code]
        else { return }
        ListHaptics.lift()
        floatingCompany = CompanyRef(item)
        floatingUnreadKind = read.unreadKind(code: item.code, in: feed.items)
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

        let overTrash = !trashFrame.isEmpty && trashFrame.insetBy(dx: -8, dy: -8).contains(point)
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
            StoryAvatarTile(
                company: company, unreadKind: floatingUnreadKind, caption: company.code, size: gridSize)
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
/// 候補を選ぶと候補の並び順のままストーリーを開き、左右のスワイプで前後の候補へ移れる。
/// 最近見た会社は、選んだ 1 社だけを開く。
private struct StorySearchView: View {
    var onSelect: ([CompanyRef], Int) -> Void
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
                            Text("会社名・コード・キーワードを入れてください")
                                .font(.footnote)
                                .foregroundStyle(Theme.textMuted)
                        }
                    } else {
                        Section {
                            ForEach(history) { company in row(company) { onSelect([company], 0) } }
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
                        ForEach(results) { hit in
                            row(CompanyRef(hit)) {
                                let index = results.firstIndex { $0.id == hit.id } ?? 0
                                onSelect(results.map(CompanyRef.init), index)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            // スクロールを始めたらキーボードを閉じて、検索バーを下へ収める。`.immediately` は一瞬で消えて見えるので、
            // エンターと同じくフォーカスを外して OS の閉じる動きに任せる。`.interactively` は指が届くまで閉じない。
            .scrollDismissesKeyboard(.never)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting, focused { focused = false }
            }
            // 下に帯を作らず、一覧を検索バーとバツの後ろまで続ける（ホームの検索ボタンと同じ）。末尾の余白は自動で空く。
            .safeAreaInset(edge: .bottom, spacing: 0) { searchBar }
        }
        .background(Theme.shell.ignoresSafeArea())
        .onAppear {
            history = CompanyHistory.load()
            focused = true
        }
        .onChange(of: query) { _, newValue in
            // 開いた会社から戻ったあとに入力を消したときも、今の履歴を出す。
            if newValue.isEmpty { history = CompanyHistory.load() }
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

    private func row(_ company: CompanyRef, select: @escaping () -> Void) -> some View {
        Button {
            // キーボードを出したままストーリーを開くと、キーボードの分で下の余白が揺れ、カードの
            // 「収まるか」の判定とレイアウトが繰り返されて固まる（2026-12-17 ニデック）。先に閉じる。
            focused = false
            select()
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
                TextField("会社名・コード・キーワード", text: $query)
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
    /// 枠の幅の比（全画面に対する）が `upper` から `lower` へ縮む間に、不透明から透明になる。
    struct Fade: Equatable {
        var upper: CGFloat
        var lower: CGFloat
    }

    var rect: CGRect
    var corner: CGFloat
    var screen: CGRect
    var insets: EdgeInsets
    var fade: Fade? = nil
    /// 後ろの黒い幕の濃さ。
    var scrim: Double = 0
    var scrimFade: Fade? = nil
    var hero: StoryHero? = nil
    /// 全画面のときの見出しのアイコン（グローバル座標）。
    var heroHeader: CGRect = .zero
    /// 移るアイコンの進み具合。0 はホームのアイコンの位置、1 はストーリーの見出しの位置。
    var heroProgress: CGFloat = 1
    /// `true`（閉じるとき）は、アイコンを枠の見出しの位置に付けたまま、大きさだけを丸のアイコンへ変える。
    var heroSticksToCard = false
    var heroIcon: CompanyIcon? = nil

    var animatableData:
        AnimatablePair<
            AnimatablePair<CGFloat, CGFloat>,
            AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>
        >
    {
        get {
            AnimatablePair(
                AnimatablePair(rect.midX, rect.midY),
                AnimatablePair(AnimatablePair(rect.width, rect.height), AnimatablePair(corner, heroProgress)))
        }
        set {
            let width = newValue.second.first.first
            let height = newValue.second.first.second
            rect = CGRect(
                x: newValue.first.first - width / 2, y: newValue.first.second - height / 2,
                width: width, height: height)
            corner = newValue.second.second.first
            heroProgress = newValue.second.second.second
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
            .opacity(Self.opacity(fade, scale: scale))
            .background {
                Color.black
                    .frame(width: full.width, height: full.height)
                    .position(x: full.midX - screen.minX, y: full.midY - screen.minY)
                    .opacity(scrim * Self.opacity(scrimFade, scale: scale))
                    .allowsHitTesting(false)
            }
            .overlay {
                if let hero {
                    heroView(hero, full: full, scale: scale)
                        .allowsHitTesting(false)
                        .transition(.identity)
                }
            }
    }

    /// ホームのアイコンと、枠に合わせて写した見出しのアイコンの間のアイコン。
    private func heroView(_ hero: StoryHero, full: CGRect, scale: CGFloat) -> some View {
        let headerX = rect.minX + (heroHeader.midX - full.minX) * scale
        let headerY = rect.minY + (heroHeader.midY - full.minY) * scale
        let headerSize = heroHeader.width * scale
        // 閉じるときは位置は枠の見出し、大きさは丸のアイコンへ一定の速さで変える（枠と一緒には小さくしない）。
        // 開くときは丸の位置と見出しの位置の間を移る。
        let weight = heroSticksToCard ? 1 : heroProgress
        let x = hero.from.midX + (headerX - hero.from.midX) * weight
        let y = hero.from.midY + (headerY - hero.from.midY) * weight
        let size =
            heroSticksToCard
            ? hero.from.width + (heroHeader.width - hero.from.width) * heroProgress
            : hero.from.width + (headerSize - hero.from.width) * heroProgress
        let base = max(hero.from.width, heroHeader.width, 1)
        return StoryCompanyIcon(company: hero.company, size: base, preloaded: heroIcon)
            .scaleEffect(size / base)
            .position(x: x - screen.minX, y: y - screen.minY)
    }

    private static func opacity(_ fade: Fade?, scale: CGFloat) -> Double {
        guard let fade, fade.upper > fade.lower else { return 1 }
        let value = (scale - fade.lower) / (fade.upper - fade.lower)
        return Double(min(max(value, 0), 1))
    }
}

/// 開閉の間、ホームとストーリーの見出しの間を移る会社アイコン。
private struct StoryHero {
    var company: CompanyRef
    /// ホームのアイコン（縁の内側の丸）の画面上の位置。
    var from: CGRect
}
