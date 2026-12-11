import RemoteKit
import SwiftUI

@main
struct MacRemoteAgentApp: App {
    @State private var store: AgentStore
    @AppStorage(AppLanguage.storageKey) private var language: AppLanguage = .system

    init() {
        // Before anything draws, so the first texts already come out in the chosen language.
        Localization.apply(AppLanguage.stored)
        TestMode.exitCleanlyOnTerminate()
        _store = State(initialValue: CompositionRoot.makeStore())
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(store: store)
                .localized(language)
        } label: {
            Image(systemName: !store.screenViewers.isEmpty ? "eye.circle.fill"
                : !store.sharingPhones.isEmpty ? "speaker.wave.2.circle.fill"
                : store.connectedPhones.isEmpty ? "macbook.and.iphone" : "dot.radiowaves.left.and.right")
        }
        .menuBarExtraStyle(.window)

        Window("Emparejar iPhone", id: "pairing") {
            PairingView(store: store)
                .localized(language)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        // The first time, with no paired iPhones, we open the QR straight away.
        .defaultLaunchBehavior(store.trustedDevices.isEmpty && !TestMode.isActive ? .presented : .suppressed)

        Settings {
            SettingsView(store: store)
                .localized(language)
        }
    }
}

private extension View {
    /// Redraws with the chosen language's texts (and switches the language the moment it changes).
    func localized(_ language: AppLanguage) -> some View {
        Localization.apply(language)
        return id(language).environment(\.locale, language.locale)
    }
}
