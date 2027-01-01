import SwiftData
import SwiftUI
import UIKit

/// 会社のストーリー。上に Overview を常に出し、下に分析カードを 1 枚ずつ出す。
/// 左 1/3 をタップで前のカード、それ以外をタップで次のカード。触らなければ 45 秒で次のカードへ自動で送る
/// （上の進み具合の棒が満ちたら送る。最後の会社の最後のカードでは止まり、閉じはしない）。
/// 最後のカードの次は次の会社。左右のスワイプで会社ごと送り、下へのスワイプで閉じる。
/// 財務のカードは既定ではグラフだけを出し、上へのスワイプで数値の表のカードを下から出す（下へのスワイプで隠す）。
struct StoryViewer: View {
    var feedItems: [FeedRSS.Item]
    var read: StoryReadState
    /// 表示中の会社が変わったとき（大画面へ切り替えたときに引き継ぐ）。
    var onCurrentChange: (CompanyRef) -> Void
    var onClose: () -> Void
    /// 下へのスワイプで閉じかけているときの指の移動量。nil で元に戻す。枠の縮みはホーム側で描く。
    var onDismissDrag: (CGSize?) -> Void
    /// 見出しの会社アイコンを隠す（開閉の間、ホームのアイコンがここへ移ってくるので二重に見せない）。
    var hideHeaderIcon: Bool
    /// 見出しの会社アイコンの位置（ストーリーの座標。縮めたり動かしたりする前の位置）。
    var onHeaderIconFrame: (CGRect) -> Void

    /// 見出しのアイコンの位置を測る座標の名前。
    static let coordinateSpaceName = "StoryViewer"

    /// 横長の小さい画面（高さが compact）は、左にグラフ、右に最新の値と会社の概要を並べる。数値の表は出さない。
    private var isWide: Bool { verticalSizeClass == .compact }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Query(sort: \WatchedCompany.sortOrder) private var watched: [WatchedCompany]
    /// 操作の説明を出したか。最初の 1 回だけ出す。

    @State private var frame: StoryFrame
    /// 検索候補から開いた（`StorySession.fromSearch`）。自動送りは会社をまたがない。
    private let fromSearch: Bool
    @State private var cache = StoryDataCache()
    /// 横長の画面で右の欄に出す値（カードのグラフが凡例の代わりに知らせる）。
    @State private var sideItems: [StorySideItem] = []
    @State private var dragOffset: CGSize = .zero
    @State private var width: CGFloat = 0
    /// カードのスクロールが先頭か。先頭のときだけ、下へのスワイプで閉じる。
    @State private var scrollAtTop = true
    /// カードのスクロールが末尾か（中身が画面に収まっているときも `true`）。上へのスワイプで数値の表を出すのはこのときだけ。
    @State private var scrollAtBottom = false
    /// カードごとの「中身が収まる／末尾にいる」の前回の判定（会社コード|カード）。開いた瞬間に、前回の結果でぼかしを決める。
    /// カードの中身の高さ（下の案内の余白を足す前）と、スクロール領域の高さ。中身が収まるときはスクロールさせない。
    @State private var cardContentHeight: CGFloat = 0
    @State private var cardViewportHeight: CGFloat = 0
    @State private var bottomByCard: [String: Bool] = [:]
    /// スクロール量だけから測った「末尾にいるか」。中身が収まるかどうか（`fitsWithoutScroll`）とは別に持ち、組み合わせ直す。
    @State private var geometryAtBottom = false
    /// カードの領域の下の safe area（ホームインジケータの分）。ぼかしを画面の下端まで届かせるのに使う。
    @State private var pageBottomInset: CGFloat = 0
    /// 数値の表のカードを出しているか。カード・会社が変わると隠す。
    @State private var showsTable = false
    /// 今のスワイプで数値の表を出した。指を離すまで、同じスワイプで閉じたり会社を送ったりしない。
    @State private var tableToggledInDrag = false
    /// 数値の表のシートの中身の高さ。シートの高さを中身に合わせる。
    @State private var tableContentHeight: CGFloat = 380
    /// 数値の表のシートの中の下の余白（ホームインジケータの分）。
    @State private var tableSheetBottomInset: CGFloat = 0
    /// 後ろの画面を縮めているか。シートが下がり始めた時点で戻すため、`showsTable`（シートが消えきってから変わる）とは分けて持つ。
    @State private var tableBackdropShrunk = false
    /// 隠すときの Haptic を鳴らし済みか。シートが下がり始めた時点で鳴らし、消えきったときに 2 回目を鳴らさない。
    @State private var tableHideHapticPlayed = false
    /// 下へのスワイプで閉じかけている最中か。始まったら、指を離すまで枠が指に付いてくる。
    @State private var dismissing = false
    /// 枠が動き始めた時点の指の下がり幅。ドラッグと認識されるまでに指が進んだ分で、枠の下がり幅から差し引く。
    @State private var dismissOrigin: CGFloat = 0
    /// 事業利益の増減要因が横にスライドしている間は、左右のスワイプで会社を送らない。
    @State private var chartScrolls = false
    /// 世界地図を拡大している間（地図のドラッグでカードを動かさない）。
    @State private var mapZoomed = false
    /// 会社を送るときに、次の画面が入ってくる向き。
    @State private var direction: Edge = .trailing
    @State private var watchToast: WatchToast?
    /// 会社ごとに、最後に見ていたカード。左右のスライドで別の会社へ移ってから戻ったときに、そのカードを開く。
    @State private var lastCards: [String: StoryCardKind] = [:]

