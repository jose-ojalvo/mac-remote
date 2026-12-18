import AgentCore
import RemoteKit
import SwiftUI

struct MenuContentView: View {
    @Bindable var store: AgentStore
    @Environment(\.openWindow) private var openWindow
    @State private var permissions = PermissionsAssistant.current

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if let error = store.startupError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            if !store.sharingPhones.isEmpty {
                screenSharing
            }

            ForEach(store.broadcastingPhones.sorted(), id: \.self) { phoneID in
                phoneBroadcast(phoneID)
            }

            devices

            Toggle(isOn: Binding(get: { store.keepAwake }, set: { store.setKeepAwake($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mantener el Mac despierto")
                    Text(store.lidClosed == .on
                        ? "Modo tapa cerrada activado: no se dormirá ni con la tapa cerrada."
                        : "Déjalo enchufado y con la tapa abierta: al cerrarla, macOS lo duerme (salvo con el modo tapa cerrada, en Ajustes → Experimental).") // swiftlint:disable:this line_length
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                if !permissions.allGranted {
                    MenuButton(title: L("Permitir ver la pantalla…"), symbol: "exclamationmark.shield") {
                        PermissionsAssistant.show()
                    }
                    .foregroundStyle(.orange)
                }
                MenuButton(title: L("Emparejar iPhone…"), symbol: "qrcode") {
                    store.startPairing()
                    openWindow(id: "pairing")
                    NSApp.activate()
                }
                MenuButton(title: L("Editar acciones rápidas…"), symbol: "bolt") {
                    store.prepareActionsFile()
                    NSWorkspace.shared.open(AgentPaths.actions)
                }
                SettingsLink {
                    Label("Ajustes…", systemImage: "gearshape")
                }
                .buttonStyle(MenuRowStyle())
                .simultaneousGesture(TapGesture().onEnded {
                    closeMenu()
                    NSApp.activate()
                })
                MenuButton(title: L("Salir de Mac Remote"), symbol: "power") {
                    NSApp.terminate(nil)
                }
            }
            // Rows carry their own margin for the highlight: that way the text stays aligned.
            .padding(.horizontal, -8)
        }
        .padding(16)
        .frame(width: 320)
        .task {
            while !Task.isCancelled {
                permissions = PermissionsAssistant.current
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "macbook.and.iphone")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mac Remote").font(.headline)
                HStack(spacing: 6) {
                    Circle().fill(serverColor).frame(width: 7, height: 7)
                    Text(serverText).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Always visible while someone is viewing the screen, listening to the sound or talking through the
    /// microphone, with a button to cut it all off.
    private var screenSharing: some View {
        HStack(spacing: 10) {
            Image(systemName: store.screenViewers.isEmpty ? "speaker.wave.2.fill" : "eye.fill")
                .foregroundStyle(.white)
                .padding(6)
                .background(Circle().fill(.red))
            VStack(alignment: .leading, spacing: 1) {
                Text(store.sharingSummary).font(.callout.weight(.semibold))
                Text(store.sharingPhones.map(store.deviceName).sorted().joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cortar") { store.stopSharingScreen() }
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.red.opacity(0.12)))
    }

    /// An iPhone showing its screen here: bring its window back, or stop it.
    private func phoneBroadcast(_ phoneID: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone")
                .foregroundStyle(.white)
                .padding(6)
                .background(Circle().fill(.blue))
            VStack(alignment: .leading, spacing: 1) {
                Text("Pantalla del iPhone").font(.callout.weight(.semibold))
                Text(store.deviceName(phoneID)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Mostrar") { store.showPhoneScreen(phoneID) }
                .controlSize(.small)
            Button("Cortar") { store.stopPhoneScreen(phoneID) }
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.blue.opacity(0.12)))
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("iPhones emparejados").font(.caption).foregroundStyle(.secondary)
            if store.trustedDevices.isEmpty {
                Text("Ninguno todavía. Empareja tu iPhone con el código QR.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.trustedDevices) { device in
                    HStack {
                        Image(systemName: "iphone")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name)
                            Text(store.connectedPhones.contains(device.id) ? L("Conectado ahora") : lastSeenText(device))
                                .font(.caption)
                                .foregroundStyle(store.connectedPhones.contains(device.id) ? .green : .secondary)
                        }
                        Spacer()
                        RemoveButton { store.revoke(device) }
                    }
                }
            }
        }
    }

    private func lastSeenText(_ device: TrustedDevice) -> String {
        guard let lastSeen = device.lastSeen else { return L("Nunca conectado") }
        let when = lastSeen.formatted(.relative(presentation: .named).locale(Localization.currentLocale))
        return L("Última vez \(when)")
    }

    private var serverColor: Color {
        switch store.serverState {
        case .connected: .green
        case .connecting: .orange
        case .disconnected: .red
        }
    }

    private var serverText: String {
        switch store.serverState {
        case .connected: L("Disponible para conexiones remotas")
        case .connecting: L("Conectando con el servidor…")
        case .disconnected: L("Sin conexión con el servidor")
        }
    }
}

/// Closes the menu bar menu (as a macOS menu does when you choose an option).
@MainActor
func closeMenu() {
    NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtra") }?.close()
}

private struct MenuButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button {
            closeMenu()
            action()
        } label: {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(MenuRowStyle())
    }
}

/// Menu row: highlights on hover and darkens when pressed, like in macOS.
struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let highlighted = hovering && isEnabled
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(highlighted ? Color.accentColor.opacity(configuration.isPressed ? 0.75 : 1) : .clear)
                )
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Remove an iPhone: gray at rest, red on hover.
private struct RemoveButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(hovering ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .scaleEffect(hovering ? 1.1 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.1), value: hovering)
        .help("Quitar acceso a este iPhone")
        .accessibilityLabel("Quitar acceso a este iPhone")
    }
}
