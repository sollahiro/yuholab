import SwiftUI
import UIKit

/// Top feed（公開 RSS）。端末に保存済みの分をすぐ出し、裏で条件付き GET で再検証する。
/// ProgressView は保存が無い初回の取得中だけ。保存も取得結果も無ければセクションごと出さない。
@MainActor
@Observable
final class FeedSession {
    private(set) var items: [FeedRSS.Item] = []
    /// 保存が無いまま取得している間だけ `true`。
    private(set) var isFirstLoading = false
    private var restored = false
    private var hasSaved = false
    private var refreshing = false

    var showsSection: Bool { !items.isEmpty || isFirstLoading }

    /// 名称検索の表示時とフォアグラウンド復帰時に呼ぶ。再検証の間隔は `FeedRSSStore` が決める。
    /// 同時に呼ばれたら後の呼び出しは何もしない。
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer {
            refreshing = false
            isFirstLoading = false
        }
        let store = FeedRSSStore.shared
        if !restored {
            restored = true
            if let cached = await store.cachedItems() {
                items = cached
                hasSaved = true
            }
        }
        guard await store.needsRevalidation() else { return }
        isFirstLoading = !hasSaved
        if let fresh = await store.revalidate() {
            items = fresh
            hasSaved = true
        }
    }
}