    /// カードを自動で次へ送るまでの秒数。
    static let autoAdvanceSeconds: TimeInterval = 45
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    /// 子のカードが自動送りを止めてほしい間（説明のシートを開いている間など）。
    @State private var holdsAutoAdvance = false
    /// 今のカードで、止める前までに経った秒数。
    @State private var cardElapsed: TimeInterval = 0
    /// 今のカードの時間を数え始めた時刻。止めている間は nil。
    @State private var cardRunningSince: Date?
    /// 上の 2 つがどの会社・カードの時間か。カードを送った直後の 1 コマに、前のカードの経った分を棒に出さないために持つ。
    @State private var cardTimerKey = ""

    struct StoryFrame: Equatable {
        var companies: [CompanyRef]
        var index: Int
        var card: StoryCardKind
    }

    init(
        session: StorySession,
        feedItems: [FeedRSS.Item],
        read: StoryReadState,
        onCurrentChange: @escaping (CompanyRef) -> Void,
        onClose: @escaping () -> Void,
        onDismissDrag: @escaping (CGSize?) -> Void,
        hideHeaderIcon: Bool,
        onHeaderIconFrame: @escaping (CGRect) -> Void
    ) {
        self.feedItems = feedItems
        self.read = read
        self.onCurrentChange = onCurrentChange
        self.onClose = onClose
        self.onDismissDrag = onDismissDrag
        self.hideHeaderIcon = hideHeaderIcon
        self.onHeaderIconFrame = onHeaderIconFrame
        fromSearch = session.fromSearch
        let index = min(max(session.index, 0), max(session.companies.count - 1, 0))
        _frame = State(initialValue: StoryFrame(companies: session.companies, index: index, card: .performance))
    }

    /// 後ろを縮めている間だけ角を丸める切り抜き（画面の端まで広げる）。式を分けて、`body` の型検査が重くならないようにする。
    private var backdropMask: some View {
        let radius: CGFloat = tableBackdropShrunk ? Self.tableBackdropCornerRadius : 0
        return RoundedRectangle(cornerRadius: radius, style: .continuous).ignoresSafeArea()
    }

    var body: some View {
        let company = currentCompany
        let data = cache.data(for: company.code)
        let card = effectiveCard(in: data.availableCards)
        // 式が長すぎて型検査が終わらなくなるので、見た目の部分と、タップ・自動送りなどの部分に分ける。
        frameContent(company: company, data: data, card: card)
        // 閉じた Duo の縦向きは右端に状態表示の帯がある。帯は safe area の外なので、当たり判定を左右に広げる。
        .contentShape(SideExtendedRectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            tap(at: location)
        }
        .simultaneousGesture(dragGesture)
        .modifier(ScreenToastHost(toast: $watchToast, topPadding: 56))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // カード・会社が変わったら、自動送りの時間を数え直す。
        .onChange(of: autoAdvanceKey(company: company, card: card), initial: true) {
            showsTable = false
            // カードを開いた瞬間のぼかしは、前に開いたときの判定で決める（まだ測れていない初回は、続きがあるものとして出す）。
            scrollAtBottom = bottomByCard[scrollKey(company: company, card: card)] ?? false
            geometryAtBottom = false
            tableBackdropShrunk = false
            tableToggledInDrag = false
            cardElapsed = 0
            cardRunningSince = autoAdvancePaused ? nil : .now
            cardTimerKey = autoAdvanceKey(company: company, card: card)
        }
        .onChange(of: isWide) { _, wide in
            if wide { hideTable() }
        }
        .onChange(of: autoAdvancePaused) { _, paused in
            if paused {
                if let since = cardRunningSince { cardElapsed += Date.now.timeIntervalSince(since) }
                cardRunningSince = nil
            } else {
                cardRunningSince = .now
            }
        }
        .task(id: "\(autoAdvanceKey(company: company, card: card))|\(cardRunningSince?.timeIntervalSinceReferenceDate ?? -1)") {
            guard let since = cardRunningSince else { return }
            let remaining = Self.autoAdvanceSeconds - cardElapsed - Date.now.timeIntervalSince(since)
            try? await Task.sleep(for: .seconds(max(remaining, 0)))
            guard !Task.isCancelled else { return }
            autoAdvance()
        }
        .task(id: company.code) {
            cache.data(for: company.code).start()
            if frame.index + 1 < frame.companies.count {
                cache.data(for: frame.companies[frame.index + 1].code).start()
            }
            read.markRead(code: company.code, in: feedItems)
            scrollAtTop = true
            onCurrentChange(company)
        }
        .task(id: "\(company.code)|\(data.sector)") {
            let shown = displayCompany(company, data: data)
            backfillWatchedSector(shown)
            CompanyHistory.record(shown)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "次のカード") { next() }
        .accessibilityAction(named: "前のカード") { previous() }
        .accessibilityAction(named: "次の会社") { nextCompany() }
        .accessibilityAction(named: "前の会社") { previousCompany() }
        .accessibilityAction(named: showsTable ? "数値の表を隠す" : "数値の表を出す") {
            if showsTable {
                setShowsTable(false)
            } else if currentCardHasTable {
                setShowsTable(true)
            }
        }
        .accessibilityAction(.escape) { onClose() }
    }

