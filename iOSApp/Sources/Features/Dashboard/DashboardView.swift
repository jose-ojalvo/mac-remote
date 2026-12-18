import PhoneCore
import RemoteKit
import RemoteKitRTC
import SwiftUI

/// What the dashboard needs from the connection's composition root: the features that live as
/// long as the connection, and factories for the ones that live as long as their view.
@MainActor
protocol SessionFeatures: AnyObject {
    var dashboard: Store<DashboardState, DashboardIntent> { get }
    var audio: Store<AudioState, AudioIntent> { get }
    var clipboard: Store<ClipboardState, ClipboardIntent> { get }
    func makeScreen() -> Store<ScreenState, ScreenIntent>
    func makeTools(_ kind: ToolSheet) -> Store<ToolsState, ToolsIntent>
    func makePermissions() -> Store<PermissionsState, PermissionsIntent>
    /// A new view that draws the Mac's screen over the current connection.
    func makeScreenVideo() -> RemoteScreenView?
}

/// The paired Mac at a glance: connection, status cards, screen (with the audio buttons inside),
/// what audio is on, quick actions and system.
struct DashboardView: View {
    @Binding var language: AppLanguage
    let session: SessionFeatures
    /// Forgets this Mac (after the confirmation).
    let forget: () -> Void

    private var store: Store<DashboardState, DashboardIntent> { session.dashboard }
    private var state: DashboardState { store.state }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    ConnectionBanner(phase: state.phase, status: state.status)

                    if let notice = state.notice {
                        Label(notice, systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("notice")
                            .transition(.opacity)
                    }

                    if let status = state.status {
                        // Offline, the last data is shown dimmed so it isn't mistaken for current data.
                        StatusGrid(status: status, open: state.isConnected ? { store.send(.openTool($0)) } : nil)
                            .opacity(state.isConnected ? 1 : 0.45)
                    } else if state.isConnected {
                        ProgressView().frame(maxWidth: .infinity)
                    }

                    if state.isConnected {
                        Button {
                            store.send(.showScreen(true))
                        } label: {
                            Label("Ver pantalla", systemImage: "display")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .prominentButtonStyle()
                        .accessibilityIdentifier("screen.open")
                        PhoneScreenButton()
                        AudioIndicator(store: session.audio)
                        // Only if you've added your own actions on the Mac.
                        if !state.actions.isEmpty { QuickActionsSection(store: store) }
                        SystemSection(store: store)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .animation(.default, value: state.notice)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(state.title)
            .refreshable { await store.perform(.refresh) }
            .toolbar { moreMenu }
            .fullScreenCover(isPresented: Binding(get: { state.showingScreen }, set: { store.send(.showScreen($0)) })) {
                ScreenView(
                    store: session.makeScreen(), audio: session.audio, clipboard: session.clipboard,
                    makeVideo: session.makeScreenVideo, makePermissions: session.makePermissions
                )
            }
            // «Back to the app» from the floating window opens the screen view again.
            .onChange(of: session.audio.state.reopenScreen, initial: true) { _, reopen in
                if reopen, !state.showingScreen { store.send(.showScreen(true)) }
            }
            .sheet(item: Binding(get: { state.toolSheet }, set: { store.send(.openTool($0)) })) { sheet in
                MacToolSheet(store: session.makeTools(sheet))
            }
            .sheet(item: Binding(get: { state.result }, set: { if $0 == nil { store.send(.dismissResult) } })) { result in
                ActionResultView(result: result, title: state.resultTitle)
            }
            .alert("No se pudo completar", isPresented: Binding(
                get: { state.errorMessage != nil }, set: { if !$0 { store.send(.dismissError) } }
            )) {
                Button("Vale", role: .cancel) {}
            } message: {
                Text(state.errorMessage ?? "")
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            LanguagePicker(language: $language)
            Button("Olvidar este Mac", systemImage: "trash", role: .destructive) { store.send(.askToForget(true)) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Más opciones")
        .accessibilityIdentifier("moreMenu")
        .confirmationDialog(
            "¿Olvidar \(state.mac.name)?",
            isPresented: Binding(get: { state.confirmingForget }, set: { store.send(.askToForget($0)) }),
            titleVisibility: .visible
        ) {
            Button("Olvidar", role: .destructive, action: forget)
        } message: {
            // swiftlint:disable:next line_length
            Text("Tendrás que volver a escanear el código QR para conectarte. Si el Mac está encendido, también dejará de aceptar este iPhone; si no, bórralo luego desde su menú.")
        }
    }
}

extension ActionResult: @retroactive Identifiable {
    public var id: String { "\(actionID)-\(duration)" }
}
