import SwiftData
import SwiftUI

/// 大画面（iPhone Duo を開いた内側）の会社画面。一覧を隠して全面に出す。
/// 1 社のときは 1 テーマを左右に分けて 4 ページ。「比べる」にすると左右に 1 社ずつ同じ半分を出して 8 ページ。
/// ページは左右のボタンか、テーマの切り替えで送る。
/// 縦向きは幅が狭いので、1 社は半分ずつ全面に出す。地域だけは左右に分けて 1 ページなので、縦向きは 7 ページ。
struct RegularCompanyView: View {
    @Bindable var model: LargeScreenModel

    @Environment(\.modelContext) private var modelContext
    @Query private var watched: [WatchedCompany]
    @State private var cache = StoryDataCache()
    /// 会社を入れ替えている側。
    @State private var pickingSide: LargeScreenModel.Side?
    @State private var query = ""
    @State private var screenToast: WatchToast?
    /// 「比べる」を押した直後。2 社目の側を外から滑り込ませる。
    @State private var secondSideEntering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPortrait = false
    /// 画面の上の、状態表示の帯の高さ。
    @State private var topInset: CGFloat = 0

    private var pane: LargeScreenModel.Pane { model.pane }

    /// 縦向きは状態表示が右端だけなので、その左の帯にページ送りを置く（縦向きは上下の逆さまが無く、右端は動かない）。
    private var pagerInStatusBar: Bool { isPortrait && topInset >= 44 }
    /// 時計・電波とカメラに重ねないために、帯の右側に空ける幅。
    private static let statusItemsWidth: CGFloat = 130
    /// 時刻の中心は帯の真ん中より少し下なので、ページ送りを下げてそろえる（iPhone Duo のシミュレータで測った値）。
    private static let statusItemsCenterShift: CGFloat = 7

