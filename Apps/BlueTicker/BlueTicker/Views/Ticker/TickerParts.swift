import SwiftUI

/// ブックマーク押下の結果。押すたびに id を変え、表示時間を数え直す。
struct WatchToast: Equatable {
    var added: Bool
    var id = UUID()

    var message: String {
        added ? "この銘柄をリストに追加しました" : "この銘柄をリストから削除しました"
    }

    var symbol: String {
        added ? "bookmark.fill" : "bookmark.slash"
    }
}

struct WatchToastView: View {
    var toast: WatchToast

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.symbol)
                .font(.title3)
            Text(toast.message)
                .font(.body.weight(.semibold))
                .lineLimit(2)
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
