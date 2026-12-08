import SwiftUI

/// 銘柄ページの「大株主」カード。有報に載る名義上の株主（開示された分だけ）を、
/// 集中度の要約・積み上げ棒・区分別の合計・一覧で出す。上場企業に名寄せできた相手はタップでその銘柄へ進む。
/// 取得は `GET /v1/companies/{code}/relations?type=major_shareholder`。区分はサーバーが返す（`major_shareholder.category`）。
struct MajorShareholdersCard: View {
    var code: String

    @State private var state: MajorShareholdersLoadState = .loading
    @State private var mode: ShareholdersMode = .holders
    @State private var held: HeldCompaniesState = .loading

    var body: some View {
        AnalysisCard(title: "株主構成") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("表示", selection: $mode) {
                    ForEach(ShareholdersMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                switch mode {
                case .holders: holdersBody
                case .held: HeldCompaniesContent(state: held)
                }
            }
        }
        .task(id: code) { await load() }
        .task(id: "\(code)|\(mode.rawValue)") { if mode == .held { await loadHeld() } }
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

    /// この会社が大株主になっている先（`major_shareholder_of`。上場企業どうしの逆引き）。
    private func loadHeld() async {
        held = .loading
        do {
            let response = try await APIClient.shared.relations(
                code: code, type: "major_shareholder_of", limit: 100)
            let rows = response.relations
                .filter { $0.type == "major_shareholder_of" }
                .compactMap { item -> HeldCompany? in
                    guard let company = item.company, let ratio = item.majorShareholder?.ratio else { return nil }
                    return HeldCompany(
                        company: CompanyRef(code: company.code, name: company.name, sector: ""),
                        percent: ratio * 100)
                }
                .sorted { $0.percent > $1.percent }
            held = rows.isEmpty ? .empty : .loaded(rows)
        } catch APIClientError.http(let status, _) where status == 404 {
            held = .empty
        } catch is CancellationError {
            return
        } catch {
            held = .failed(error.localizedDescription)
        }
    }

    private func load() async {
        state = .loading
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
            state = .failed(error.localizedDescription)
        }
    }
}

// MARK: - 保有先（この会社が大株主になっている先）

enum ShareholdersMode: String, CaseIterable, Identifiable {
    case holders, held

    var id: String { rawValue }
    var title: String { self == .holders ? "株主" : "大株主になっている先" }
}

struct HeldCompany: Identifiable {
    var company: CompanyRef
    /// この会社の持株比率（%）。
    var percent: Double
    var id: String { company.code }
}

enum HeldCompaniesState {
    case loading
    case empty
    case failed(String)
    case loaded([HeldCompany])
}

private struct HeldCompaniesContent: View {
    var state: HeldCompaniesState

    var body: some View {
        switch state {
        case .loading:
            ProgressView()
                .tint(Theme.accent)
                .frame(maxWidth: .infinity, minHeight: 120)
        case .empty:
            AnalysisNote(text: "この会社が大株主になっている上場企業は、開示にありません")
                .frame(minHeight: 60, alignment: .center)
        case .failed(let message):
            AnalysisNote(text: message)
                .frame(minHeight: 60, alignment: .center)
        case .loaded(let rows):
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    NavigationLink(value: row.company) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Format.displayName(row.company.name, fallback: row.company.name))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(2)
                                Text(row.company.code)
                                    .font(.caption2)
                                    .foregroundStyle(Theme.textMuted)
                            }
                            Spacer(minLength: 8)
                            Text(Format.percent(row.percent, digits: 2))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(Theme.text)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.textMuted.opacity(0.7))
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if row.id != rows.last?.id {
                        Divider().overlay(Theme.textMuted.opacity(0.25))
                    }
                }
                AnalysisNote(text: "他の上場企業の有報で、この会社が大株主に載っている先です。割合はその会社に対するこの会社の持株比率です。")
                    .padding(.top, 8)
            }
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
    var top3Percent: Double { holders.prefix(3).reduce(0) { $0 + $1.percent } }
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
            HStack(spacing: 8) {
                SummaryTile(
                    value: Format.percent(model.totalPercent),
                    label: "開示株主\(model.holders.count)名の合計")
                SummaryTile(value: Format.percent(model.top3Percent), label: "上位3名の合計")
            }
            ShareholderBar(holders: model.holders)
                .frame(height: 22)
            HStack {
                Text("開示株主\(model.holders.count)名")
                Spacer(minLength: 8)
                Text("その他の株主 \(Format.percent(model.restPercent))")
            }
            .font(.caption2)
            .foregroundStyle(Theme.textMuted)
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

private struct SummaryTile: View {
    var value: String
    var label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.text)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.control, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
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

private struct ShareholderRow: View {
    var holder: MajorShareholder

    var body: some View {
        if let company = holder.company {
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
