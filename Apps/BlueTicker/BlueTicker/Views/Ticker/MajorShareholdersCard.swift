import SwiftUI

/// 銘柄ページの「大株主」カード。有報に載る名義上の株主（開示された分だけ）を、
/// 集中度の要約・積み上げ棒・区分別の合計・一覧で出す。上場企業に名寄せできた相手はタップでその銘柄へ進む。
/// 取得は `GET /v1/companies/{code}/relations?type=major_shareholder`。区分はサーバーが返す（`major_shareholder.category`）。
struct MajorShareholdersCard: View {
    var code: String

    @State private var state: MajorShareholdersLoadState = .loading
    /// いま表示している株主の銘柄。株主から別の会社へ進んで戻ると `.task` がもう一度走るので、
    /// 同じ銘柄なら読み込み中に戻さず、表示したまま取り直す（カードが縮んで位置がずれないように）。
    @State private var shownCode: String?

    var body: some View {
        AnalysisCard(title: "株主構成") {
            holdersBody
        }
        .task(id: code) { await load() }
    }

    @ViewBuilder private var holdersBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state {
                case .loading:
                    ProgressView()
                        .tint(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 120)
                case .empty:
                    AnalysisNote(text: "開示株主の記載はありません")
                        .frame(minHeight: 60, alignment: .center)
                case .failed(let message):
                    AnalysisNote(text: message)
                        .frame(minHeight: 60, alignment: .center)
                case .loaded(let model):
                    MajorShareholdersContent(model: model)
                }
        }
    }

    private func load() async {
        if shownCode != code {
            state = .loading
            shownCode = code
        }
        do {
            let response = try await APIClient.shared.relations(
                code: code, type: "major_shareholder", limit: 100)
            let model = MajorShareholdersModel(items: response.relations)
            state = model.holders.isEmpty ? .empty : .loaded(model)
        } catch APIClientError.http(let status, _) where status == 404 {
            state = .empty
        } catch is CancellationError {
            return
        } catch {
            // 戻ったときの取り直しに失敗しても、表示中の株主は消さない。
            if case .loaded = state { return }
            state = .failed(error.localizedDescription)
        }
    }
}

// MARK: - モデル

enum MajorShareholdersLoadState {
    case loading
    case empty
    case failed(String)
    case loaded(MajorShareholdersModel)
}

/// 株主の区分。名前だけから決める（決定論。モデルは使わない）。誤りはある（例: 創業家の海外の資産管理会社は「外国」）。
enum MajorShareholderCategory: CaseIterable {
    case trust, foreign, insurer, securities, bank, employeeStock, corporation, person, other

    var title: String {
        switch self {
        case .trust: "信託口"
        case .foreign: "外国"
        case .insurer: "保険"
        case .securities: "証券"
        case .bank: "銀行"
        case .employeeStock: "持株会"
        case .corporation: "事業会社"
        case .person: "個人"
        case .other: "法人・その他"
        }
    }

    var color: Color {
        switch self {
        case .trust: Theme.accent
        case .foreign: Color(red: 0.66, green: 0.58, blue: 0.96)
        case .insurer: Theme.positive
        case .securities: Theme.improvingTint
        case .bank: Color(red: 0.36, green: 0.72, blue: 0.84)
        case .employeeStock: Color(red: 0.90, green: 0.70, blue: 0.30)
        case .corporation: Theme.growthTint
        case .person: Color(red: 0.95, green: 0.42, blue: 0.61)
        case .other: Color(red: 0.56, green: 0.58, blue: 0.61)
        }
    }

    /// サーバーの区分（`major_shareholder.category`）。決まらないとき・未知の値は「法人・その他」。
    init(serverValue: String?) {
        switch serverValue {
        case "trust": self = .trust
        case "foreign": self = .foreign
        case "insurer": self = .insurer
        case "securities": self = .securities
        case "bank": self = .bank
        case "employee_stock": self = .employeeStock
        case "corporation": self = .corporation
        case "person": self = .person
        default: self = .other
        }
    }
}

struct MajorShareholder: Identifiable {
    var id: Int
    var rank: Int
    var name: String
    /// 上場企業に名寄せできた相手。nil は非上場・未名寄せ（遷移しない）。
    var company: CompanyRef?
    /// 持株比率（%）。
    var percent: Double
    var category: MajorShareholderCategory
}

struct MajorShareholdersModel {
    var holders: [MajorShareholder]

    /// 開示された株主の合計（%）。
    var totalPercent: Double { holders.reduce(0) { $0 + $1.percent } }
    /// 開示されていない残りの株主（%）。
    var restPercent: Double { max(0, 100 - totalPercent) }

    /// 区分ごとの合計（大きい順）。
    var categoryTotals: [(category: MajorShareholderCategory, percent: Double)] {
        MajorShareholderCategory.allCases
            .map { category in
                (category, holders.filter { $0.category == category }.reduce(0) { $0 + $1.percent })
            }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .map { (category: $0.0, percent: $0.1) }
    }

