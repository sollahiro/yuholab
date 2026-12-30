import SwiftData
import SwiftUI

/// 大画面のリスト。左に「追加した会社」。行を選ぶと会社画面が全面に出る。
struct RegularListView: View {
    @Bindable var model: LargeScreenModel
    @Query(sort: \WatchedCompany.sortOrder) private var watched: [WatchedCompany]
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Group {
            if model.list.company != nil {
                RegularCompanyView(model: model, tab: 1)
            } else {
                AdaptiveSplit(fallbackWidth: 300) {
                    leftList
                } secondary: {
                    ContentUnavailableView(
                        "会社を選んでください", systemImage: "list.bullet",
                        description: Text("左のリストから選ぶと、ここに分析が出ます。"))
                }
            }
        }
        .standardTopInset()
        .background(Theme.shell.ignoresSafeArea())
    }

    private var leftList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("追加した会社")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.textMuted)
                .padding(.horizontal, Theme.cardContentInset)
                .padding(.top, 14)
                .padding(.bottom, 8)
            if watched.isEmpty {
                Text("会社の画面から追加できます。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .padding(.horizontal, Theme.cardContentInset)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(watched) { item in
                        let company = CompanyRef(item)
                        Button {
                            model.open(company, tab: 1)
                        } label: {
                            HStack(spacing: 10) {
                                CompanyIconView(company, size: 34)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(Format.displayName(company.name, fallback: company.code))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    Text(company.code)
                                        .font(.caption)
                                        .foregroundStyle(Theme.textMuted)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 7)
                            .padding(.horizontal, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, Theme.cardContentInset)
                        .contextMenu {
                            Button("リストから削除", systemImage: "bookmark.slash", role: .destructive) {
                                modelContext.delete(item)
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }
}
