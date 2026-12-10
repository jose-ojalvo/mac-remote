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

            devices

            Toggle(isOn: Binding(get: { store.keepAwake }, set: { store.setKeepAwake($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mantener el Mac despierto")
                    Text(store.lidClosed == .on
                         ? "Modo tapa cerrada activado: no se dormirá ni con la tapa cerrada."
                         : "Déjalo enchufado y con la tapa abierta: al cerrarla, macOS lo duerme (salvo con el modo tapa cerrada, en Ajustes → Experimental).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                if !permissions.allGranted {
                    MenuButton(title: "Permitir ver la pantalla…", symbol: "exclamationmark.shield") {
                        PermissionsAssistant.show()
                    }
                    .foregroundStyle(.orange)
                }
                MenuButton(title: "Emparejar iPhone…", symbol: "qrcode") {
                    store.startPairing()
                    openWindow(id: "pairing")
                    NSApp.activate()
                }
                MenuButton(title: "Editar acciones rápidas…", symbol: "bolt") {
                    _ = ActionRunner.load()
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
                MenuButton(title: "Salir de Mac Remote", symbol: "power") {
                    NSApp.terminate(nil)
                }
            }
            // Las filas llevan su propio margen para el resaltado: así el texto sigue alineado.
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

    /// Siempre a la vista mientras alguien mira la pantalla, oye el sonido o habla por el
    /// micrófono, con un botón para cortarlo todo.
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

    @ViewBuilder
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
                            Text(store.connectedPhones.contains(device.id) ? "Conectado ahora" : lastSeenText(device))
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
        guard let lastSeen = device.lastSeen else { return "Nunca conectado" }
        return "Última vez " + lastSeen.formatted(.relative(presentation: .named))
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
        case .connected: "Disponible para conexiones remotas"
        case .connecting: "Conectando con el servidor…"
        case .disconnected: "Sin conexión con el servidor"
        }
    }
}

/// Cierra el menú de la barra (como hace un menú de macOS al elegir una opción).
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

/// Fila de menú: se resalta al pasar el ratón y se oscurece al pulsar, como en macOS.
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

/// Quitar un iPhone: gris en reposo, rojo al pasar por encima.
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
