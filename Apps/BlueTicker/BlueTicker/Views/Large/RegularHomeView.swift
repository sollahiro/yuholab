import SwiftData
import SwiftUI

/// 大画面のホーム。左に常設の検索（未入力は履歴、入力中は候補）、右に iPhone と同じホーム（最近の有報とリストの丸いアイコン）。
/// 会社を選ぶと会社画面が全面に出て、✕ でこの画面に戻る。
struct RegularHomeView: View {
    @Bindable var model: LargeScreenModel
    @Bindable var feed: FeedSession
    @Binding var query: String

    var body: some View {
        Group {
            if model.pane.company != nil {
                RegularCompanyView(model: model)
            } else {
                AdaptiveSplit(fallbackWidth: 300) {
                    CompanySearchPanel(query: $query, selectedCode: nil) { company in
                        model.open(company)
                    }
                } secondary: {
                    StoryHomeView(
                        feed: feed, story: .constant(nil), storyCompany: .constant(nil),
                        onOpenCompany: { model.open($0) })
                }
            }
        }
        .standardTopInset()
        .background(Theme.shell.ignoresSafeArea())
        .task { await feed.refresh() }
    }
}