    /// 見た目の部分（後ろを縮める・数値の表のシート・左右の動き・背景）。
    private func frameContent(company: CompanyRef, data: StoryCompanyData, card: StoryCardKind) -> some View {
        let cards = data.availableCards
        return VStack(spacing: 0) {
            progressBars(cards: cards, current: card, isBank: data.response?.sector == "銀行業")
            header(company: company, data: data)
            page(company: company, data: data, card: card)
                .id(company.code)
                .transition(reduceMotion ? .opacity : .push(from: direction))
        }
        // 横長の小さい画面は角の丸みが大きいので、上の棒と閉じるボタンが掛からないように内側へ寄せる。
        // カメラは左右どちらにも来るので、両側を同じだけ空ける。
        .padding(.horizontal, isWide ? 16 : 0)
        .padding(.top, isWide ? 8 : 0)
        // 数値の表を出している間は、後ろの画面を少し奥へ小さくする。
        // clipShape は View の枠（safe area の内側）で切ってしまい、下へ伸ばしたカードが下端で切れて黒い帯になる（2026-12-16）。
        // 画面の端まで広げた形で切り抜く。
        .mask { backdropMask }
        .scaleEffect(tableBackdropShrunk ? 1 - Self.tableBackdropShrink : 1, anchor: .center)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0.1), value: tableBackdropShrunk)
        // 数値の表は OS のシート（高さは中身に合わせる）で下から出す。iOS 26 では画面の端から少し離れた角丸のガラスのカードになり、
        // 下端は画面の下端の近くまで下りる（株価アプリのニュースと同じ）。指に付く引き下げ・外のタップで隠す動きも OS に任せる。
        // 2026-12-15: 自前のカードを safe area やウィンドウの大きさから測って下げる形では、実機で下に隙間が残ったので替えた。
        .sheet(isPresented: tableSheetBinding(card: card, data: data)) {
            StoryNumberTableCard(kind: card, data: data)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { tableContentHeight = height }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                // シートの下端の余白（ホームインジケータの分）も高さに足す。
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { tableSheetBottomInset = $0 }
                .presentationDetents([.height(tableContentHeight + tableSheetBottomInset)])
                .presentationDragIndicator(.visible)
                // OS がシートを隠し終えて `isPresented` を戻すのは、シートが画面から消えきった後。
                // それを待つと後ろの画面が戻るのが遅れるので、シートが下がり始めた時点で戻す。
                .background(SheetDismissObserver(
                    onWillDismiss: { interactive in tableSheetWillDismiss(interactive: interactive) },
                    onInteractionEnded: { cancelled in tableSheetInteractionEnded(cancelled: cancelled) }))
        }
        // 見出しのアイコンの位置は、横スライドの前の座標で測る。
        .coordinateSpace(.named(Self.coordinateSpaceName))
        // 元の会社へ戻る横スライドは中身だけを動かす。背景ごと動かすと、後ろのホームが見えてしまう。
        .offset(x: dragOffset.width)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.shell.ignoresSafeArea())
    }

    // MARK: - 表示

    private var currentCompany: CompanyRef {
        let companies = frame.companies
        guard !companies.isEmpty else { return CompanyRef(code: "", name: "", sector: "") }
        return companies[min(max(frame.index, 0), companies.count - 1)]
    }

    /// 今のカード。読み込み後に外れたカード（セグメント・地域が無い会社）にいたら、その次のカードにする。
    private func effectiveCard(in cards: [StoryCardKind]) -> StoryCardKind {
        if cards.contains(frame.card) { return frame.card }
        return cards.first { $0.rawValue > frame.card.rawValue } ?? cards.last ?? .performance
    }

    private func displayCompany(_ company: CompanyRef, data: StoryCompanyData) -> CompanyRef {
        CompanyRef(
            code: company.code,
            name: company.name,
            sector: company.sector.isEmpty ? data.sector : company.sector,
            iconURL: company.iconURL
        )
    }

    /// 上の進み具合の棒。見終えたカードは満ち、今のカードは自動で送るまでの時間に合わせて満ちていく。
    private func progressBars(cards: [StoryCardKind], current: StoryCardKind, isBank: Bool) -> some View {
        let position = cards.firstIndex(of: current) ?? 0
        return HStack(spacing: 3) {
            ForEach(Array(cards.enumerated()), id: \.element) { offset, _ in
                if offset == position {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: cardRunningSince == nil)) { context in
                        let timed = cardTimerKey == autoAdvanceKey(company: currentCompany, card: current)
                        StoryProgressCapsule(fraction: timed ? autoAdvanceFraction(at: context.date) : 0)
                    }
                } else {
                    StoryProgressCapsule(fraction: offset < position ? 1 : 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        // カードを送ったら棒はすぐ切り替える。動かすと、速く戻るときに前の棒が縮みながら残ってかくついて見える。
        .animation(nil, value: position)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(current.title(salesName: isBank ? "経常収益" : "売上高"))、\(cards.count)枚中\(position + 1)枚目")
    }

    // MARK: - 自動送り

    /// 中身が、ホームインジケータの上の範囲に収まっているか（測れる前は収まらない扱い）。
    private var fitsWithoutScroll: Bool {
        cardViewportHeight > 0 && cardContentHeight > 0 && cardContentHeight <= cardViewportHeight - (isWide ? 0 : pageBottomInset) + 1
    }

    private func updateAtBottom(company: CompanyRef, card: StoryCardKind) {
        let value = geometryAtBottom || fitsWithoutScroll
        if scrollAtBottom != value { scrollAtBottom = value }
        bottomByCard[scrollKey(company: company, card: card)] = value
    }

    private func scrollKey(company: CompanyRef, card: StoryCardKind) -> String {
        "\(company.code)|\(card.rawValue)"
    }

    /// 自動送りの時間を数え直す単位（会社・カード）。
    private func autoAdvanceKey(company: CompanyRef, card: StoryCardKind) -> String {
        "\(company.code)|\(card.rawValue)"
    }

    /// 自動送りを止める間。指で動かしている・グラフをスライドしている・説明を開いている・
    /// アプリが裏にある・VoiceOver を使っているとき。
    private var autoAdvancePaused: Bool {
        chartScrolls || mapZoomed || holdsAutoAdvance || dismissing || dragOffset != .zero || showsTable
            || scenePhase != .active || voiceOverEnabled
    }

    private func autoAdvanceFraction(at date: Date) -> Double {
        let running = cardRunningSince.map { date.timeIntervalSince($0) } ?? 0
        return min(max((cardElapsed + running) / Self.autoAdvanceSeconds, 0), 1)
    }

    /// 時間が来たら次のカードへ。次の会社へ自動で進めないとき（次が無い・検索から開いた）は、最後のカードで止まる。
    private func autoAdvance() {
        let cards = currentCards
        let isLastCard = effectiveCard(in: cards) == cards.last
        if isLastCard, fromSearch || !hasNextCompany { return }
        next()
    }

    private func header(company: CompanyRef, data: StoryCompanyData) -> some View {
        let shown = displayCompany(company, data: data)
        let watchedNow = isWatched(company.code)
        return HStack(spacing: 10) {
            StoryCompanyIcon(company: shown, size: 36)
                .opacity(hideHeaderIcon ? 0 : 1)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(Self.coordinateSpaceName))
                } action: { frame in
                    onHeaderIconFrame(frame)
                }
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.displayName(shown.name, fallback: shown.code))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(subtitle(for: shown))
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button {
                toggleWatch(shown)
            } label: {
                Image(systemName: watchedNow ? "bookmark.fill" : "bookmark")
                    .font(.title3)
                    .foregroundStyle(watchedNow ? Theme.accent : Theme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(watchedNow ? "リストから削除" : "リストに追加")
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("閉じる")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    private func subtitle(for company: CompanyRef) -> String {
        var parts = [company.code]
        if !company.sector.isEmpty { parts.append(company.sector) }
        // 有報の提出日は出さない（レールのアイコンの下に出ている）。
        return parts.joined(separator: " · ")
    }

    private func page(company: CompanyRef, data: StoryCompanyData, card: StoryCardKind) -> some View {
        Group {
            if isWide {
                HStack(alignment: .top, spacing: 8) {
                    cardArea(company: company, data: data, card: card)
                        .backgroundPreferenceValue(StorySideItemsKey.self) { items in
                            Color.clear
                                .onChange(of: items, initial: true) { _, value in sideItems = value }
                        }
                    sidePanel(data: data, card: card)
                        .frame(width: 150)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    overviewHeader(data: data, card: card)
                    cardArea(company: company, data: data, card: card)
                }
            }
        }
        .padding(.top, 4)
        // 下の safe area（ホームインジケータの分）は、伸ばす前の外側で測る。
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { pageBottomInset = $0 }
        .backgroundPreferenceValue(ChartScrollsHorizontallyKey.self) { scrolls in
            Color.clear
                .onChange(of: scrolls, initial: true) { _, value in chartScrolls = value }
        }
        .backgroundPreferenceValue(StoryMapZoomedKey.self) { zoomed in
            Color.clear
                .onChange(of: zoomed, initial: true) { _, value in mapZoomed = value }
        }
        .backgroundPreferenceValue(StoryHoldsAutoAdvanceKey.self) { holds in
            Color.clear
                .onChange(of: holds, initial: true) { _, value in holdsAutoAdvance = value }
        }
    }

    @ViewBuilder
    private func overviewHeader(data: StoryCompanyData, card: StoryCardKind) -> some View {
        if card.showsOverview, let overview = data.overview {
            CompanyInlineHeader(overview: overview)
                .padding(.horizontal, 12)
                // 文字の部品にタップを取られないよう、タップは外側（左右の送り）へ渡す。
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(overview)
        }
    }

    /// 横長の画面の右の欄。最新の値と、指標の説明か会社の概要。数値の表は出さない。
    private func sidePanel(data: StoryCompanyData, card: StoryCardKind) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(sideItems.enumerated()), id: \.offset) { _, item in
                    sideRow(item, compact: card == .region)
                }
                if card == .performance { HalfStackLegend() }
                if card == .efficiency, let response = data.response {
                    let context = StoryFinancialContext(response)
                    let roic = EfficiencyEpsSection.shownSeries(context.years, ratioName: context.ratioName) == [.roic]
                    Text(
                        roic
                            ? "ROIC: 事業に投じたお金で、本業の利益をどれだけ上げたか。"
                            : "ROE: 株主のお金で、1年にどれだけ利益を上げたか。"
                    )
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                }
                if card.showsOverview, let overview = data.overview {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .padding(.trailing, 12)
        }
        .id(card)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: .infinity)
    }

    /// 項目名と値。地域の構成比は行が多いので 1 行にする。
    @ViewBuilder
    private func sideRow(_ item: StorySideItem, compact: Bool) -> some View {
        // 「810億円（26/03）」は、値を大きく、年度を小さく出す。
        let parts = (item.value ?? "").split(separator: "（", maxSplits: 1).map(String.init)
        let value = parts.first ?? ""
        let note = parts.count > 1 ? "（" + parts[1] : ""
        let name = HStack(spacing: 5) {
            if let color = item.color {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            }
            Text(item.title + note)
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
        }
        let number = Text(value)
            .font((compact ? Font.footnote : .title3).monospacedDigit().weight(.bold))
            .foregroundStyle(value.hasPrefix("-") || value.hasPrefix("赤字") ? Theme.negative : Theme.text)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        Group {
            if item.value == nil {
                // 値の無い項目は注記（規制の最低など）。
                name
            } else if compact {
                HStack {
                    name
                    Spacer(minLength: 4)
                    number
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    name
                    number
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// グラフのカードと、下端のぼかし・案内。
    private func cardArea(company: CompanyRef, data: StoryCompanyData, card: StoryCardKind) -> some View {
        // 画面の一番下まで伸ばすとき（縦長）は、下端の案内とぼかしをその上に重ねる（下に黒い帯を残さない）。
        let bottomInset = isWide ? 0 : pageBottomInset
        return ZStack(alignment: .bottom) {
                ScrollView {
                    StoryCardContent(kind: card, company: company, data: data)
                        // ストーリーは 1 画面に 1 枚なので、カードの角丸の背景（タイル）は付けない。
                        .environment(\.analysisCardChrome, false)
                        .environment(\.shortCharts, isWide)
                        .padding(.horizontal, 12)
                        .padding(.top, isWide ? 4 : 10)
                        .padding(.bottom, isWide ? 4 : 8)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardContentHeight = $0 }
                        // 下端の案内（最後の会社の最後のカードだけ）を重ねて出すときだけ、その分を空ける。
                        .padding(.bottom, (hint(card: card, data: data).isEmpty ? 0 : 26) + bottomInset)
                }
                // 中身がホームインジケータの上に収まるときは、動かさない（上へ引き上げて数値の表を出すときに、
                // 余白の分だけカードが一緒に上へ動いてカクつくため。2026-12-16）。
                .scrollDisabled(fitsWithoutScroll || mapZoomed)
                .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                    cardViewportHeight = height
                }
                // 収まるかどうかが変わったら、末尾の判定を組み直す。初回に中身が測れる前の「収まる」が残って、
                // ぼかしが出ないままにならないよう、収まらなくなったときも戻す（2026-12-21）。
                .onChange(of: fitsWithoutScroll, initial: true) { _, _ in
                    updateAtBottom(company: company, card: card)
                }
                .id(card)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top <= 1
                } action: { _, atTop in
                    scrollAtTop = atTop
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height
                        >= geometry.contentSize.height + geometry.contentInsets.bottom - 1
                } action: { _, atBottom in
                    geometryAtBottom = atBottom
                    updateAtBottom(company: company, card: card)
                }
                // 下に続きがあるときは、画面の下端をぼかして（下ほど強く）切れていないと分かるようにする。
                // 下の内容が透けて見えるよう、塗りつぶしの色は薄くする。
                .overlay(alignment: .bottom) {
                    ZStack {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom))
                        // うっすら暗いグラデーション（内容の色は透けて残す。真っ黒にはしない）。
                        LinearGradient(colors: [.black.opacity(0), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                    }
                    .frame(height: (isWide ? 28 : 96) + bottomInset)
                    .opacity(scrollAtBottom ? 0 : 1)
                    // 出るときは一気に（カードを開いた瞬間からぼけている）、消えるときだけゆっくり。
                    .animation(scrollAtBottom ? .easeOut(duration: 0.2) : nil, value: scrollAtBottom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                Text(hint(card: card, data: data))
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 18)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4 + bottomInset)
                    .allowsHitTesting(false)
            }
            .frame(maxHeight: .infinity)
            // 領域ごと safe area の下まで伸ばす（スクロールだけに付けると、枠が下に伸びず黒い帯が残る）。
            .ignoresSafeArea(.container, edges: isWide ? [] : .bottom)
    }

    private var hasNextCompany: Bool {
        frame.index + 1 < frame.companies.count
    }

    /// カードの下の小さな案内。右をタップすると閉じる最後のカードでだけ、閉じ方を出す（次の会社へ進むときは何も出さない）。
    private func hint(card: StoryCardKind, data: StoryCompanyData) -> String {
        guard card == data.availableCards.last else { return "" }
        if hasNextCompany { return "" }
        return "右をタップで閉じる"
    }

    // MARK: - 数値の表

    /// 数値の表を付けるカードか（財務のカードで、財務を読み込めた会社）。
    static func hasNumberTable(card: StoryCardKind, data: StoryCompanyData) -> Bool {
        guard card.hasNumberTable, let response = data.response else { return false }
        return card != .health || FinancialHealthKind(sector: response.sector).hasNumberTable
    }

    private var currentCardHasTable: Bool {
        let data = cache.data(for: currentCompany.code)
        // 横長の画面は数値の表を出さない。
        return !isWide && Self.hasNumberTable(card: effectiveCard(in: data.availableCards), data: data)
    }

    /// 表を出している間に、後ろの画面を縮める割合と角の丸み。
    private static let tableBackdropShrink: CGFloat = 0.06
    private static let tableBackdropCornerRadius: CGFloat = 28

    /// 数値の表のシートの出し入れ。シートを指で下げたり外をタップしたりして OS が隠したときも、Haptic を鳴らす。
    private func tableSheetBinding(card: StoryCardKind, data: StoryCompanyData) -> Binding<Bool> {
        Binding(
            get: { showsTable && !isWide && Self.hasNumberTable(card: card, data: data) },
            set: { shows in
                if !shows { hideTable() }
            })
    }

    private func setShowsTable(_ shows: Bool) {
        if shows {
            guard !showsTable else { return }
            ListHaptics.numberTableShown()
            showsTable = true
            tableBackdropShrunk = true
            tableHideHapticPlayed = false
        } else {
            hideTable()
        }
    }

    /// 数値の表を隠す。Haptic あり（シートが下がり始めた時点で鳴らし済みなら鳴らさない）。
    private func hideTable() {
        guard showsTable else { return }
        if !tableHideHapticPlayed { ListHaptics.numberTableHidden() }
        tableHideHapticPlayed = false
        tableBackdropShrunk = false
        showsTable = false
        // シートが出た瞬間に指のスワイプが打ち切られて、終わりの知らせが来ないことがある。次のスワイプを受けられるよう戻す。
        tableToggledInDrag = false
    }

    /// シートが下がり始めた（指で引き下げ始めた・外をタップした）。引き上げたときと同じく、その時点で Haptic を鳴らし、
    /// 後ろの画面も先に戻す（2026-12-15。指を離して隠しきるまで待つと、引き下げても振動しないように感じる）。
    private func tableSheetWillDismiss(interactive _: Bool) {
        guard showsTable, !tableHideHapticPlayed else { return }
        tableBackdropShrunk = false
        tableHideHapticPlayed = true
        ListHaptics.numberTableHidden()
    }

    /// 指を離した。引き下げをやめてシートが戻ったら、後ろの画面を縮め直し、次の引き下げでまた鳴らす。
    private func tableSheetInteractionEnded(cancelled: Bool) {
        guard showsTable, cancelled else { return }
        tableBackdropShrunk = true
        tableHideHapticPlayed = false
    }

    // MARK: - 操作

    private func tap(at location: CGPoint) {
        guard width > 0 else { return }
        // 表を出している間、表の外をタップしたら表を隠す（カードは送らない）。
        if showsTable {
            hideTable()
            return
        }
        if location.x < width / 3 {
            previous()
        } else {
            next()
        }
    }

    /// 上へのスワイプで、指を離さなくても数値の表を出す距離。
    private static let tableToggleDistance: CGFloat = 60

    private var dragGesture: some Gesture {
        // 下へのスワイプ中はストーリー自体が指に付いて動くので、画面の座標で測る。
        DragGesture(minimumDistance: 15, coordinateSpace: .global)
            .onChanged { value in
                guard !mapZoomed else { return }
                guard !tableToggledInDrag else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let vertical = abs(dy) > abs(dx)
                if showsTable {
                    // 表のシートを出している間の指の動きはシートが受ける。ここでは何もしない。
                    return
                }
                if !dismissing, vertical, !showsTable, dy < 0, scrollAtBottom, currentCardHasTable {
                    // 上へ引き上げると、指を離すのを待たずに表を出す（Haptic あり）。
                    if -dy > Self.tableToggleDistance {
                        tableToggledInDrag = true
                        setShowsTable(true)
                    }
                    return
                }
                if dismissing || (dy > 0 && vertical && scrollAtTop) {
                    if !dismissing {
                        dismissing = true
                        dismissOrigin = dy
                    }
                    // 認識までの分をまとめて足すと、枠が 1 コマで下へ飛ぶ。閉じるかどうかは指の下がり幅（`dy`）で決める。
                    onDismissDrag(CGSize(width: value.translation.width, height: dy - dismissOrigin))
                } else if dragOffset != .zero {
                    dragOffset = .zero
                }
            }
            .onEnded { value in
                guard !mapZoomed else { return }
                if tableToggledInDrag {
                    tableToggledInDrag = false
                    return
                }
                if showsTable { return }
                let dx = value.translation.width
                let dy = value.translation.height
                let pageWidth = max(width, 1)
                if dismissing {
                    dismissing = false
                    // 十分に下げた・勢いよく払ったら、指を離した位置からアイコンへ縮めて閉じる。足りなければ全画面へ戻す。
                    if dy > 110 || value.predictedEndTranslation.height > 320 {
                        onClose()
                    } else {
                        onDismissDrag(nil)
                    }
                    return
                }
                withAnimation(.snappy(duration: 0.25)) { dragOffset = .zero }
                guard !chartScrolls else { return }
                if abs(dx) > 60, abs(dx) > abs(dy) {
                    if dx < 0 { nextCompany() } else { previousCompany() }
                }
            }
    }

    private var currentCards: [StoryCardKind] {
        cache.data(for: currentCompany.code).availableCards
    }

    private func next() {
        let cards = currentCards
        let card = effectiveCard(in: cards)
        if let index = cards.firstIndex(of: card), index + 1 < cards.count {
            frame.card = cards[index + 1]
            return
        }
        if hasNextCompany {
            moveCompany(by: 1)
        } else {
            onClose()
        }
    }

    private func previous() {
        let cards = currentCards
        let card = effectiveCard(in: cards)
        if let index = cards.firstIndex(of: card), index > 0 {
            frame.card = cards[index - 1]
            return
        }
        if frame.index > 0 {
            // 戻るときは、前の会社の最後のカードから続けて戻れるようにする。
            let code = frame.companies[frame.index - 1].code
            moveCompany(by: -1, startingAt: cache.data(for: code).availableCards.last)
        }
    }

    private func nextCompany() {
        if frame.index + 1 < frame.companies.count {
            moveCompany(by: 1, restoringCard: true)
        } else {
            onClose()
        }
    }

    private func previousCompany() {
        guard frame.index > 0 else { return }
        moveCompany(by: -1, restoringCard: true)
    }

    /// 会社を送る。`restoringCard` は左右のスライドのとき（その会社で最後に見ていたカードへ戻る）。
    /// タップと自動送りでは `startingAt` のカードから見る（省くと最初のカード）。
    private func moveCompany(by delta: Int, restoringCard: Bool = false, startingAt card: StoryCardKind? = nil) {
        direction = delta > 0 ? .trailing : .leading
        lastCards[currentCompany.code] = effectiveCard(in: currentCards)
        withAnimation(.snappy(duration: 0.28)) {
            frame.index += delta
            frame.card = restoringCard ? (lastCards[currentCompany.code] ?? .performance) : (card ?? .performance)
        }
    }

    // MARK: - リスト

    private func isWatched(_ code: String) -> Bool {
        watched.contains { $0.code == code }
    }

    private func toggleWatch(_ company: CompanyRef) {
        let matching = watched.filter { $0.code == company.code }
        let toast: WatchToast
        if matching.isEmpty {
            let row = WatchedCompany(
                code: company.code,
                name: company.name,
                sector: company.sector,
                iconURL: company.iconURL,
                sortOrder: WatchedCompany.nextSortOrder(among: watched)
            )
            modelContext.insert(row)
            toast = WatchToast(added: true)
        } else {
            for item in matching {
                modelContext.delete(item)
            }
            toast = WatchToast(added: false)
        }
        withAnimation(.spring(duration: 0.35)) { watchToast = toast }
        AccessibilityNotification.Announcement(AttributedString(toast.message)).post()
    }

    /// フィードから先に追加した会社も、あとから分かった業種でリストの行を埋める。
    private func backfillWatchedSector(_ company: CompanyRef) {
        guard !company.sector.isEmpty else { return }
        for item in watched where item.code == company.code && item.sector.isEmpty {
            item.sector = company.sector
        }
    }
}

