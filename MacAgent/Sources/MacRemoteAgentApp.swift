import SwiftUI

@main
struct MacRemoteAgentApp: App {
    @State private var store = AgentStore()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(store: store)
        } label: {
            Image(systemName: !store.screenViewers.isEmpty ? "eye.circle.fill"
                  : !store.sharingPhones.isEmpty ? "speaker.wave.2.circle.fill"
                  : store.connectedPhones.isEmpty ? "macbook.and.iphone" : "dot.radiowaves.left.and.right")
        }
        .menuBarExtraStyle(.window)

        Window("Emparejar iPhone", id: "pairing") {
            PairingView(store: store)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        // The first time, with no paired iPhones, we open the QR straight away.
        .defaultLaunchBehavior(store.trustedDevices.isEmpty && !TestMode.isActive ? .presented : .suppressed)

        Settings {
            SettingsView(store: store)
        }
    }
}
