import SwiftUI

/// 大画面の検索。常設の検索バーと、未入力なら履歴・入力中なら候補。行は `onSelect` で返す（画面遷移はしない）。
struct CompanySearchPanel: View {
    @Binding var query: String
    var selectedCode: String?
    /// 候補に出さない会社（2 社比較の、もう片側の会社）。
    var excludedCode: String? = nil
    var onSelect: (CompanyRef) -> Void

    @State private var history: [CompanyRef] = []
    @State private var results: [CompanyHit] = []
    @State private var errorMessage: String?
    @State private var isSearching = false
    @State private var task: Task<Void, Never>?
    @State private var generation = 0

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if trimmed.isEmpty {
                        sectionTitle("最近見た会社")
                        if history.isEmpty {
                            Text("見た会社がここに並びます")
                                .font(.footnote)
                                .foregroundStyle(Theme.textMuted)
                                .padding(.horizontal, Theme.cardContentInset)
                        }
                        ForEach(history.filter { $0.code != excludedCode }) { row($0) }
                    } else {
                        if isSearching && results.isEmpty && errorMessage == nil {
                            ProgressView().padding(16)
                        }
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(Theme.textMuted)
                                .padding(.horizontal, Theme.cardContentInset)
                        }
                        ForEach(results.map { CompanyRef($0) }.filter { $0.code != excludedCode }) { row($0) }
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .onAppear { history = CompanyHistory.load() }
        .onChange(of: query) { _, value in schedule(value, debounce: .milliseconds(280)) }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.textMuted)
                .accessibilityHidden(true)
            TextField("会社名・コード・キーワード", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(Theme.text)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("クリア")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.shell, in: Capsule())
        .padding(.horizontal, Theme.cardContentInset)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, Theme.cardContentInset)
            .padding(.vertical, 6)
    }

    private func row(_ company: CompanyRef) -> some View {
        Button {
            onSelect(company)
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
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(company.code == selectedCode ? Theme.accent.opacity(0.18) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Theme.cardContentInset)
    }

    private func schedule(_ raw: String, debounce: Duration) {
        task?.cancel()
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1
        let current = generation
        if text.isEmpty {
            results = []
            errorMessage = nil
            isSearching = false
            task = nil
            return
        }
        task = Task {
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await run(text, generation: current)
        }
    }

    private func run(_ text: String, generation current: Int) async {
        guard current == generation else { return }
        isSearching = true
        defer { if current == generation { isSearching = false } }
        do {
            let hits = try await APIClient.shared.searchCompanies(query: text)
            guard current == generation, !Task.isCancelled else { return }
            results = hits
            errorMessage = hits.isEmpty ? "該当する会社はありません" : nil
        } catch is CancellationError {
            return
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            results = []
            errorMessage = error.localizedDescription
        }
    }
}
