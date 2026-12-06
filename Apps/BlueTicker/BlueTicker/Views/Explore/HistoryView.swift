import Foundation
import SwiftUI

enum CompanyHistory {
    private static let key = "blt.company.history"
    private static let limit = 30

    static func load() -> [CompanyRef] {
        guard let data = UserDefaults.standard.data(forKey: key),
            let items = try? JSONDecoder().decode([CompanyRef].self, from: data)
        else {
            return []
        }
        return items
    }

    static func record(_ company: CompanyRef) {
        var items = load().filter { $0.code != company.code }
        items.insert(company, at: 0)
        if items.count > limit {
            items = Array(items.prefix(limit))
        }
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// 検索バーが空のときに `List` の中へ置く、最近調べた企業（旧: 条件プリセット一覧の置き換え）。
struct SearchHistorySection: View {
    @State private var history: [CompanyRef] = []

    var body: some View {
        Section {
            if history.isEmpty {
                Text("調べた企業がここに並びます")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
            } else {
                ForEach(history) { company in
                    NavigationLink(value: company) {
                        CompanyRowView(company: company)
                    }
                }
            }
        } header: {
            Text("最近あなたが調べた企業")
                .foregroundStyle(Theme.textMuted)
                .textCase(nil)
        }
        .onAppear { history = CompanyHistory.load() }
    }
}
