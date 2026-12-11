import Foundation
import RemoteKit

/// The shared clipboard: only for the iPhones viewing the screen.
@MainActor
public final class ClipboardUseCase {
    private let phones: ConnectedPhones
    private let clipboard: ClipboardSharing
    private let screen: ScreenSharing
    private let input: InputControlling

    public init(phones: ConnectedPhones, clipboard: ClipboardSharing, screen: ScreenSharing, input: InputControlling) {
        self.phones = phones
        self.clipboard = clipboard
        self.screen = screen
        self.input = input
    }

    /// While someone is viewing the screen, whatever is copied on the Mac reaches the iPhone.
    func start() {
        clipboard.onCopy = { [weak self] text in
            guard let self else { return }
            for phoneID in phones.activity.screenViewers { phones.send(.clipboardChanged(text), to: phoneID) }
        }
        clipboard.start()
    }

    func stop() {
        clipboard.stop()
    }

    /// Puts the iPhone's text on the Mac's clipboard and, with `paste`, presses ⌘V.
    func set(_ text: String, paste: Bool, from phoneID: String) async -> ControlResponse {
        guard phones.activity.screenViewers.contains(phoneID), let frame = screen.displayFrame(for: phoneID) else {
            return .failure(L("Abre la pantalla del Mac para pegar en él."))
        }
        guard text.utf8.count <= Clipboard.maxBytes else {
            return .failure(L("Es demasiado texto para pegarlo de una vez (máximo 64 KB)."))
        }
        clipboard.set(text)
        if paste {
            // A moment for the frontmost app to see the new clipboard.
            try? await Task.sleep(for: .milliseconds(80))
            input.handle(.key(.character("v"), modifiers: [.command]), on: frame)
        }
        return .ok
    }
}