/// ストーリーのカード 1 枚。分析カードは銘柄ページと同じ部品を使う。
private struct StoryCardContent: View {
    var kind: StoryCardKind
    var company: CompanyRef
    var data: StoryCompanyData

    private var isBank: Bool { data.response?.sector == "銀行業" }
    private var salesName: String { isBank ? "経常収益" : "売上高" }

    var body: some View {
        switch kind {
        case .segment:
            StoryPlaceholderCard(title: kind.title(salesName: salesName), message: nil)
        case .region:
            if RegionSection.hasContent(data.breakdown) {
                RegionSection(model: data.breakdown, isBank: isBank, onRetry: { data.retryBreakdown() })
            } else {
                StoryPlaceholderCard(title: kind.title(salesName: salesName), message: nil)
            }
        default:
            if let response = data.response {
                financialCard(response)
            } else {
                StoryPlaceholderCard(title: kind.title(salesName: salesName), message: data.errorMessage)
            }
        }
    }

    /// 財務のカードのグラフ。数値の表は既定では出さず、上へのスワイプで `StoryNumberTableCard` として下から出す。
    @ViewBuilder
    private func financialCard(_ response: FinancialsResponse) -> some View {
        let context = StoryFinancialContext(response)
        switch kind {
        case .performance:
            PerformanceSection(
                years: context.performanceYears, currency: context.currency, salesName: context.salesName)
        case .profitMargin:
            ProfitMarginSection(years: context.years, currency: context.currency, isBank: context.healthKind == .bank)
        case .efficiency:
            EfficiencyEpsSection(years: context.years, currency: context.currency, ratioName: context.ratioName)
        case .health:
            FinancialHealthSection(years: context.years, kind: context.healthKind, currency: context.currency)
        case .productivity:
            ProductivitySection(years: context.years, currency: context.currency, salesName: context.salesName)
        case .segment, .region:
            EmptyView()
        }
    }
}

