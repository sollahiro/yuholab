import SwiftUI
import UIKit

/// 並べ替えの Haptic。ドラッグ中は `sensoryFeedback` が鳴らなかったため UIKit を直接使う。
@MainActor
enum ListHaptics {
    private static let impact = UIImpactFeedbackGenerator(style: .medium)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let selection = UISelectionFeedbackGenerator()

    /// タイルを持ち上げた。
    static func lift() {
        impact.impactOccurred()
    }

    /// 場所が入れ替わった・ゴミ箱の上に入った。
    static func swap() {
        selection.selectionChanged()
        selection.prepare()
    }

    /// 削除した。
    static func delete() {
        heavy.impactOccurred()
    }

    /// ホームのレールが画面の外へ出た・戻った。
    static func trayToggled() {
        impact.impactOccurred()
    }

    /// ストーリーで数値の表を引き上げた。
    static func numberTableShown() {
        impact.impactOccurred()
    }

    /// ストーリーで数値の表を引き下げた。引き上げたときと同じ強さ（2026-12-15）。
    static func numberTableHidden() {
        impact.impactOccurred()
    }
}

/// スクロール領域（`UIScrollView`）に長押しの認識器を直接付ける。
/// SwiftUI のジェスチャをタイルに付けるとスクロールを妨げるため。0.3 秒動かさずに押すと始まり、
/// それより前に動かすとスクロールのまま。始まったあとは離すまで指の位置を送る（動かさずに離しても終わりが届く）。
struct LongPressDragBridge: UIViewRepresentable {
    var onBegan: (CGPoint) -> Void
    var onMoved: (CGPoint) -> Void
    var onEnded: () -> Void
    /// `true` のあいだは端の自動スクロールを止める（ゴミ箱の上にいるとき）。
    var holdsScroll: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: BridgeView, context: Context) {
        context.coordinator.parent = self
    }

    final class BridgeView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                coordinator?.attach(to: enclosingScrollView())
            } else {
                coordinator?.detach()
            }
        }

        private func enclosingScrollView() -> UIScrollView? {
            var view: UIView? = superview
            while let current = view {
                if let scroll = current as? UIScrollView { return scroll }
                view = current.superview
            }
            return nil
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: LongPressDragBridge
        private let recognizer = UILongPressGestureRecognizer()
        private weak var scrollView: UIScrollView?
        /// ドラッグ中の指の位置（スクロール領域の座標）。端でのスクロール量を決める。
        private var fingerInScroll: CGPoint?
        private var displayLink: CADisplayLink?
        /// 端からこの距離の内側に指が入るとスクロールを始める。
        private static let edgeZone: CGFloat = 72
        /// 端に触れたときの 1 秒あたりの最大スクロール量（pt）。
        private static let maxSpeed: CGFloat = 900

        init(_ parent: LongPressDragBridge) {
            self.parent = parent
            super.init()
            recognizer.minimumPressDuration = 0.3
            recognizer.delegate = self
            recognizer.addTarget(self, action: #selector(handle(_:)))
        }

        func attach(to scrollView: UIScrollView?) {
            guard let scrollView, self.scrollView !== scrollView else { return }
            detach()
            scrollView.addGestureRecognizer(recognizer)
            self.scrollView = scrollView
        }

        func detach() {
            stopAutoScroll()
            scrollView?.removeGestureRecognizer(recognizer)
            scrollView = nil
        }

        @objc private func handle(_ gesture: UILongPressGestureRecognizer) {
            let point = gesture.location(in: nil)
            switch gesture.state {
            case .began:
                parent.onBegan(point)
                fingerInScroll = scrollView.map { gesture.location(in: $0) }
                startAutoScroll()
            case .changed:
                fingerInScroll = scrollView.map { gesture.location(in: $0) }
                parent.onMoved(point)
            case .ended, .cancelled, .failed:
                stopAutoScroll()
                parent.onEnded()
            default:
                break
            }
        }

        // MARK: 端での自動スクロール

        private func startAutoScroll() {
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(autoScrollTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func stopAutoScroll() {
            displayLink?.invalidate()
            displayLink = nil
            fingerInScroll = nil
        }

        /// 指がリストの上端・下端に近いあいだ、近いほど速くスクロールする。動かさずに押さえたままでも続く。
        /// 下端は下のバー（検索ボタン・ゴミ箱）の上から数え、バーの高さまで下げても続ける。ゴミ箱の上では止める。
        @objc private func autoScrollTick(_ link: CADisplayLink) {
            guard let scrollView, let finger = fingerInScroll, !parent.holdsScroll() else { return }
            let bounds = scrollView.bounds
            let inset = scrollView.adjustedContentInset
            let visibleTop = bounds.minY + inset.top
            let visibleBottom = bounds.maxY - inset.bottom
            let minOffset = -inset.top
            let maxOffset = max(minOffset, scrollView.contentSize.height - bounds.height + inset.bottom)
            guard maxOffset > minOffset else { return }

            var velocity: CGFloat = 0
            if finger.y < visibleTop + Self.edgeZone {
                let depth = min(1, (visibleTop + Self.edgeZone - finger.y) / Self.edgeZone)
                velocity = -Self.maxSpeed * depth * depth
            } else if finger.y > visibleBottom - Self.edgeZone {
                let depth = min(1, (finger.y - (visibleBottom - Self.edgeZone)) / Self.edgeZone)
                velocity = Self.maxSpeed * depth * depth
            }
            guard velocity != 0 else { return }

            let delta = velocity * CGFloat(link.targetTimestamp - link.timestamp)
            let next = min(max(scrollView.contentOffset.y + delta, minOffset), maxOffset)
            guard next != scrollView.contentOffset.y else { return }
            scrollView.contentOffset.y = next
            // 指は動いていなくても、下に来たタイルと入れ替える。
            let window = scrollView.convert(finger, to: nil)
            parent.onMoved(window)
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
