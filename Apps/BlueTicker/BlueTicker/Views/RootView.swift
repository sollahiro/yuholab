import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var tab = 0
    @State private var searchPath = NavigationPath()
    @State private var listPath = NavigationPath()
    @State private var searchQuery = ""
    /// 選択中のホームタブをもう一度押した回数。押すたびに TopView が検索（入力と候補）を解除する。
    @State private var homeReselect = 0
    @State private var feedSession = FeedSession()
    /// 大画面（regular 幅）の状態。開閉・回転でサイズクラスが変わっても失わないよう、ここで持つ。
    @State private var large = LargeScreenModel()
    /// ツールバー・タブバーが側面にあるか（ウィンドウ全体の safe area の左右差で決める）。
    @State private var hasSideControls = false
    @Query(sort: \WatchedCompany.sortOrder) private var watched: [WatchedCompany]

    var body: some View {
        TabView(selection: tabSelection) {
            homeTab
                .tabItem { Label("ホーム", systemImage: "house") }
                .tag(0)

            listTab
                .tabItem { Label("リスト", systemImage: "list.bullet") }
                .tag(1)
        }
        .environment(\.hasSideControls, hasSideControls)
        .onGeometryChange(for: Bool.self) { SideControls.isPresent($0.safeAreaInsets) } action: { hasSideControls = $0 }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .toolbarBackground(.hidden, for: .tabBar)
        // 下へスクロールするとタブバーを丸く縮めて端へ寄せる。画面ごとに切り替えると、
        // 戻り終わりで縮んだバーがアニメーションなしで戻るので、全画面で同じにする。
        .tabBarMinimizeBehavior(.onScrollDown)
        .task(id: watched.map(\.code).joined(separator: ",")) {
            let codes = Array(Set(watched.map(\.code)))
            // 銘柄面など interactive GET を先に出す。先読みは 429 で止めて間引く。
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await APIClient.shared.prefetchAnalysis(codes: codes)
        }
        .onChange(of: isRegular) { _, regular in
            // 開く: 外側で開いていた画面に対応する内側の画面へ。閉じる: 内側の画面に対応する外側の画面へ。
            if regular {
                large.adoptCompact()
                // 外側の経路は引き継ぎ済み。古い経路を残すと、次に閉じたとき compact の NavigationStack が
                // 古い経路を持ったまま作られ、あとから経路を差し替えて「戻る」が効かなくなる。
                searchPath = NavigationPath()
                listPath = NavigationPath()
            } else {
                large.prepareForCompact()
                let search = large.compactCompany[0]
                let list = large.compactCompany[1]
                // compact の NavigationStack が作られたあとで積む（作成と同じ更新で経路を入れると、
                // path と画面の履歴がずれて戻れなくなることがある）。
                Task { @MainActor in
                    await Task.yield()
                    guard !isRegular else { return }
                    searchPath = Self.path(for: search)
                    listPath = Self.path(for: list)
                }
            }
        }
        .onChange(of: searchPath.count) { _, count in
            if count == 0 { large.compactCompany[0] = nil }
        }
        .onChange(of: listPath.count) { _, count in
            if count == 0 { large.compactCompany[1] = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            // フォアグラウンド復帰でも、前回の取得から 1 時間を過ぎていれば RSS を再検証する。
            guard phase == .active else { return }
            Task { await feedSession.refresh() }
        }
    }

    private var isRegular: Bool { horizontalSizeClass == .regular }

    /// 選択中のタブをもう一度押すと、同じ値で setter が呼ばれる（onChange では拾えない）。
    /// ホームでそれが起きたら検索を解除する。銘柄画面を開いていたときの「ルートへ戻る」はシステムが行う。
    private var tabSelection: Binding<Int> {
        Binding {
            tab
        } set: { newValue in
            if newValue == tab, newValue == 0, !isRegular {
                homeReselect += 1
            }
            tab = newValue
        }
    }

    private static func path(for company: CompanyRef?) -> NavigationPath {
        company.map { NavigationPath([$0]) } ?? NavigationPath()
    }

    @ViewBuilder
    private var homeTab: some View {
        if isRegular {
            RegularHomeView(model: large, feed: feedSession, query: $searchQuery)
        } else {
            NavigationStack(path: $searchPath) {
                TopView(query: $searchQuery, feed: feedSession, resetToken: homeReselect)
                    .readableWidth()
                    .navigationDestination(for: CompanyRef.self) { ticker($0, tab: 0) }
            }
            .toolbarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private var listTab: some View {
        if isRegular {
            RegularListView(model: large)
        } else {
            NavigationStack(path: $listPath) {
                WatchlistView(path: $listPath)
                    .readableWidth()
                    .navigationDestination(for: CompanyRef.self) { ticker($0, tab: 1) }
            }
            .toolbarTitleDisplayMode(.inline)
        }
    }

    private func ticker(_ company: CompanyRef, tab: Int) -> some View {
        TickerView(company: company)
            .readableWidth()
            .onAppear {
                large.compactCompany[tab] = company
            }
    }
}
