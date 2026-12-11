import PhoneCore
import SwiftUI

@main
struct MacRemoteApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                // A new identity redraws every screen with the chosen language's texts.
                .id(model.language)
                .environment(\.locale, model.language.locale)
                .overlay { SplashView() }
                .onOpenURL { url in model.pairing.send(.receivedLink(url)) }
            #if DEBUG
                // Development only: pair the simulator without a camera (simctl launch with
                // SIMCTL_CHILD_MACREMOTE_PAIR_LINK=...).
                .task {
                    if ProcessInfo.processInfo.arguments.contains("-uiTestReset") { model.resetForUITests() }
                    if let link = ProcessInfo.processInfo.environment["MACREMOTE_PAIR_LINK"], model.currentMac == nil {
                        await model.pairing.perform(.pairLink(link))
                    }
                }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                model.lock()
            case .active:
                Task { await model.becameActive() }
            default:
                break
            }
        }
    }
}
