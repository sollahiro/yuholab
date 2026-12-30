import SwiftUI

/// 大画面（`horizontalSizeClass == .regular`。iPhone Duo を開いた内側など）の UI 状態。
/// `RootView` が持ち、サイズクラスが変わってもタブ・選択中の銘柄・表示モードを失わない。
/// compact の `NavigationPath` は読み戻せないので、閉じる／開くときの対応づけはここの型付き状態で行う。
@MainActor
@Observable
final class LargeScreenModel {
    enum Side { case left, right }

    /// 銘柄を開いているときの見せ方。
    enum Mode {
        /// 1 社を全面に（1 テーマを左右に分けて並べる）。
        case detail
        /// 左右に 1 社ずつ、同じテーマの同じ半分を並べる。
        case dual
    }

    /// ホーム・リストそれぞれの、開いている銘柄と見せ方。
    struct Pane: Equatable {
        var company: CompanyRef?
        var mode: Mode = .detail
        /// `.dual` の右ペイン。
        var second: CompanyRef?
        var focus: Side = .left
        /// 出しているテーマ。
        var theme: RegularTheme = .earning
        /// 2 社比較で出している、テーマの前半（0）か後半（1）。1 社の表示は両方を左右に並べる。
        var part = 0

        /// 閉じて外側（compact）へ戻すときに残す銘柄。2 つ表示ならフォーカス側。
        var focusedCompany: CompanyRef? {
            if mode == .dual, focus == .right, let second { return second }
            return company
        }
    }

    var home = Pane()
    var list = Pane()

    /// 閉じたときに開いていたタブと見せ方。開き直したときに、同じ会社のままなら 2 社比較まで戻す。
    private var folded: (tab: Int, pane: Pane)?

    func pane(_ tab: Int) -> Pane { tab == 0 ? home : list }

    func update(_ tab: Int, _ change: (inout Pane) -> Void) {
        if tab == 0 { change(&home) } else { change(&list) }
    }

    /// 銘柄を開く。2 つ表示ならフォーカス側のペインを入れ替える。
    func open(_ company: CompanyRef, tab: Int) {
        update(tab) { pane in
            if pane.mode == .dual {
                if pane.focus == .right { pane.second = company } else { pane.company = company }
            } else {
                pane.company = company
            }
        }
    }

    /// 閉じる（regular → compact）。見ていたタブの会社を返し、外側はその会社のストーリーを出す。
    func fold(tab: Int) -> CompanyRef? {
        folded = (tab, pane(tab))
        return pane(tab).company == nil ? nil : pane(tab).focusedCompany
    }

    /// 開く（compact → regular）。`company` は外側で開いていた会社（何も開いていなければ nil）。出すタブを返す。
    /// 閉じる前と同じ会社なら、2 社比較・テーマ・ページをそのまま戻す。
    func unfold(showing company: CompanyRef?) -> Int {
        let tab = folded?.tab ?? 0
        let saved = folded?.pane
        folded = nil
        update(tab) { pane in
            if let company, let saved, saved.focusedCompany?.code == company.code {
                pane = saved
            } else {
                pane.company = company
                pane.second = nil
                pane.mode = .detail
                pane.focus = .left
            }
        }
        return tab
    }
}


private struct SideControlsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// ツールバー・タブバーが画面の側面に縦に並んでいるか（iPhone Duo の外側・内側横向きなど）。
    /// 機種や画面の縦横比は見ず、ウィンドウの safe area の左右の非対称（片側だけ大きい）で判定する。
    /// 通常の iPhone は縦向きで左右とも 0、横向きでも左右対称（切り欠き分が同じ）なので対象外になる。
    var hasSideControls: Bool {
        get { self[SideControlsKey.self] }
        set { self[SideControlsKey.self] = newValue }
    }
}

enum SideControls {
    /// 左右の safe area の差がこれ以上なら、側面にコントロールがあるとみなす（pt）。Duo のレールは 84pt。
    static let asymmetryThreshold: CGFloat = 40

    static func isPresent(_ insets: EdgeInsets) -> Bool {
        abs(insets.leading - insets.trailing) >= asymmetryThreshold
    }
}


/// 大画面の左右の余白をそろえるための定数。要素の端の余白は `Theme.cardContentInset`（12pt）に統一し、
/// ペインの外側に `paneEdge`（8pt）を足して、画面の端から 20pt（iOS 27.1 の `contentMargins(for: .container)` の
/// leading 値と同じ）にする。レール側の safe area はこれとは別にシステムが確保する。
/// 左右の端だけに足す（ペイン間は足さない）。通常の iPhone（compact）には使わない。
enum LargeMetrics {
    static let paneEdge: CGFloat = 8
    /// 左の一覧ペイン（検索・リスト・ランキング）の背景。右のコンテンツ（`Theme.shell`）より一段明るくして区別する。
    /// 既存のトークン `Theme.control` を使う（新しい色は足さない）。
    static let listPaneFill = Theme.control
}

/// 一覧（プライマリ）と詳細（セカンダリ）の 2 ペイン。iOS 27.1 以降は標準の `ArrangementView`（`.split`）で、
/// 向きに応じた左右／上下の分割と、折り目・余白の回避をシステムに任せる。それ以前は自前の左右分割（固定幅）。
struct AdaptiveSplit<Primary: View, Secondary: View>: View {
    /// プライマリが占める割合（`ArrangementView` の分割比）。フォールバックでは固定幅 `fallbackWidth` を使う。
    var ratio: CGFloat = 0.36
    var fallbackWidth: CGFloat = 300
    @ViewBuilder var primary: Primary
    @ViewBuilder var secondary: Secondary

    var body: some View {
        if #available(iOS 27.1, *) {
            // 分割比は、プライマリ側のビューに付けて伝える（ArrangementView 自体ではなく）。
            ArrangementView(
                primary: {
                    primary.splitArrangementLayoutRatio(ratio)
                        .safeAreaPadding(.leading, LargeMetrics.paneEdge)
                        .background(LargeMetrics.listPaneFill.ignoresSafeArea())
                },
                secondary: { secondary.safeAreaPadding(.trailing, LargeMetrics.paneEdge) }
            )
            .arrangementViewStyle(.split)
        } else {
            HStack(spacing: 0) {
                primary.safeAreaPadding(.leading, LargeMetrics.paneEdge)
                    .frame(width: fallbackWidth)
                    .background(LargeMetrics.listPaneFill.ignoresSafeArea())
                Divider().overlay(Color.white.opacity(0.08))
                secondary.safeAreaPadding(.trailing, LargeMetrics.paneEdge).frame(maxWidth: .infinity)
            }
        }
    }
}


/// 大画面の各画面の上端を、全画面モードの標準ツールバー画面（`NavigationStack`）と同じ高さにそろえる。
/// 側面にコントロールがあるとき（Duo の横向きなど）、標準のバーがある画面は上に 24pt の safe area が付き、
/// コンテンツの上端がステータスバーの時刻の高さに合う。項目の無い画面（ホーム・リスト・同業比較）は
/// バー自体が無いので、この値を safe area として足す（空のバーや見えない項目では領域が付かない／別の項目が出るため）。
/// 値は、全画面モードで `safeAreaInsets.top` を実測したもの（Duo 内側の横向き）。
private struct StandardTopInset: ViewModifier {
    static let statusLineInset: CGFloat = 24
    @Environment(\.hasSideControls) private var hasSideControls

    func body(content: Content) -> some View {
        content.safeAreaPadding(.top, hasSideControls ? Self.statusLineInset : 0)
    }
}

extension View {
    func standardTopInset() -> some View { modifier(StandardTopInset()) }
}
