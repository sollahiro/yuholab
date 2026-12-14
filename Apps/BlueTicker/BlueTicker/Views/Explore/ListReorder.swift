import SwiftUI
import UIKit

/// 並べ替えの Haptic。ドラッグ中は `sensoryFeedback` が鳴らなかったため UIKit を直接使う。
@MainActor
enum ListHaptics {
    private static let impact = UIImpactFeedbackGenerator(style: .medium)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let light = UIImpactFeedbackGenerator(style: .light)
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

    /// ストーリーで数値の表を引き下げた。
    static func numberTableHidden() {
        light.impactOccurred()
    }
}

/// スクロール領域（`UIScrollView`）に長押しの認識器を直接付ける。
/// SwiftUI のジェスチャをタイルに付けるとスクロールを妨げるため。0.3 秒動かさずに押すと始まり、
/// それより前に動かすとスクロールのまま。始まったあとは離すまで指の位置を送る（動かさずに離しても終わりが届く）。
struct LongPressDragBridge: UIViewRepresentable {
    var onBegan: (CGPoint) -> Void
    var onMoved: (CGPoint) -> Void
    var onEnded: () -> Void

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
            scrollView?.removeGestureRecognizer(recognizer)
            scrollView = nil
        }

        @objc private func handle(_ gesture: UILongPressGestureRecognizer) {
            let point = gesture.location(in: nil)
            switch gesture.state {
            case .began:
                parent.onBegan(point)
            case .changed:
                parent.onMoved(point)
            case .ended, .cancelled, .failed:
                parent.onEnded()
            default:
                break
            }
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
