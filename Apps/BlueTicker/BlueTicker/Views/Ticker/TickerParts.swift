import SwiftUI

/// 画面上部に出す短いお知らせ（ブックマーク押下の結果など）。押すたびに id を変え、表示時間を数え直す。
struct WatchToast: Equatable {
    var message: String
    var symbol: String
    var id = UUID()

    init(message: String, symbol: String) {
        self.message = message
        self.symbol = symbol
    }

    /// 表示する秒数。長い文言は読み切れるよう長めに出す（2〜4 秒）。
    var displaySeconds: Double {
        min(4, max(2, Double(message.count) / 10))
    }

    init(added: Bool) {
        self.init(
            message: added ? "この銘柄をリストに追加しました" : "この銘柄をリストから削除しました",
            symbol: added ? "bookmark.fill" : "bookmark.slash")
    }
}

/// 画面上部にお知らせを出す。ストーリーと大画面の銘柄面が用意する。nil（既定）のときは出さない。
private struct ShowScreenToastKey: EnvironmentKey {
    static let defaultValue: (@MainActor (WatchToast) -> Void)? = nil
}

extension EnvironmentValues {
    var showScreenToast: (@MainActor (WatchToast) -> Void)? {
        get { self[ShowScreenToastKey.self] }
        set { self[ShowScreenToastKey.self] = newValue }
    }
}

/// 画面上部のお知らせを出す土台。`toast` が入ると上から出し、文言の長さに応じて 2〜4 秒で消す。
struct ScreenToastHost: ViewModifier {
    @Binding var toast: WatchToast?
    var topPadding: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let toast {
                    WatchToastView(toast: toast)
                        .padding(.horizontal, Theme.cardContentInset)
                        .padding(.top, topPadding)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .id(toast.id)
                        .allowsHitTesting(false)
                        .task {
                            try? await Task.sleep(for: .seconds(toast.displaySeconds))
                            guard !Task.isCancelled else { return }
                            withAnimation(.easeInOut(duration: 0.25)) { self.toast = nil }
                        }
                }
            }
            .environment(\.showScreenToast, { newToast in
                withAnimation(.spring(duration: 0.35)) { toast = newToast }
                AccessibilityNotification.Announcement(AttributedString(newToast.message)).post()
            })
    }
}

struct WatchToastView: View {
    var toast: WatchToast

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.symbol)
                .font(.title3)
            // 文言は途中で切らず、必要な行数で全文を出す。
            Text(toast.message)
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct TickerStubView: View {
    var title: String
    var detail: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textMuted)
            }
            .padding(Theme.cardContentInset)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .bltCardScroll()
    }
}

/// ナビバーの中央に置く銘柄の見出し。アイコン・社名・コード/業種。幅が足りなければ社名の末尾を省略する。
struct CompanyBarTitle: View {
    var company: CompanyRef

    var body: some View {
        HStack(spacing: 8) {
            CompanyIconView(company, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.displayName(company.name, fallback: company.code))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(company.sector.isEmpty ? company.code : "\(company.code) · \(company.sector)")
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 会社の Overview（最大 5 行）。ストーリーの上に常に出す。
struct CompanyInlineHeader: View {
    var overview: String?

    var body: some View {
        if let overview {
            FillWidth { JustifiedOverviewText(text: overview) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
    }
}
