import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var tab = 0
    @State private var searchQuery = ""
    @State private var feedSession = FeedSession()
    /// 大画面（regular 幅）の状態。開閉・回転でサイズクラスが変わっても失わないよう、ここで持つ。
    @State private var large = LargeScreenModel()
    /// iPhone（compact 幅）のホームで開いているストーリーと、表示中の会社。
    @State private var story: StorySession?
    @State private var storyCompany: CompanyRef?
    /// ツールバー・タブバーが側面にあるか（ウィンドウ全体の safe area の左右差で決める）。
    @State private var hasSideControls = false
    @Query(sort: \WatchedCompany.sortOrder) private var watched: [WatchedCompany]

    var body: some View {
        Group {
            if isRegular {
                regularTabs
            } else {
                // iPhone はタブバーの無い 1 画面（最近の有報のレール・リスト・下の検索）。
                StoryHomeView(feed: feedSession, story: $story, storyCompany: $storyCompany)
            }
        }
        .environment(\.hasSideControls, hasSideControls)
        .onGeometryChange(for: Bool.self) { SideControls.isPresent($0.safeAreaInsets) } action: { hasSideControls = $0 }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .task(id: watched.map(\.code).joined(separator: ",")) {
            let codes = Array(Set(watched.map(\.code)))
            // 銘柄面など interactive GET を先に出す。先読みは 429 で止めて間引く。
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await APIClient.shared.prefetchAnalysis(codes: codes)
        }
        .onChange(of: isRegular) { _, regular in
            if regular {
                // 開く: ストーリーで見ていた会社をホームの右ペインへ。
                large.compactCompany = [:]
                if story != nil, let storyCompany {
                    large.compactCompany[0] = storyCompany
                }
                story = nil
                storyCompany = nil
                large.adoptCompact()
            } else {
                // 閉じる: 内側で開いていた会社のストーリーを開く。
                large.prepareForCompact()
                if let company = large.compactCompany[0] ?? large.compactCompany[1] {
                    storyCompany = company
                    story = StorySession(companies: [company], index: 0)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // フォアグラウンド復帰でも、前回の取得から 1 時間を過ぎていれば RSS を再検証する。
            guard phase == .active else { return }
            Task { await feedSession.refresh() }
        }
    }

    private var isRegular: Bool { horizontalSizeClass == .regular }

    /// 大画面はタブ（ホーム・リスト）のまま。左に一覧、右に銘柄画面。
    private var regularTabs: some View {
        TabView(selection: $tab) {
            RegularHomeView(model: large, feed: feedSession, query: $searchQuery)
                .tabItem { Label("ホーム", systemImage: "house") }
                .tag(0)

            RegularListView(model: large)
                .tabItem { Label("リスト", systemImage: "list.bullet") }
                .tag(1)
        }
        .toolbarBackground(.hidden, for: .tabBar)
        // 下へスクロールするとタブバーを丸く縮めて端へ寄せる。
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}
