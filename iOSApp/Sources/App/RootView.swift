import PhoneCore
import RemoteKit
import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel

    private var pairing: Store<OnboardingState, OnboardingIntent> { model.pairing }

    var body: some View {
        Group {
            if !model.isUnlocked {
                LockedView { Task { await model.unlock() } }
            } else if let session = model.session {
                DashboardView(language: $model.language, session: session) { model.forget(session.mac) }
            } else {
                OnboardingView(language: $model.language, store: model.pairing)
            }
        }
        .animation(.default, value: model.isUnlocked)
        // What Picture in Picture floats lives in the window as long as the connection, behind every
        // screen: it can float from the screen view, the dashboard or the lock.
        .background {
            if let session = model.session {
                WindowBackdrop(view: session.pictureInPictureSource)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .alert(
            "¿Emparejar con «\(pairing.state.pendingInvite?.macName ?? "")»?",
            isPresented: Binding(
                get: { model.isUnlocked && pairing.state.pendingInvite != nil },
                set: { if !$0 { pairing.send(.cancelInvite) } }
            )
        ) {
            Button("Emparejar") {
                guard let invite = pairing.state.pendingInvite else { return }
                pairing.send(.confirmInvite(invite))
            }
            Button("Cancelar", role: .cancel) { pairing.send(.cancelInvite) }
        } message: {
            // swiftlint:disable:next line_length
            Text("Servidor: \(pairing.state.pendingInvite?.server.host ?? "?")\n\nHas abierto un enlace de emparejamiento desde fuera de la app. Acéptalo solo si lo acabas de generar tú en tu Mac: pasará a ser el Mac que controlas.")
        }
    }
}
