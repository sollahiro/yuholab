import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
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
                // 大画面はタブの無い 1 画面。左に検索とリスト、右にフィード。会社を開くと全面の会社画面。
                RegularHomeView(model: large, feed: feedSession, query: $searchQuery)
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
                // 開く: ストーリーで見ていた会社を出す。
                large.unfold(showing: story == nil ? nil : storyCompany)
                story = nil
                storyCompany = nil
            } else {
                // 閉じる: 内側で開いていた会社のストーリーを開く。
                if let company = large.fold() {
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

    /// 大画面は縦横とも regular のとき（iPhone Duo を開いた内側）。横向きの大きい iPhone は幅が regular でも高さが足りないので、含めない。
    private var isRegular: Bool { horizontalSizeClass == .regular && verticalSizeClass == .regular }
}
