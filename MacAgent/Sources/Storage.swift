import Foundation
import RemoteKit

/// Modo de pruebas automáticas (solo en compilaciones Debug, con MACREMOTE_TEST_HOME):
/// carpeta de datos aparte, ajustes aparte, emparejamiento siempre abierto y bloquear,
/// apagar la pantalla o reiniciar solo se anotan en power.log.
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

    /// En pruebas, el fichero test-missing-permissions simula permisos sin conceder
    /// («screen», «accessibility» o los dos, uno por línea).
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

/// Carpeta de datos del agente: ~/Library/Application Support/MacRemote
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
    /// Solo en modo de pruebas.
    static let pairingLink = directory.appendingPathComponent("pairing-link.txt")
    static let powerLog = directory.appendingPathComponent("power.log")
    /// Solo en modo de pruebas: ratón, teclado y pantalla compartida.
    static let inputLog = directory.appendingPathComponent("input.log")
    static let pairingRequest = directory.appendingPathComponent("pairing-request.json")
    static let pairingDecision = directory.appendingPathComponent("pairing-decision")
}

/// Clave privada del Mac.
///
/// Se guarda en un fichero legible solo por tu usuario (0600). Mientras el agente se firme
/// "para ejecutar en local", cada compilación cambia su firma y el llavero de macOS pediría
/// permiso en cada arranque. Cuando se firme con Developer ID conviene moverla al llavero.
enum IdentityStore {
    static func loadOrCreate() throws -> DeviceIdentity {
        // Si el fichero existe pero no se puede leer, no lo sustituimos: una clave nueva
        // cambiaría el id del Mac y todos los iPhones emparejados dejarían de encontrarlo.
        if FileManager.default.fileExists(atPath: AgentPaths.identity.path) {
            return try DeviceIdentity(rawRepresentation: Data(contentsOf: AgentPaths.identity))
        }
        let identity = DeviceIdentity()
        try identity.privateKey.rawRepresentation.write(to: AgentPaths.identity, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AgentPaths.identity.path)
        return identity
    }
}

/// iPhones emparejados con este Mac.
struct TrustedDevice: Codable, Identifiable, Equatable {
    var id: String { DeviceIdentity.deviceID(for: publicKey) }
    var publicKey: Data
    var name: String
    var pairedAt: Date
    var lastSeen: Date?
}

enum TrustedDeviceStore {
    static func load() -> [TrustedDevice] {
        guard let data = try? Data(contentsOf: AgentPaths.trustedDevices) else { return [] }
        if let devices = try? JSONDecoder().decode([TrustedDevice].self, from: data) { return devices }
        // Ilegible: lo apartamos en lugar de sobrescribirlo con la lista vacía al guardar.
        let backup = AgentPaths.directory.appendingPathComponent("trusted-devices.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: AgentPaths.trustedDevices, to: backup)
        return []
    }

    static func save(_ devices: [TrustedDevice]) {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        try? data.write(to: AgentPaths.trustedDevices, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AgentPaths.trustedDevices.path)
    }
}

enum AgentSettings {
    private static let serverKey = "signalingServer"
    /// El servidor desplegado se fija al compilar (MACREMOTE_SERVER_HOST en Config/Local.xcconfig,
    /// lo escribe scripts/deploy.sh). Sin él, el servidor local de desarrollo.
    static let defaultServer: URL = {
        if let host = Bundle.main.object(forInfoDictionaryKey: "MacRemoteServerHost") as? String,
           !host.isEmpty, !host.contains("$"), let url = URL(string: "https://\(host)") {
            return url
        }
        return URL(string: "http://localhost:8787")!
    }()

    /// En modo de pruebas no tocamos los ajustes de verdad.
    private static let defaults: UserDefaults = TestMode.isActive
        ? UserDefaults(suiteName: "com.joseojalvo.macremote.agent.tests")!
        : .standard

    static var server: URL {
        get {
            if let server = TestMode.server { return server }
            // Admite también una cadena (por ejemplo, escrita con `defaults write`).
            if let text = defaults.string(forKey: serverKey), let url = URL(string: text), url.host != nil { return url }
            return defaults.url(forKey: serverKey) ?? defaultServer
        }
        set { defaults.set(newValue, forKey: serverKey) }
    }

    static var keepAwake: Bool {
        get { defaults.bool(forKey: "keepAwake") }
        set { defaults.set(newValue, forKey: "keepAwake") }
    }

    /// Si el modo tapa cerrada estaba encendido (para recuperarlo al arrancar).
    static var lidClosedWanted: Bool {
        get { defaults.bool(forKey: "lidClosedWanted") }
        set { defaults.set(newValue, forKey: "lidClosedWanted") }
    }

    static func resetForTests() {
        guard TestMode.isActive else { return }
        defaults.removePersistentDomain(forName: "com.joseojalvo.macremote.agent.tests")
    }
}
