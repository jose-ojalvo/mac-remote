import AgentCore
import AppKit
import Foundation
import IOKit.pwr_mgt
import RemoteKit

/// Keeping the Mac awake, locking it, turning off the display and restarting.
@MainActor
final class PowerControl: PowerControlling {
    private var assertionID: IOPMAssertionID = 0
    private(set) var keepAwake = false

    /// Prevents the Mac from sleeping due to inactivity. It doesn't prevent sleep when the lid closes:
    /// that's only avoided with an external display connected or with `sudo pmset -a disablesleep 1`.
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

    /// Wakes the display if it was off due to inactivity (so there's something to see).
    func wakeDisplay() {
        guard !TestMode.isActive else { return }
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Mac Remote: ver la pantalla desde el iPhone" as CFString, kIOPMUserActiveLocal, &id)
    }

    /// Locks the session just like ⌃⌘Q.
    func lockScreen() async throws {
        if recordForTests("lockScreen") { return }
        typealias LockFunction = @convention(c) () -> Void
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(handle, "SACLockScreenImmediate") {
            unsafeBitCast(symbol, to: LockFunction.self)()
            return
        }
        // If the private function disappeared in another macOS version, we turn off the
        // display, which locks if «Solicitar contraseña inmediatamente» (Require password immediately) is on.
        try await sleepDisplay()
    }

    func sleepDisplay() async throws {
        if recordForTests("sleepDisplay") { return }
        try await Self.run("/usr/bin/pmset", ["displaysleepnow"], timeout: 10)
    }

    /// Needs the Automation permission for «Eventos del Sistema» (System Events). If macOS is
    /// asking for it on screen (nobody there to accept it), osascript hangs:
    /// once the timeout passes we treat it as failed instead of telling the iPhone it's restarting.
    func restart() async throws {
        if TestMode.isActive {
            // In tests: the restart-fails file simulates macOS not accepting the command.
            if FileManager.default.fileExists(atPath: AgentPaths.directory.appendingPathComponent("restart-fails").path) {
                try await Self.run("/bin/sh", ["-c", "sleep 30"], timeout: 2)
            }
            _ = recordForTests("restart")
            return
        }
        try await Self.run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to restart"], timeout: 10)
    }

    // MARK: - Closed-lid mode (experimental)

    /// sudo rule that lets the agent run exactly these two commands without a password.
    static let sudoersFile = "/private/etc/sudoers.d/macremote-lidclosed"
    private nonisolated static let pmsetOn = ["/usr/bin/pmset", "-a", "disablesleep", "1"] // swiftlint:disable:this modifier_order
    private nonisolated static let pmsetOff = ["/usr/bin/pmset", "-a", "disablesleep", "0"] // swiftlint:disable:this modifier_order
    private var testLidClosed = false

    /// unavailable if the permission is missing; otherwise, whether `pmset` has sleep disabled.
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

    /// Looks for «SleepDisabled 1» in the output of `pmset -g`.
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

    /// When the agent exits we don't leave the Mac unable to sleep: without the agent it's pointless
    /// and it can overheat with the lid closed. It's synchronous because the app is terminating.
    nonisolated static func turnOffLidClosedBeforeQuitting() {
        guard !TestMode.isActive else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n"] + pmsetOff
        process.standardInput = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    /// Computed each time: it's written in the language of whoever reads it.
    nonisolated static var lidClosedUnavailable: NSError {
        NSError(domain: "PowerControl", code: 1, userInfo: [
            NSLocalizedDescriptionKey: L("El modo tapa cerrada no está activado en este Mac. Actívalo delante del Mac en Ajustes de Mac Remote → Experimental.") // swiftlint:disable:this line_length
        ])
    }

    /// Installs the sudo rule. macOS asks for the administrator password on screen.
    func installLidClosedPermission() async throws {
        let user = NSUserName()
        guard user.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw NSError(domain: "PowerControl", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L("Nombre de usuario no admitido: \(user)")
            ])
        }
        let rule = "# Mac Remote: modo tapa cerrada (experimental). Se quita desde Ajustes de Mac Remote.\n"
            + "\(user) ALL=(root) NOPASSWD: \(Self.pmsetOn.joined(separator: " ")), \(Self.pmsetOff.joined(separator: " "))\n"
        let draft = FileManager.default.temporaryDirectory.appendingPathComponent("macremote-lidclosed-\(UUID().uuidString)")
        try Data(rule.utf8).write(to: draft)
        defer { try? FileManager.default.removeItem(at: draft) }
        // visudo checks the syntax before installing: a broken rule would leave sudo unusable.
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
                      failure: L("No se pudo cambiar el permiso. ¿Cancelaste la contraseña de administrador?"))
    }

    /// Whether macOS allows controlling «Eventos del Sistema» (System Events, to restart). nil if not asked yet.
    static func automationPermission() -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        if TestMode.isActive { return true }
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.systemevents")
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
        switch status {
        case noErr: return true
        case OSStatus(errAEEventNotPermitted): return false
        case OSStatus(procNotFound):
            // macOS only answers if System Events is running. We launch it (invisibly) and the
            // next check already knows the answer.
            launchSystemEvents()
            return nil
        default: return nil // not asked yet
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

    /// In test mode the command is only logged to power.log.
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

    /// Runs off the main thread: the agent keeps responding in the meantime.
    /// Returns standard output (the commands we use write very little).
    @discardableResult
    private nonisolated static func run( // swiftlint:disable:this modifier_order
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
                NSLocalizedDescriptionKey: L("El Mac no confirmó la orden. Si es un reinicio, puede que macOS esté pidiendo el permiso de Automatización en pantalla: concédelo en Ajustes de Mac Remote la próxima vez que estés delante.") // swiftlint:disable:this line_length
            ])
        }
        guard status == 0 else {
            throw NSError(domain: "PowerControl", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: failure ?? L("El Mac no pudo completar la orden (código \(Int(status))). Puede que una app con cambios sin guardar lo haya impedido o que falte el permiso de Automatización.") // swiftlint:disable:this line_length
            ])
        }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self) // swiftlint:disable:this optional_data_string_conversion
    }
}
