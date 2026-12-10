import RemoteKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var store: AgentStore
    @State private var serverText = ""
    @State private var serverError: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var changingLidClosed = false
    @State private var lidClosedError: String?
    @State private var canCapture = ScreenStreamer.hasCapturePermission
    @State private var canControl = InputInjector.canControl
    @State private var canAutomate = PowerControl.automationPermission()
    @State private var micInstalled = MicrophoneBridge.isInstalled
    @State private var changingMic = false
    @State private var micError: String?

    var body: some View {
        Form {
            Section("Servidor de enlace") {
                TextField("URL", text: $serverText, prompt: Text("https://tu-servidor.workers.dev"))
                    .onSubmit(saveServer)
                HStack {
                    if let serverError {
                        Text(serverError).foregroundStyle(.red).font(.caption)
                    }
                    Spacer()
                    Button("Guardar", action: saveServer)
                }
                Text("Los iPhones ya emparejados usan la dirección que llevaba su QR. Si la cambias, vuelve a emparejarlos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Arranque") {
                Toggle("Abrir Mac Remote al iniciar sesión", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }

            Section("Permisos") {
                PermissionRow(title: "Reiniciar desde el iPhone", granted: canAutomate == true) {
                    if canAutomate == false {
                        openPrivacyPane("Privacy_Automation")
                    } else {
                        store.requestAutomationPermission()
                    }
                }
                PermissionRow(title: "Ver la pantalla desde el iPhone", granted: canCapture) {
                    CGRequestScreenCaptureAccess()
                    openPrivacyPane("Privacy_ScreenCapture")
                }
                PermissionRow(title: "Controlar ratón y teclado", granted: canControl) {
                    InputInjector.requestControlPermission()
                    openPrivacyPane("Privacy_Accessibility")
                }
                HStack {
                    Text("macOS pide estos permisos delante del Mac. El asistente te guía paso a paso y repara un permiso que se haya quedado viejo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Abrir asistente…") { PermissionsAssistant.show() }
                }
            }

            Section("Micrófono del iPhone") {
                LabeledContent {
                    if micInstalled {
                        HStack {
                            Label("Instalado", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Button("Quitar") { changeMicrophone(install: false) }
                                .disabled(changingMic)
                        }
                    } else {
                        Button("Instalar…") { changeMicrophone(install: true) }
                            .buttonStyle(.borderedProminent)
                            .disabled(changingMic)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Micrófono «Mac Remote (iPhone)»")
                        Text("Para hablar en una llamada del Mac (Teams, Zoom, FaceTime…) con el micrófono del iPhone o de tus AirPods. En la app de la llamada, elige «Mac Remote (iPhone)» como micrófono.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if changingMic { ProgressView().controlSize(.small) }
                if let micError {
                    Text(micError).foregroundStyle(.red).font(.caption)
                }
                Text("Se instala como un controlador de audio del Mac (igual que los de Zoom o Loopback) y macOS pide tu contraseña una vez. Al instalarlo o quitarlo, el sonido del Mac se corta un segundo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Experimental") {
                Toggle(isOn: Binding(
                    get: { store.lidClosed != .unavailable },
                    set: { allowed in changeLidClosedPermission(allowed) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Modo tapa cerrada desde el iPhone")
                        Text(lidClosedDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(changingLidClosed)
                if let lidClosedError {
                    Text(lidClosedError).foregroundStyle(.red).font(.caption)
                }
                Text("Al activarlo, macOS pide tu contraseña de administrador una vez para que el agente pueda ejecutar solo «pmset -a disablesleep 1/0». Con el modo encendido el Mac no se duerme nunca, ni con la tapa cerrada: no lo guardes en una funda o mochila. Se apaga solo si la batería baja del \(LidClosedPolicy.minimumBattery) % sin cargador. Al salir de Mac Remote también se apaga, y vuelve al abrirlo (por ejemplo, tras reiniciar). Con la tapa cerrada macOS apaga la pantalla integrada: para ver el Mac desde el iPhone hace falta un monitor o un adaptador HDMI de pantalla virtual.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Este Mac") {
                LabeledContent("Id", value: store.identity?.deviceID ?? "—")
                    .textSelection(.enabled)
                LabeledContent("Acciones") {
                    Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([AgentPaths.actions]) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear { serverText = store.server.absoluteString }
        .task {
            await store.refreshLidClosed()
            // Los permisos se conceden en Ajustes del Sistema: los vamos mirando mientras esto esté abierto.
            while !Task.isCancelled {
                canCapture = ScreenStreamer.hasCapturePermission
                canControl = InputInjector.canControl
                canAutomate = PowerControl.automationPermission()
                if !changingMic { micInstalled = MicrophoneBridge.isInstalled }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private var lidClosedDetail: String {
        switch store.lidClosed {
        case .unavailable: "Desactivado. El iPhone no puede usarlo."
        case .off: "Permitido. Ahora mismo, apagado: enciéndelo desde el iPhone."
        case .on: "Encendido: el Mac no se dormirá al cerrar la tapa."
        }
    }

    private func changeMicrophone(install: Bool) {
        changingMic = true
        micError = nil
        Task {
            do {
                if install { try await MicrophoneBridge.install() } else { try await MicrophoneBridge.uninstall() }
            } catch {
                if error.localizedDescription != "Cancelado." { micError = error.localizedDescription }
            }
            micInstalled = MicrophoneBridge.isInstalled
            changingMic = false
        }
    }

    private func changeLidClosedPermission(_ allowed: Bool) {
        changingLidClosed = true
        lidClosedError = nil
        Task {
            do {
                try await store.setLidClosedPermission(allowed)
            } catch {
                lidClosedError = error.localizedDescription
            }
            changingLidClosed = false
        }
    }

    private func saveServer() {
        let trimmed = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme, ["http", "https"].contains(scheme), url.host != nil else {
            serverError = "Escribe una URL completa, por ejemplo https://mac-remote.tu-cuenta.workers.dev"
            return
        }
        serverError = nil
        store.updateServer(url)
    }
}

private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let request: () -> Void

    var body: some View {
        LabeledContent(title) {
            if granted {
                Label("Concedido", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Conceder permiso", action: request)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
