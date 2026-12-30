import SwiftData
import SwiftUI

/// 大画面のホーム。左に常設の検索（未入力は履歴、入力中は候補）、右に更新フィード。
/// 行を選ぶと会社画面が全面に出て、✕ でこの画面に戻る。
struct RegularHomeView: View {
    @Bindable var model: LargeScreenModel
    @Bindable var feed: FeedSession
    @Binding var query: String

    var body: some View {
        Group {
            if model.home.company != nil {
                RegularCompanyView(model: model, tab: 0)
            } else {
                AdaptiveSplit(fallbackWidth: 300) {
                    CompanySearchPanel(query: $query, selectedCode: nil) { company in
                        model.open(company, tab: 0)
                    }
                } secondary: {
                    FeedListPane(feed: feed) { company in model.open(company, tab: 0) }
                }
            }
        }
        .standardTopInset()
        .background(Theme.shell.ignoresSafeArea())
        .task { await feed.refresh() }
    }
}
