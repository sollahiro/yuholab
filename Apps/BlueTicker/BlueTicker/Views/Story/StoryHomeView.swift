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
    /// ストーリーの画面上の位置。閉じるときの縮み先の計算に使う。
    @State private var viewerFrame: CGRect = .zero
    /// ストーリーの背景は安全領域の外まで塗る。縮めるときの切り抜きもそこから始める。
    @State private var viewerInsets = EdgeInsets()
    /// 閉じるとき、ストーリーが縮んで戻る先（アイコンの位置）。nil のあいだは全画面。
    @State private var closingTarget: CGRect?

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
            if let story {
                StoryViewer(
                    session: story,
                    feedItems: feed.items,
                    read: read,
                    onCurrentChange: { storyCompany = $0 },
                    onClose: closeStory
                )
                .id(story.id)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { viewerFrame = $0 }
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { viewerInsets = $0 }
                .modifier(StoryShrink(target: closingTarget, viewer: viewerFrame, insets: viewerInsets))
                .allowsHitTesting(closingTarget == nil)
                // 閉じるときは縮んでアイコンに重なってから消す。消える瞬間は動かさない。
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94)), removal: .identity))
                .zIndex(2)
            }
        }
        .animation(.snappy(duration: 0.28), value: story?.id)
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
                                onIconFrame: iconFrameRecorder(.rail, code: item.code)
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
                        onIconFrame: iconFrameRecorder(.list, code: item.code)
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
        guard companies.indices.contains(index) else { return }
        storyCompany = companies[index]
        story = StorySession(companies: companies, index: index, source: source)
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

    /// 閉じる。見ていた会社のアイコン（開いた場所のレールかリスト）へ縮んで戻ってから消す。
    /// アイコンが画面に無いとき（検索から開いた・スクロールで外れた）は、画面の中央へ縮める。
    private func closeStory() {
        guard let story, closingTarget == nil else { return }
        let viewer = viewerFrame.isEmpty ? CGRect(origin: .zero, size: CGSize(width: 390, height: 844)) : viewerFrame
        let current = storyCompany ?? story.companies[min(max(story.index, 0), story.companies.count - 1)]
        var target: CGRect?
        if story.source != .other, let frame = iconFrames.frame(source: story.source, code: current.code),
            viewer.insetBy(dx: -1, dy: -1).contains(CGPoint(x: frame.midX, y: frame.midY))
        {
            target = frame
        }
        let fallbackSide = viewer.width * 0.18
        let resolved =
            target
            ?? CGRect(
                x: viewer.midX - fallbackSide / 2, y: viewer.midY - fallbackSide / 2,
                width: fallbackSide, height: fallbackSide)
        let duration = reduceMotion ? 0.01 : 0.34
        withAnimation(.smooth(duration: duration)) {
            closingTarget = resolved
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.story = nil
                closingTarget = nil
            }
            storyCompany = nil
            // 見終わった（既読になった）会社をレールの後ろへ。
            withAnimation(.snappy(duration: 0.3)) { rebuildRail() }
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

/// ストーリーを閉じるときの縮み。全画面から、角を丸めながら縦を幅に詰めて丸にし、アイコンの位置と大きさへ寄せる。
/// 透明にはしない（フェードで消さず、アイコンに戻る動きに見せる）。
private struct StoryShrink: ViewModifier, Animatable {
    var progress: CGFloat
    var target: CGRect
    var viewer: CGRect
    var insets: EdgeInsets

    init(target: CGRect?, viewer: CGRect, insets: EdgeInsets) {
        progress = target == nil ? 0 : 1
        self.target = target ?? .zero
        self.viewer = viewer
        self.insets = insets
    }

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let width = max(viewer.width, 1)
        let height = max(viewer.height, 1)
        let side = target.isEmpty ? width : target.width
        let remaining = 1 - progress
        // 安全領域の外まで塗った背景も含めた矩形から、幅いっぱいの丸へ詰める（ストーリー側の座標）。
        let maskWidth = width + (insets.leading + insets.trailing) * remaining
        let fullHeight = height + insets.top + insets.bottom
        let maskHeight = fullHeight + (width - fullHeight) * progress
        let maskShiftX = (insets.trailing - insets.leading) / 2 * remaining
        let maskShiftY = (insets.bottom - insets.top) / 2 * remaining
        let corner = (width / 2) * progress
        let scale = 1 + (side / width - 1) * progress
        let dx = target.isEmpty ? 0 : (target.midX - viewer.midX) * progress
        let dy = target.isEmpty ? 0 : (target.midY - viewer.midY) * progress
        // 閉じていないとき（progress 0）も同じ形で付けておく。付け外しすると中のストーリーが作り直される。
        content
            .mask {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .frame(width: maskWidth, height: maskHeight)
                    .offset(x: maskShiftX, y: maskShiftY)
                    .frame(width: width, height: height)
            }
            .scaleEffect(scale)
            .offset(x: dx, y: dy)
    }
}