/// 財務のカードのグラフと数値の表で共通に使う値。
private struct StoryFinancialContext {
    var response: FinancialsResponse
    var years: [FinancialsYear]
    var currency: String?
    /// 銀行は API の `roic` が RORA。キーは同じでラベルだけ変える。
    var ratioName: String

    init(_ response: FinancialsResponse) {
        self.response = response
        years = Format.chronological(response.years)
        currency = response.currency ?? Format.latestYear(response.years)?.currency
        ratioName = response.sector == "銀行業" ? "RORA" : "ROIC"
        healthKind = FinancialHealthKind(sector: response.sector)
    }

    /// 売上高の呼び名。銀行は「経常収益」。
    var salesName: String { healthKind == .bank ? "経常収益" : "売上高" }

    /// 財務の健全性で出す比率（事業会社・銀行・保険）。
    var healthKind: FinancialHealthKind

    /// `売上高・純利益` の年度（通期 5 年度と、その後の上期だけの年度）。
    var performanceYears: [FinancialsYear] {
        PerformanceSection.shownYears(response.years, latestH1: response.latestH1, currency: currency)
    }
}

/// 上へのスワイプで下から出す、財務のカードの数値の表（OS のシートの中身）。
/// iOS 26 のシートが、画面の端から少し離した角の大きく丸いガラスのカードとして出す。下へのスワイプで隠す。
private struct StoryNumberTableCard: View {
    var kind: StoryCardKind
    var data: StoryCompanyData

