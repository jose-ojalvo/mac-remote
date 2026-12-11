import SwiftUI
import UIKit

/// Puts a UIKit view straight into the window, behind everything (screens, sheets and covers come
/// and go above it), for as long as this anchor is in the view tree. Picture in Picture needs its
/// layer in the window, sized and visible, whichever screen is showing: behind the opaque app it
/// counts as visible without being seen.
struct WindowBackdrop: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> Anchor { Anchor(backdrop: view) }
    func updateUIView(_ uiView: Anchor, context: Context) {}

    static func dismantleUIView(_ uiView: Anchor, coordinator: ()) {
        uiView.backdrop.removeFromSuperview()
    }

    /// An invisible view that, once in a window, slides the backdrop under all of the window's content.
    final class Anchor: UIView {
        let backdrop: UIView

        init(backdrop: UIView) {
            self.backdrop = backdrop
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backdrop.isUserInteractionEnabled = false
            backdrop.accessibilityElementsHidden = true
            backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, backdrop.superview !== window else { return }
            backdrop.frame = window.bounds
            window.insertSubview(backdrop, at: 0)
            // Never seen inside the app: whatever the app shows covers it completely.
            if let root = window.rootViewController?.view, (root.backgroundColor?.cgColor.alpha ?? 0) < 1 {
                root.backgroundColor = .systemBackground
            }
        }
    }
}
