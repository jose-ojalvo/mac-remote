import RemoteKitRTC
import SwiftUI
import UIKit

/// Captures what's typed on the iPhone keyboard, with no visible text field.
struct KeyCatcher: UIViewRepresentable {
    @Binding var isActive: Bool
    let onText: (String) -> Void
    let onDelete: () -> Void

    func makeUIView(context: Context) -> KeyInputView {
        let view = KeyInputView()
        view.onText = onText
        view.onDelete = onDelete
        view.onResign = { isActive = false }
        return view
    }

    func updateUIView(_ view: KeyInputView, context: Context) {
        view.onText = onText
        view.onDelete = onDelete
        DispatchQueue.main.async {
            if isActive, !view.isFirstResponder { view.becomeFirstResponder() }
            if !isActive, view.isFirstResponder { _ = view.resignFirstResponder() }
        }
    }

    final class KeyInputView: UIView, UIKeyInput {
        var onText: (String) -> Void = { _ in }
        var onDelete: () -> Void = {}
        var onResign: () -> Void = {}

        override var canBecomeFirstResponder: Bool { true }
        var hasText: Bool { true }
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

        func insertText(_ text: String) { onText(text) }
        func deleteBackward() { onDelete() }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { onResign() }
            return resigned
        }
    }
}

/// The WebRTC view with the Mac's screen.
struct VideoContainer: UIViewRepresentable {
    let view: RemoteScreenView
    func makeUIView(context: Context) -> RemoteScreenView { view }
    func updateUIView(_ uiView: RemoteScreenView, context: Context) {}
}
