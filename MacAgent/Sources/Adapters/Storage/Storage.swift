import AgentCore
import Foundation
import RemoteKit

/// Automated test mode (Debug builds only, with MACREMOTE_TEST_HOME):
/// separate data folder, separate settings, pairing always open, and locking,
/// turning off the display or restarting are only logged to power.log.
enum TestMode {
    static let home: URL? = {
        #if DEBUG
            guard let path = ProcessInfo.processInfo.environment["MACREMOTE_TEST_HOME"], !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        #else
            return nil
        #endif
    }()

    static var isActive: Bool { home != nil }

    /// The test scripts stop the agent with SIGTERM: exiting normally lets it write its
    /// coverage data (an instrumented build only saves it on exit).
    private nonisolated(unsafe) static var terminateSource: DispatchSourceSignal? // swiftlint:disable:this modifier_order

    static func exitCleanlyOnTerminate() {
        guard isActive, terminateSource == nil else { return }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { exit(0) }
        source.resume()
        terminateSource = source
    }

    /// In tests, the test-missing-permissions file simulates permissions not granted
    /// («screen», «accessibility» or both, one per line).
    static func lacks(_ permission: String) -> Bool {
        guard let home, let text = try? String(contentsOf: home.appendingPathComponent("test-missing-permissions"), encoding: .utf8) else {
            return false
        }
        return text.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == permission }
    }

    static var server: URL? {
        #if DEBUG
            ProcessInfo.processInfo.environment["MACREMOTE_TEST_SERVER"].flatMap(URL.init(string:))
        #else
            nil
        #endif
    }
}

/// The agent's data folder: ~/Library/Application Support/MacRemote
enum AgentPaths {
    static let directory: URL = {
        let url = TestMode.home ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacRemote", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }()

    static let identity = directory.appendingPathComponent("identity.key")
    static let trustedDevices = directory.appendingPathComponent("trusted-devices.json")
    static let actions = directory.appendingPathComponent("actions.json")
    /// Test mode only.
    static let pairingLink = directory.appendingPathComponent("pairing-link.txt")
    static let powerLog = directory.appendingPathComponent("power.log")
    /// Test mode only: mouse, keyboard and shared screen.
    static let inputLog = directory.appendingPathComponent("input.log")
    static let pairingRequest = directory.appendingPathComponent("pairing-request.json")
    static let pairingDecision = directory.appendingPathComponent("pairing-decision")
}

/// The Mac's private key.
///
/// Stored in a file readable only by your user (0600). While the agent is signed
/// "to run locally", every build changes its signature and the macOS keychain would ask
/// for permission on every launch. Once it's signed with Developer ID it should move to the keychain.
enum IdentityStore {
    static func loadOrCreate() throws -> DeviceIdentity {
        // If the file exists but can't be read, we don't replace it: a new key
        // would change the Mac's id and every paired iPhone would stop finding it.
        if FileManager.default.fileExists(atPath: AgentPaths.identity.path) {
            return try DeviceIdentity(rawRepresentation: Data(contentsOf: AgentPaths.identity))
        }
        let identity = DeviceIdentity()
        try identity.privateKey.rawRepresentation.write(to: AgentPaths.identity, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AgentPaths.identity.path)
        return identity
    }
}

/// iPhones paired with this Mac, in trusted-devices.json.
struct TrustedDeviceStore: TrustStore {
    func load() -> [TrustedDevice] {
        guard let data = try? Data(contentsOf: AgentPaths.trustedDevices) else { return [] }
        if let devices = try? JSONDecoder().decode([TrustedDevice].self, from: data) { return devices }
        // Unreadable: we move it aside instead of overwriting it with the empty list on save.
        let backup = AgentPaths.directory.appendingPathComponent("trusted-devices.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: AgentPaths.trustedDevices, to: backup)
        return []
    }

    func save(_ devices: [TrustedDevice]) {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        try? data.write(to: AgentPaths.trustedDevices, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AgentPaths.trustedDevices.path)
    }
}

enum AgentSettings {
    private static let serverKey = "signalingServer"
    /// The deployed server is fixed at build time (MACREMOTE_SERVER_HOST in Config/Local.xcconfig,
    /// written by scripts/deploy.sh). Without it, the local development server.
    static let defaultServer: URL = {
        if let host = Bundle.main.object(forInfoDictionaryKey: "MacRemoteServerHost") as? String,
           !host.isEmpty, !host.contains("$"), let url = URL(string: "https://\(host)") {
            return url
        }
        return URL(string: "http://localhost:8787")!
    }()

    /// In test mode we don't touch the real settings.
    private static let defaults: UserDefaults = TestMode.isActive
        // A valid suite name: never nil (and falling back to .standard would touch the real settings).
        // swiftlint:disable:next force_unwrapping
        ? UserDefaults(suiteName: "com.joseojalvo.macremote.agent.tests")!
        : .standard

    static var server: URL {
        get {
            if let server = TestMode.server { return server }
            // Also accepts a string (for example, written with `defaults write`).
            if let text = defaults.string(forKey: serverKey), let url = URL(string: text), url.host != nil { return url }
            return defaults.url(forKey: serverKey) ?? defaultServer
        }
        set { defaults.set(newValue, forKey: serverKey) }
    }

    static var keepAwake: Bool {
        get { defaults.bool(forKey: "keepAwake") }
        set { defaults.set(newValue, forKey: "keepAwake") }
    }

    /// Whether closed-lid mode was on (to restore it at launch).
    static var lidClosedWanted: Bool {
        get { defaults.bool(forKey: "lidClosedWanted") }
        set { defaults.set(newValue, forKey: "lidClosedWanted") }
    }

    static func resetForTests() {
        guard TestMode.isActive else { return }
        defaults.removePersistentDomain(forName: "com.joseojalvo.macremote.agent.tests")
    }
}

/// The agent's settings as the core sees them.
@MainActor
final class SettingsPreferences: AgentPreferences {
    var keepAwake: Bool {
        get { AgentSettings.keepAwake }
        set { AgentSettings.keepAwake = newValue }
    }

    var lidClosedWanted: Bool {
        get { AgentSettings.lidClosedWanted }
        set { AgentSettings.lidClosedWanted = newValue }
    }
}