    var body: some View {
        if let response = data.response {
            table(StoryFinancialContext(response))
                .environment(\.yearValueTableLarge, true)
                .frame(maxWidth: .infinity, alignment: .leading)
                // 上は OS の取っ手の分を空ける。
                .padding(.top, 28)
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("数値の表")
        }
    }

    @ViewBuilder
    private func table(_ context: StoryFinancialContext) -> some View {
        let rows = AnalysisTableRows(years: context.years, currency: context.currency)
        switch kind {
        case .performance:
            let performanceYears = context.performanceYears
            YearValueTable(
                years: performanceYears,
                rows: AnalysisTableRows(years: performanceYears, currency: context.currency)
                    .performance(salesName: context.salesName),
                limit: performanceYears.count)
        case .profitMargin:
            YearValueTable(years: context.years, rows: rows.operatingProfit(isBank: context.healthKind == .bank))
        case .efficiency:
            YearValueTable(years: context.years, rows: rows.efficiencyEps(ratioName: context.ratioName))
        case .health:
            YearValueTable(years: context.years, rows: rows.financialHealth(kind: context.healthKind))
        case .productivity:
            YearValueTable(years: context.years, rows: rows.productivity(salesName: context.salesName))
        case .segment, .region:
            EmptyView()
        }
    }
}

