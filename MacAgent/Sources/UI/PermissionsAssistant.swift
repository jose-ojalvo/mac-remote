import AgentCore
import AppKit
import RemoteKit
import SwiftUI

/// Assistant for giving Mac Remote the macOS permissions it needs to view and control
/// the screen from the iPhone. It opens on its own when an iPhone needs it, from the menu or from Settings.
@MainActor
enum PermissionsAssistant {
    private static var window: NSWindow?
    private static let reopenKey = "reopenPermissionsAssistant"

    static var current: ScreenPermissions {
        ScreenPermissions(screenRecording: ScreenStreamer.hasCapturePermission, accessibility: InputInjector.canControl)
    }

    static func show() {
        guard !TestMode.isActive else {
            InputInjector.recordForTests("permissions assistant")
            return
        }
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PermissionsAssistantView()))
            window.title = L("Permisos para ver el Mac")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            Self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// After reopening the app (macOS asks for this when granting Screen Recording), returns to the assistant.
    static func showIfReopened() {
        guard UserDefaults.standard.bool(forKey: reopenKey) else { return }
        UserDefaults.standard.removeObject(forKey: reopenKey)
        show()
    }

    /// Quits and reopens Mac Remote: macOS only applies Screen Recording on relaunch.
    static func relaunch() {
        UserDefaults.standard.set(true, forKey: reopenKey)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }

    /// A permission granted to an earlier version of the app may still be ticked in System
    /// Settings without being valid for this one. The entry is reset so macOS asks again.
    static func reset(_ service: String) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service, bundleID]
        try? process.run()
        process.waitUntilExit()
    }

    static func openPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The core's view of the permissions and their assistant.
@MainActor
final class PermissionsAssistantGuide: PermissionsGuiding {
    var current: ScreenPermissions { PermissionsAssistant.current }
    var canCapture: Bool { ScreenStreamer.hasCapturePermission }
    func show() { PermissionsAssistant.show() }
}

private struct PermissionsAssistantView: View {
    @State private var permissions = PermissionsAssistant.current
    /// Screen Recording was already requested: if it still isn't valid, it most likely needs a relaunch.
    @State private var askedCapture = false
    @State private var askedControl = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: permissions.allGranted ? "checkmark.seal.fill" : "iphone.and.arrow.forward")
                    .font(.system(size: 34))
                    .foregroundStyle(permissions.allGranted ? .green : .accentColor)
                    .symbolEffect(.bounce, value: permissions.allGranted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(permissions.allGranted ? "Todo listo" : "Prepara el Mac para verlo desde el iPhone")
                        .font(.title3.weight(.semibold))
                    Text(permissions.allGranted
                        ? "Ya puedes ver y controlar este Mac desde el iPhone."
                        : "macOS solo deja dar estos permisos aquí, delante del Mac. Es una vez.")
                        .foregroundStyle(.secondary)
                }
            }

            StepCard(
                number: 1,
                title: L("Ver la pantalla"),
                detail: L("Permiso de Grabación de pantalla. Activa «Mac Remote» en la lista. Cuando macOS lo pida, elige «Salir y volver a abrir»."), // swiftlint:disable:this line_length
                granted: permissions.screenRecording
            ) {
                Button("Permitir…") {
                    askedCapture = true
                    CGRequestScreenCaptureAccess()
                    PermissionsAssistant.openPane("Privacy_ScreenCapture")
                }
                .buttonStyle(.borderedProminent)
                if askedCapture {
                    Button("Ya lo activé: reabrir Mac Remote") { PermissionsAssistant.relaunch() }
                }
            } trouble: {
                Button("Reparar") {
                    PermissionsAssistant.reset("ScreenCapture")
                    askedCapture = true
                    CGRequestScreenCaptureAccess()
                    PermissionsAssistant.openPane("Privacy_ScreenCapture")
                }
            }

            StepCard(
                number: 2,
                title: L("Usar ratón y teclado"),
                detail: L("Permiso de Accesibilidad. Activa «Mac Remote» en la lista (macOS pedirá tu contraseña o Touch ID). Si no aparece, pulsa + y elige Mac Remote en Aplicaciones."), // swiftlint:disable:this line_length
                granted: permissions.accessibility
            ) {
                Button("Permitir…") {
                    askedControl = true
                    InputInjector.requestControlPermission()
                    PermissionsAssistant.openPane("Privacy_Accessibility")
                }
                .buttonStyle(.borderedProminent)
            } trouble: {
                Button("Reparar") {
                    PermissionsAssistant.reset("Accessibility")
                    askedControl = true
                    InputInjector.requestControlPermission()
                    PermissionsAssistant.openPane("Privacy_Accessibility")
                }
            }

            HStack {
                Text(permissions.allGranted ? "En el iPhone, vuelve a abrir «Ver pantalla»." : "Esta ventana se actualiza sola al conceder cada permiso.") // swiftlint:disable:this line_length
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(permissions.allGranted ? "Hecho" : "Más tarde") { NSApp.keyWindow?.close() }
                    .keyboardShortcut(permissions.allGranted ? .defaultAction : .cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .animation(.default, value: permissions)
        .task {
            while !Task.isCancelled {
                permissions = PermissionsAssistant.current
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

private struct StepCard<Actions: View, Trouble: View>: View {
    let number: Int
    let title: String
    let detail: String
    let granted: Bool
    @ViewBuilder let actions: Actions
    @ViewBuilder let trouble: Trouble

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(granted ? Color.green : Color.accentColor.opacity(0.15))
                if granted {
                    Image(systemName: "checkmark").font(.headline).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.headline).foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    if granted {
                        Text("Concedido").font(.callout.weight(.medium)).foregroundStyle(.green)
                    }
                }
                if !granted {
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) { actions }
                    HStack(spacing: 4) {
                        Text("¿Ya está activado y no funciona?")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        trouble
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    .help("Quita el permiso guardado (puede ser de una versión anterior de la app) y lo vuelve a pedir.")
                }
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
