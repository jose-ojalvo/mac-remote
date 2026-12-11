import SwiftUI

@main
struct MacRemoteApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .overlay { SplashOverlay() }
                .onOpenURL { url in model.receivedLink(url) }
                #if DEBUG
                // Solo en desarrollo: emparejar el simulador sin cámara (simctl launch con
                // SIMCTL_CHILD_MACREMOTE_PAIR_LINK=...).
                .task {
                    if ProcessInfo.processInfo.arguments.contains("-uiTestReset") { model.resetForUITests() }
                    if let link = ProcessInfo.processInfo.environment["MACREMOTE_PAIR_LINK"], model.macs.isEmpty {
                        await model.pair(withLink: link)
                    }
                }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                model.lock()
            case .active:
                Task { await model.autoUnlock() }
            default:
                break
            }
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if !model.isUnlocked {
                LockedView { Task { await model.unlock() } }
            } else if let connection = model.connection, let mac = model.currentMac {
                DashboardView(model: model, connection: connection, mac: mac)
            } else {
                OnboardingView(model: model)
            }
        }
        .animation(.default, value: model.isUnlocked)
        .alert(
            "¿Emparejar con «\(model.pendingInvite?.macName ?? "")»?",
            isPresented: Binding(
                get: { model.isUnlocked && model.pendingInvite != nil },
                set: { if !$0 { model.pendingInvite = nil } }
            )
        ) {
            Button("Emparejar") {
                guard let invite = model.pendingInvite else { return }
                Task { await model.confirm(invite) }
            }
            Button("Cancelar", role: .cancel) { model.pendingInvite = nil }
        } message: {
            Text("Servidor: \(model.pendingInvite?.server.host ?? "?")\n\nHas abierto un enlace de emparejamiento desde fuera de la app. Acéptalo solo si lo acabas de generar tú en tu Mac: pasará a ser el Mac que controlas.")
        }
    }
}

struct LockedView: View {
    let unlock: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Mac Remote está bloqueado")
                .font(.title3.weight(.semibold))
            Button("Desbloquear", action: unlock)
                .prominentButtonStyle()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

/// Continúa la pantalla de arranque del sistema (mismo color y mismo dibujo) y se desvanece,
/// para que la app no aparezca de golpe. No bloquea los toques.
private struct SplashOverlay: View {
    @State private var visible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if visible {
            ZStack {
                Color("LaunchBackground")
                Image("LaunchLogo")
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.08)))
            .task {
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.easeOut(duration: 0.35)) { visible = false }
            }
        }
    }
}