    init(items: [CompanyRelationItem]) {
        let rows = items.enumerated()
            .filter { $0.element.type == "major_shareholder" }
            .compactMap { offset, item -> (Int, Int, CompanyRelationItem, Double)? in
                guard let ratio = item.majorShareholder?.ratio else { return nil }
                return (item.majorShareholder?.rank ?? Int.max, offset, item, ratio * 100)
            }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        holders = rows.enumerated().map { index, row in
            let item = row.2
            return MajorShareholder(
                id: index,
                rank: item.majorShareholder?.rank ?? index + 1,
                name: item.company?.name ?? item.nameRaw,
                company: item.company.map { CompanyRef(code: $0.code, name: $0.name, sector: "") },
                percent: row.3,
                category: MajorShareholderCategory(serverValue: item.majorShareholder?.category))
        }
    }
}

// MARK: - 表示

private struct MajorShareholdersContent: View {
    var model: MajorShareholdersModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShareholderBar(holders: model.holders)
                .frame(height: 22)
            HStack {
                HStack(spacing: 5) {
                    Text("開示株主\(model.holders.count)名")
                        .foregroundStyle(Theme.textMuted)
                    Text(Format.percent(model.totalPercent))
                        .foregroundStyle(Theme.text)
                        .fontWeight(.semibold)
                }
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Text("その他の株主")
                        .foregroundStyle(Theme.textMuted)
                    Text(Format.percent(model.restPercent))
                        .foregroundStyle(Theme.text)
                        .fontWeight(.semibold)
                }
            }
            .font(.caption2)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)],
                alignment: .leading, spacing: 6
            ) {
                ForEach(model.categoryTotals, id: \.category) { entry in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(entry.category.color)
                            .frame(width: 9, height: 9)
                        Text(entry.category.title)
                            .foregroundStyle(Theme.textMuted)
                        Text(Format.percent(entry.percent))
                            .foregroundStyle(Theme.text)
                            .fontWeight(.semibold)
                    }
                    .font(.caption2)
                }
            }
            VStack(spacing: 0) {
                ForEach(model.holders) { holder in
                    ShareholderRow(holder: holder)
                    if holder.id != model.holders.last?.id {
                        Divider().overlay(Theme.textMuted.opacity(0.25))
                    }
                }
            }
            AnalysisNote(
                text: "名義上の株主です。信託口・カストディは機関投資家の持分で、実質的な株主は分かりません。区分は名称と住所から自動で付けており、誤りがあります。開示株主は有報に記載された分で、記載のない株主は「その他の株主」にまとめています。")
        }
    }
}

/// 株主の持株比率を 1 本に積んだ棒。右の灰色は開示されていない残りの株主。
private struct ShareholderBar: View {
    var holders: [MajorShareholder]

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(holders) { holder in
                    Rectangle()
                        .fill(holder.category.color)
                        .frame(width: max(2, proxy.size.width * holder.percent / 100))
                }
                Spacer(minLength: 0)
            }
            .frame(width: proxy.size.width, alignment: .leading)
        }
        .background(Theme.idleTab.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// 大株主の事業会社をタップしたときの行き先。ストーリーでは、その会社のストーリーを開く。
/// nil（既定）のときは NavigationLink で銘柄ページへ進む。
private struct OpenCompanyActionKey: EnvironmentKey {
    static let defaultValue: (@MainActor (CompanyRef) -> Void)? = nil
}

extension EnvironmentValues {
    var openCompany: (@MainActor (CompanyRef) -> Void)? {
        get { self[OpenCompanyActionKey.self] }
        set { self[OpenCompanyActionKey.self] = newValue }
    }
}

private struct ShareholderRow: View {
    var holder: MajorShareholder
    @Environment(\.openCompany) private var openCompany

    var body: some View {
        if let company = holder.company, let openCompany {
            Button {
                openCompany(company)
            } label: {
                content(isLink: true)
            }
            .buttonStyle(.plain)
        } else if let company = holder.company {
            NavigationLink(value: company) {
                content(isLink: true)
            }
            .buttonStyle(.plain)
        } else {
            content(isLink: false)
                .accessibilityElement(children: .combine)
        }
    }

    private func content(isLink: Bool) -> some View {
        HStack(spacing: 10) {
            Text("\(holder.rank)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.textMuted)
                .frame(width: 18)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(holder.category.color)
                .frame(width: 9, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(Format.displayName(holder.name, fallback: holder.name))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(holder.company == nil ? Theme.textMuted : Theme.text)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(holder.category.title)
                    if let company = holder.company {
                        Text(company.code)
                    }
                }
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
            }
            Spacer(minLength: 8)
            Text(Format.percent(holder.percent, digits: 2))
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.text)
            if isLink {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textMuted.opacity(0.7))
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}