    var body: some View {
        VStack(spacing: 0) {
            if let company = pane.company {
                if pane.mode == .dual {
                    compare(company)
                } else {
                    single(company)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { isPortrait = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        .overlay(alignment: .top) {
            if pagerInStatusBar, pane.company != nil {
                pager(byHalf: true)
                    .padding(.leading, LargeMetrics.paneEdge)
                    .padding(.trailing, Self.statusItemsWidth)
                    .frame(maxWidth: .infinity)
                    .frame(height: topInset)
                    .offset(y: Self.statusItemsCenterShift - topInset)
            }
        }
        .safeAreaPadding(.horizontal, LargeMetrics.paneEdge)
        .modifier(ScreenToastHost(toast: $screenToast, topPadding: 12))
        .background(Theme.shell.ignoresSafeArea())
        .task(id: [pane.company?.code, pane.second?.code]) {
            for company in [pane.company, pane.second].compactMap({ $0 }) {
                cache.data(for: company.code).start()
                CompanyHistory.record(company)
            }
        }
    }

    // MARK: 1 社

    private func single(_ company: CompanyRef) -> some View {
        let data = cache.data(for: company.code)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                title(company, data: data)
                Spacer(minLength: 8)
                // 長い会社名よりタブを先に確保する（名前のほうを省略する）。
                if !isPortrait { pager(byHalf: false).layoutPriority(1) }
                iconButton(
                    isWatched(company) ? "bookmark.fill" : "bookmark",
                    label: isWatched(company) ? "リストから削除" : "リストに追加"
                ) { toggleWatch(company, data: data) }
                Button {
                    secondSideEntering = true
                    model.update {
                        $0.mode = .dual
                        $0.second = nil
                        $0.focus = .left
                        $0.part = 0
                    }
                } label: {
                    Label("比べる", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Color.white.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                iconButton("xmark", label: "閉じる") {
                    model.update { $0.company = nil }
                }
            }
            .padding(.horizontal, Theme.cardContentInset)
            .padding(.vertical, 8)
            if isPortrait {
                // 見出しの行に入りきらないので、状態表示の帯か、帯が低いときは下の行に置く。
                if !pagerInStatusBar {
                    pager(byHalf: true)
                        .padding(.bottom, 8)
                }
                RegularThemePanel(
                    theme: pane.theme, part: pane.part, data: data, sideBySide: pane.theme == .region,
                    regionMode: regionMode)
                    .id("\(company.code)-\(pane.theme.rawValue)-\(pane.part)")
            } else {
                EvenSplit {
                    RegularThemePanel(theme: pane.theme, part: 0, data: data, regionMode: regionMode)
                        .id("\(company.code)-\(pane.theme.rawValue)-0")
                } secondary: {
                    RegularThemePanel(theme: pane.theme, part: 1, data: data, regionMode: regionMode)
                        .id("\(company.code)-\(pane.theme.rawValue)-1")
                }
            }
        }
    }

    // MARK: ページ送り

    /// ‹ テーマの切り替え ›。`byHalf`（2 社比較と縦向き）はテーマの半分ずつ送る。
    private func pager(byHalf dual: Bool) -> some View {
        let themes = RegularTheme.allCases
        // 縦向きの地域は 1 画面で出し切るので、後半のページが無い。
        let pages = themes.flatMap { theme in
            (dual && !(isPortrait && theme == .region) ? [0, 1] : [0]).map { (theme: theme, part: $0) }
        }
        let index =
            pages.firstIndex { $0.theme == pane.theme && $0.part == pane.part }
            ?? pages.firstIndex { $0.theme == pane.theme } ?? 0
        let count = pages.count
        func move(_ step: Int) {
            let next = pages[min(max(index + step, 0), count - 1)]
            model.update {
                $0.theme = next.theme
                $0.part = next.part
            }
        }
        return HStack(spacing: 8) {
            iconButton("chevron.left", label: "前のページ") { move(-1) }
                .disabled(index == 0)
                .opacity(index == 0 ? 0.35 : 1)
            Picker("項目", selection: themeBinding) {
                ForEach(themes) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            iconButton("chevron.right", label: "次のページ") { move(1) }
                .disabled(index == count - 1)
                .opacity(index == count - 1 ? 0.35 : 1)
        }
    }

    // MARK: 2 社

    private func compare(_ company: CompanyRef) -> some View {
        VStack(spacing: 0) {
            if !isPortrait {
                // 横向きは、社名をページ送りの左右に置く（各社の見出しの行を省いて高さを空ける）。
                HStack(spacing: 8) {
                    barTitle(.left, company: company)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    pager(byHalf: true)
                        .frame(width: 440)
                    barTitle(.right, company: pane.second)
                        .modifier(entrance(.horizontal))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, Theme.cardContentInset)
                .padding(.vertical, 8)
            } else if !pagerInStatusBar {
                pager(byHalf: true)
                    .padding(.vertical, 8)
            }
            if isPortrait {
                // 縦向きは画面の真ん中（折り目）で上下に分ける。各社の中はグラフと表を左右にする。
                // 上下の安全領域は高さが違うので、残りの半分ではなく画面全体の真ん中に境目を置く。
                GeometryReader { proxy in
                    let insets = proxy.safeAreaInsets
                    let upper = max((proxy.size.height + insets.bottom - insets.top) / 2, 0)
                    VStack(spacing: 0) {
                        side(.left, company: company, other: pane.second)
                            .frame(maxWidth: .infinity, alignment: .top)
                            .frame(height: upper, alignment: .top)
                            .clipped()
                        side(.right, company: pane.second, other: company)
                            .modifier(entrance(.vertical))
                            .padding(.top, 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .overlay(alignment: .top) { Divider().overlay(Color.white.opacity(0.08)) }
                    }
                }
            } else {
                EvenSplit {
                    side(.left, company: company, other: pane.second)
                } secondary: {
                    side(.right, company: pane.second, other: company)
                        .modifier(entrance(.horizontal))
                }
            }
        }
        .task {
            guard secondSideEntering else { return }
            withAnimation(.snappy(duration: 0.4)) { secondSideEntering = false }
        }
    }

    /// 2 社目の側が入ってくる動き。視差効果を減らす設定のときは、位置を動かさず濃さだけ変える。
    private func entrance(_ axis: Axis) -> SecondSideEntrance {
        SecondSideEntrance(entering: secondSideEntering, axis: axis, distance: reduceMotion ? 0 : 160)
    }

    private var regionMode: Binding<BarMode> {
        Binding(get: { pane.regionMode }, set: { mode in model.update { $0.regionMode = mode } })
    }

    private var themeBinding: Binding<RegularTheme> {
        Binding(
            get: { pane.theme },
            set: { theme in
                model.update {
                    $0.theme = theme
                    $0.part = 0
                }
            })
    }

    private func side(_ side: LargeScreenModel.Side, company: CompanyRef?, other: CompanyRef?) -> some View {
        ZStack(alignment: .top) {
            sideContent(side, company: company, other: other)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.25), value: company?.code)
        .animation(.easeInOut(duration: 0.25), value: pickingSide)
    }

    @ViewBuilder
    private func sideContent(_ side: LargeScreenModel.Side, company: CompanyRef?, other: CompanyRef?) -> some View {
        if let company, pickingSide != side {
            let data = cache.data(for: company.code)
            VStack(spacing: 0) {
                if isPortrait {
                    HStack(spacing: 8) {
                        title(company, data: data)
                        Spacer(minLength: 8)
                        sideButtons(side, company: company, data: data)
                    }
                    .padding(.horizontal, Theme.cardContentInset)
                    .padding(.bottom, 4)
                }
                RegularThemePanel(
                    theme: pane.theme, part: pane.part, data: data,
                    peer: other.map { cache.data(for: $0.code) }, sideBySide: isPortrait,
                    regionMode: regionMode)
                    .id("\(company.code)-\(pane.theme.rawValue)-\(pane.part)")
            }
            .simultaneousGesture(TapGesture().onEnded { model.update { $0.focus = side } })
        } else {
            picker(side, hasCompany: company != nil)
        }
    }

    @ViewBuilder private func sideButtons(
        _ side: LargeScreenModel.Side, company: CompanyRef, data: StoryCompanyData
    ) -> some View {
        iconButton(
            isWatched(company) ? "bookmark.fill" : "bookmark",
            label: isWatched(company) ? "リストから削除" : "リストに追加"
        ) { toggleWatch(company, data: data) }
        iconButton("arrow.left.arrow.right", label: "会社を入れ替える") { pickingSide = side }
        iconButton("xmark", label: "比較から外す") { remove(side) }
    }

    /// 横向きの 2 社比較で、ページ送りの脇に出す社名。会社を選んでいる側は空ける。
    @ViewBuilder private func barTitle(_ side: LargeScreenModel.Side, company: CompanyRef?) -> some View {
        if let company, pickingSide != side {
            // 入れ替えと外すは社名から。ボタンを置くと表に重なるか、表の高さが足りなくなる。
            Menu {
                Button(
                    isWatched(company) ? "リストから削除" : "リストに追加",
                    systemImage: isWatched(company) ? "bookmark.fill" : "bookmark"
                ) { toggleWatch(company, data: cache.data(for: company.code)) }
                Button("会社を入れ替える", systemImage: "arrow.left.arrow.right") { pickingSide = side }
                Button("比較から外す", systemImage: "xmark", role: .destructive) { remove(side) }
            } label: {
                HStack(spacing: 6) {
                    title(company, data: cache.data(for: company.code))
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .buttonStyle(.plain)
        } else {
            Color.clear.frame(height: 1)
        }
    }

    private func picker(_ side: LargeScreenModel.Side, hasCompany: Bool) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("比べる会社を選ぶ")
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                Spacer()
                Button("キャンセル") {
                    pickingSide = nil
                    // まだ 2 社目が無いときは、1 社の表示へ戻る。
                    if !hasCompany { model.update { $0.mode = .detail } }
                }
                .font(.subheadline)
            }
            .padding(.horizontal, Theme.cardContentInset)
            .padding(.bottom, 8)
            CompanySearchPanel(
                query: $query, selectedCode: nil,
                excludedCode: side == .left ? pane.second?.code : pane.company?.code
            ) { company in
                model.update { pane in
                    if side == .left { pane.company = company } else { pane.second = company }
                    pane.focus = side
                }
                pickingSide = nil
                query = ""
            }
        }
    }

    /// 片側を外して、残った 1 社の表示へ戻る。
    private func remove(_ side: LargeScreenModel.Side) {
        model.update { pane in
            if side == .left { pane.company = pane.second ?? pane.company }
            pane.second = nil
            pane.focus = .left
            pane.mode = .detail
        }
    }

    // MARK: 部品

    private func title(_ company: CompanyRef, data: StoryCompanyData) -> some View {
        let sector = company.sector.isEmpty ? data.sector : company.sector
        return HStack(spacing: 10) {
            CompanyIconView(
                CompanyRef(code: company.code, name: company.name, sector: sector, iconURL: company.iconURL), size: 36)
            VStack(alignment: .leading, spacing: 1) {
                // 1 行に収まらない社名は、文字を一段小さくして 2 行まで出す。
                let name = Text(Format.displayName(company.name, fallback: company.code))
                ViewThatFits(in: .horizontal) {
                    name.font(.headline).lineLimit(1)
                    name.font(.subheadline.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.85)
                }
                .foregroundStyle(Theme.text)
                Text(sector.isEmpty ? company.code : "\(company.code) · \(sector)")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
            }
        }
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 38, height: 38)
                .background(Color.white.opacity(0.11), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func isWatched(_ company: CompanyRef) -> Bool { watched.contains { $0.code == company.code } }

    private func toggleWatch(_ company: CompanyRef, data: StoryCompanyData) {
        let matching = watched.filter { $0.code == company.code }
        if matching.isEmpty {
            modelContext.insert(
                WatchedCompany(
                    code: company.code, name: company.name,
                    sector: company.sector.isEmpty ? data.sector : company.sector,
                    iconURL: company.iconURL, sortOrder: WatchedCompany.nextSortOrder(among: watched)))
        } else {
            for item in matching { modelContext.delete(item) }
        }
    }
}

private struct SecondSideEntrance: ViewModifier {
    var entering: Bool
    var axis: Axis
    var distance: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: entering && axis == .horizontal ? distance : 0, y: entering && axis == .vertical ? distance : 0)
            .opacity(entering ? 0 : 1)
    }
}

/// 左右（向きによっては上下）に半分ずつ。iOS 27.1 以降は標準の `ArrangementView` で折り目と余白を避ける。
private struct EvenSplit<Primary: View, Secondary: View>: View {
    @ViewBuilder var primary: Primary
    @ViewBuilder var secondary: Secondary

    var body: some View {
        if #available(iOS 27.1, *) {
            ArrangementView(primary: { primary }, secondary: { secondary })
                .arrangementViewStyle(.split)
        } else {
            HStack(spacing: 0) {
                primary.frame(maxWidth: .infinity)
                Divider().overlay(Color.white.opacity(0.08))
                secondary.frame(maxWidth: .infinity)
            }
        }
    }
}
