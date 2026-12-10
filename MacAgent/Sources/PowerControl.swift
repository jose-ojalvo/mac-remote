import AppKit
import Foundation
import IOKit.pwr_mgt
import RemoteKit

/// Mantener el Mac despierto, bloquearlo, apagar la pantalla y reiniciar.
@MainActor
final class PowerControl {
    private var assertionID: IOPMAssertionID = 0
    private(set) var keepAwake = false

    /// Evita que el Mac se duerma por inactividad. No impide que se duerma al cerrar la tapa:
    /// eso solo se evita con pantalla externa conectada o con `sudo pmset -a disablesleep 1`.
    func setKeepAwake(_ enabled: Bool) {
        guard enabled != keepAwake else { return }
        if enabled {
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Mac Remote mantiene el Mac disponible para el acceso remoto" as CFString,
                &assertionID
            )
            keepAwake = result == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            keepAwake = false
        }
    }

    /// Enciende la pantalla si estaba apagada por inactividad (para que haya algo que ver).
    func wakeDisplay() {
        guard !TestMode.isActive else { return }
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Mac Remote: ver la pantalla desde el iPhone" as CFString, kIOPMUserActiveLocal, &id)
    }

    /// Bloquea la sesión igual que ⌃⌘Q.
    func lockScreen() async throws {
        if recordForTests("lockScreen") { return }
        typealias LockFunction = @convention(c) () -> Void
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(handle, "SACLockScreenImmediate") {
            unsafeBitCast(symbol, to: LockFunction.self)()
            return
        }
        // Si la función interna desapareciera en otra versión de macOS, apagamos la
        // pantalla, que bloquea si está activo «Solicitar contraseña inmediatamente».
        try await sleepDisplay()
    }

    func sleepDisplay() async throws {
        if recordForTests("sleepDisplay") { return }
        try await Self.run("/usr/bin/pmset", ["displaysleepnow"], timeout: 10)
    }

    /// Necesita el permiso de Automatización sobre «Eventos del Sistema». Si macOS lo está
    /// pidiendo en pantalla (nadie delante para aceptarlo), osascript se queda esperando:
    /// pasado el plazo lo damos por fallido en vez de decir al iPhone que se reinicia.
    func restart() async throws {
        if TestMode.isActive {
            // En pruebas: el fichero restart-fails simula que macOS no acepta la orden.
            if FileManager.default.fileExists(atPath: AgentPaths.directory.appendingPathComponent("restart-fails").path) {
                try await Self.run("/bin/sh", ["-c", "sleep 30"], timeout: 2)
            }
            _ = recordForTests("restart")
            return
        }
        try await Self.run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to restart"], timeout: 10)
    }

    // MARK: - Modo tapa cerrada (experimental)

    /// Regla de sudo que permite al agente ejecutar exactamente estas dos órdenes sin contraseña.
    static let sudoersFile = "/private/etc/sudoers.d/macremote-lidclosed"
    private nonisolated static let pmsetOn = ["/usr/bin/pmset", "-a", "disablesleep", "1"]
    private nonisolated static let pmsetOff = ["/usr/bin/pmset", "-a", "disablesleep", "0"]
    private var testLidClosed = false

    /// unavailable si falta el permiso; si no, si `pmset` tiene el reposo desactivado.
    func lidClosedState() async -> LidClosedMode {
        if TestMode.isActive {
            let marker = AgentPaths.directory.appendingPathComponent("lid-closed-available")
            guard FileManager.default.fileExists(atPath: marker.path) else { return .unavailable }
            return testLidClosed ? .on : .off
        }
        let allowed = (try? await Self.run("/usr/bin/sudo", ["-n", "-l"] + Self.pmsetOn, timeout: 5)) != nil
        guard allowed else { return .unavailable }
        let settings = (try? await Self.run("/usr/bin/pmset", ["-g"], timeout: 5)) ?? ""
        return Self.sleepDisabled(inPmsetOutput: settings) ? .on : .off
    }

    /// Busca «SleepDisabled 1» en la salida de `pmset -g`.
    nonisolated static func sleepDisabled(inPmsetOutput output: String) -> Bool {
        output.split(separator: "\n").contains { line in
            let parts = line.split(whereSeparator: \.isWhitespace)
            return parts.first == "SleepDisabled" && parts.last == "1"
        }
    }

    func setLidClosed(_ enabled: Bool) async throws {
        if TestMode.isActive {
            guard await lidClosedState() != .unavailable else { throw Self.lidClosedUnavailable }
            testLidClosed = enabled
            _ = recordForTests(enabled ? "lidClosed on" : "lidClosed off")
            return
        }
        do {
            try await Self.run("/usr/bin/sudo", ["-n"] + (enabled ? Self.pmsetOn : Self.pmsetOff), timeout: 10)
        } catch {
            throw await lidClosedState() == .unavailable ? Self.lidClosedUnavailable : error
        }
    }

    /// Al salir del agente no dejamos el Mac sin poder dormirse: sin agente no sirve de nada
    /// y puede calentarse con la tapa cerrada. Es síncrono porque la app está terminando.
    nonisolated static func turnOffLidClosedBeforeQuitting() {
        guard !TestMode.isActive else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n"] + pmsetOff
        process.standardInput = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    static let lidClosedUnavailable = NSError(domain: "PowerControl", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "El modo tapa cerrada no está activado en este Mac. Actívalo delante del Mac en Ajustes de Mac Remote → Experimental.",
    ])

    /// Instala la regla de sudo. macOS pide la contraseña de administrador en pantalla.
    func installLidClosedPermission() async throws {
        let user = NSUserName()
        guard user.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw NSError(domain: "PowerControl", code: 2, userInfo: [NSLocalizedDescriptionKey: "Nombre de usuario no admitido: \(user)"])
        }
        let rule = "# Mac Remote: modo tapa cerrada (experimental). Se quita desde Ajustes de Mac Remote.\n"
            + "\(user) ALL=(root) NOPASSWD: \(Self.pmsetOn.joined(separator: " ")), \(Self.pmsetOff.joined(separator: " "))\n"
        let draft = FileManager.default.temporaryDirectory.appendingPathComponent("macremote-lidclosed-\(UUID().uuidString)")
        try Data(rule.utf8).write(to: draft)
        defer { try? FileManager.default.removeItem(at: draft) }
        // visudo comprueba la sintaxis antes de instalar: una regla rota dejaría sudo inservible.
        try await Self.runAsAdministrator(
            "/usr/sbin/visudo -cf '\(draft.path)' && /usr/bin/install -m 0440 -o root -g wheel '\(draft.path)' \(Self.sudoersFile)"
        )
    }

    func removeLidClosedPermission() async throws {
        try await Self.runAsAdministrator("/usr/bin/pmset -a disablesleep 0; /bin/rm -f \(Self.sudoersFile)")
    }

    private static func runAsAdministrator(_ command: String) async throws {
        guard !command.contains("\""), !command.contains("\\") else { throw lidClosedUnavailable }
        let script = "do shell script \"\(command)\" with administrator privileges"
        try await run("/usr/bin/osascript", ["-e", script], timeout: 120,
                      failure: "No se pudo cambiar el permiso. ¿Cancelaste la contraseña de administrador?")
    }

    /// Si macOS deja controlar «Eventos del Sistema» (para reiniciar). nil si aún no se ha preguntado.
    static func automationPermission() -> Bool? {
        if TestMode.isActive { return true }
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.systemevents")
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
        switch status {
        case noErr: return true
        case OSStatus(errAEEventNotPermitted): return false
        case OSStatus(procNotFound):
            // macOS solo responde si Eventos del Sistema está abierto. Lo abrimos (no se ve) y la
            // siguiente comprobación ya sabe la respuesta.
            launchSystemEvents()
            return nil
        default: return nil // todavía no se ha preguntado
        }
    }

    private static var launchingSystemEvents = false

    private static func launchSystemEvents() {
        guard !launchingSystemEvents,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systemevents") else { return }
        launchingSystemEvents = true
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            DispatchQueue.main.async { launchingSystemEvents = false }
        }
    }

    func requestAutomationPermission() {
        Task { try? await Self.run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to get name"], timeout: 120) }
    }

    /// En modo de pruebas solo se anota la orden en power.log.
    private func recordForTests(_ command: String) -> Bool {
        guard TestMode.isActive else { return false }
        let line = Data("\(command)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: AgentPaths.powerLog) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: AgentPaths.powerLog)
        }
        return true
    }

    /// Ejecuta fuera del hilo principal: el agente sigue atendiendo mientras tanto.
    /// Devuelve la salida estándar (las órdenes que usamos escriben muy poco).
    @discardableResult
    private nonisolated static func run(
        _ path: String, _ arguments: [String], timeout: TimeInterval, failure: String? = nil
    ) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let status: Int32? = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let deadline = Date().addingTimeInterval(timeout)
                while process.isRunning, Date() < deadline { usleep(50_000) }
                if process.isRunning {
                    process.terminate()
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: process.terminationStatus)
                }
            }
        }
        guard let status else {
            throw NSError(domain: "PowerControl", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "El Mac no confirmó la orden. Si es un reinicio, puede que macOS esté pidiendo el permiso de Automatización en pantalla: concédelo en Ajustes de Mac Remote la próxima vez que estés delante.",
            ])
        }
        guard status == 0 else {
            throw NSError(domain: "PowerControl", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: failure ?? "El Mac no pudo completar la orden (código \(status)). Puede que una app con cambios sin guardar lo haya impedido o que falte el permiso de Automatización.",
            ])
        }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