/// 読み込み中・取得できなかったときのカード。
private struct StoryPlaceholderCard: View {
    var title: String
    var message: String?

    var body: some View {
        AnalysisCard(title: title) {
            if let message {
                AnalysisNote(text: message)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                ProgressView()
                    .tint(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
    }
}

/// 進み具合の棒 1 本。`fraction`（0〜1）まで白く満たす。
private struct StoryProgressCapsule: View {
    var fraction: Double

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.25))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(Theme.text)
                        .frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: 3)
    }
}


/// シートの中に置き、シートが下がり始めたこと（`viewWillDisappear`）と、指での引き下げの終わり（やめたか・隠しきるか）を知らせる。
/// SwiftUI の `isPresented` が戻るのはシートが消えきった後なので、それより早く後ろの画面を戻すのに使う。
private struct SheetDismissObserver: UIViewControllerRepresentable {
    var onWillDismiss: (_ interactive: Bool) -> Void
    var onInteractionEnded: (_ cancelled: Bool) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onWillDismiss = onWillDismiss
        controller.onInteractionEnded = onInteractionEnded
    }

    final class Controller: UIViewController {
        var onWillDismiss: (Bool) -> Void = { _ in }
        var onInteractionEnded: (Bool) -> Void = { _ in }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let coordinator = transitionCoordinator else {
                onWillDismiss(false)
                return
            }
            let interactive = coordinator.isInteractive
            onWillDismiss(interactive)
            if interactive {
                coordinator.notifyWhenInteractionChanges { [weak self] context in
                    self?.onInteractionEnded(context.isCancelled)
                }
            }
        }
    }
}

/// 左右の safe area の外まで広げた矩形（当たり判定用）。
private struct SideExtendedRectangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -200, dy: 0))
    }
}
