import Foundation

/// Protocolo de control que viaja por el canal de datos WebRTC ya cifrado.
///
/// El iPhone solo puede pedir operaciones de esta lista cerrada: nunca manda comandos
/// arbitrarios. Las acciones rápidas se definen en el Mac y el iPhone solo elige cuál.
public enum ControlRequest: Codable, Equatable, Sendable {
    case status
    case listActions
    case runAction(id: String)
    case lockScreen
    case sleepDisplay
    case setKeepAwake(Bool)
    /// Experimental: que el Mac no se duerma ni con la tapa cerrada (pmset disablesleep).
    case setLidClosedMode(Bool)
    case restart
    /// Empieza a mandar una pantalla por la pista de vídeo (nil: la principal, o la que ya se
    /// estaba viendo). Si ya se mandaba otra, cambia a esta. Responde `.screen` o `.failure`.
    case startScreen(displayID: UInt32? = nil)
    case stopScreen
    /// Qué permisos de macOS tiene el agente para compartir la pantalla. Responde `.permissions`.
    case screenPermissions
    /// Abre en el Mac el asistente que guía para conceder esos permisos. Responde `.ok`.
    case showPermissionsAssistant
    /// Empieza o deja de mandar lo que suena en el Mac por el canal de audio. Responde `.ok`.
    case setMacSound(Bool)
    /// Empieza o deja de usar lo que llega del micrófono del iPhone como micrófono del Mac
    /// («Mac Remote» en las apps). Responde `.ok`, o `.failure` si falta instalarlo en el Mac.
    case setPhoneMicrophone(Bool)
    /// Herramientas fijas del Mac (disco, procesos, memoria, batería, vaciar la papelera), que
    /// el iPhone abre desde las tarjetas de estado. Responde `.actionResult`.
    case macTool(MacTool)
    /// Pone texto en el portapapeles del Mac y, con `paste`, lo pega donde esté el cursor (⌘V).
    /// Solo mientras se ve la pantalla. Responde `.ok`.
    case setClipboard(String, paste: Bool)
    /// Las papeleras del Mac, una por volumen, con lo que ocupan. Responde `.trashes`.
    case trashes
    /// Vacía la papelera de un volumen (su ruta, de `.trashes`). Responde `.trashEmptied`.
    case emptyTrash(volume: String)
}

public struct Trash: Codable, Equatable, Sendable, Identifiable {
    /// Ruta del volumen en el Mac («/», «/Volumes/Disco»).
    public var volume: String
    /// El mismo título que el bloque del volumen en el detalle del disco.
    public var title: String
    public var bytes: UInt64
    public var id: String { volume }

    public init(volume: String, title: String, bytes: UInt64) {
        self.volume = volume
        self.title = title
        self.bytes = bytes
    }
}

public struct TrashEmptied: Codable, Equatable, Sendable {
    public var freed: UInt64
    /// Lo que no se pudo borrar (en uso o sin permiso).
    public var remainingItems: Int

    public init(freed: UInt64, remainingItems: Int) {
        self.freed = freed
        self.remainingItems = remainingItems
    }
}

public enum Clipboard {
    /// Lo que cabe en un mensaje: más que esto no se comparte.
    public static let maxBytes = 64 * 1024
}

/// Lo que el iPhone puede consultar o hacer desde las tarjetas de estado.
public enum MacTool: String, Codable, Equatable, Sendable, CaseIterable {
    /// Disco al detalle (ocupación, espacio liberable, estado, papelera, otros discos).
    case diskDetails
    /// CPU al detalle (uso, núcleos, carga media, temperatura del sistema).
    case cpu
    /// Los procesos que más CPU usan.
    case processes
    /// Memoria al detalle (presión, desglose como el Monitor de Actividad, swap).
    case memory
    /// Las apps que más memoria usan.
    case memoryProcesses
    /// Batería: carga, salud, ciclos, consumo, cargador y temperatura.
    case battery
}

public enum ControlResponse: Codable, Equatable, Sendable {
    case status(MacStatus)
    case actions([QuickAction])
    case actionResult(ActionResult)
    case ok
    case failure(String)
    case screen(ScreenInfo)
    case permissions(ScreenPermissions)
    case trashes([Trash])
    case trashEmptied(TrashEmptied)
}

public enum ControlEvent: Codable, Equatable, Sendable {
    case statusChanged(MacStatus)
    /// El Mac dejó de compartir la pantalla por su cuenta (lo pararon delante del Mac, o falló).
    case screenStopped(reason: String)
    /// Cambiaron las pantallas del Mac (se cerró la tapa, se conectó un monitor…): esta es la
    /// que se ve ahora, con la lista nueva. `note` explica el cambio si fue a otra pantalla.
    case screenChanged(ScreenInfo, note: String?)
    /// El Mac dejó de mandar su sonido (permiso retirado, error…).
    case macSoundStopped(reason: String)
    /// Se ha copiado texto en el Mac (solo llega mientras se ve la pantalla).
    case clipboardChanged(String)
}

public enum ControlFrame: Codable, Equatable, Sendable {
    case request(id: Int, ControlRequest)
    case response(id: Int, ControlResponse)
    case event(ControlEvent)
    /// Ratón y teclado: sin respuesta, para no esperar a cada movimiento.
    case input(InputEvent)

    public func encoded() throws -> Data {
        try ControlCoding.encoder.encode(self)
    }

    public init(data: Data) throws {
        self = try ControlCoding.decoder.decode(ControlFrame.self, from: data)
    }
}

enum ControlCoding {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}

// MARK: - Modelos

public struct MacStatus: Codable, Equatable, Sendable {
    public struct Battery: Codable, Equatable, Sendable {
        public var level: Int
        public var isCharging: Bool
        public var onACPower: Bool
        public var minutesRemaining: Int?

        public init(level: Int, isCharging: Bool, onACPower: Bool, minutesRemaining: Int?) {
            self.level = level
            self.isCharging = isCharging
            self.onACPower = onACPower
            self.minutesRemaining = minutesRemaining
        }
    }

    public var hostName: String
    public var model: String
    public var osVersion: String
    public var uptime: TimeInterval
    public var battery: Battery?
    public var cpuUsage: Double
    public var memoryUsed: UInt64
    public var memoryTotal: UInt64
    public var diskFree: UInt64
    public var diskTotal: UInt64
    public var localAddresses: [String]
    public var keepAwake: Bool
    public var sampledAt: Date
    /// nil si el Mac no lo sabe (o es un agente anterior).
    public var fileVault: Bool?
    public var lidClosed: LidClosedMode?

    public init(
        hostName: String, model: String, osVersion: String, uptime: TimeInterval, battery: Battery?,
        cpuUsage: Double, memoryUsed: UInt64, memoryTotal: UInt64, diskFree: UInt64, diskTotal: UInt64,
        localAddresses: [String], keepAwake: Bool, sampledAt: Date = .now,
        fileVault: Bool? = nil, lidClosed: LidClosedMode? = nil
    ) {
        self.hostName = hostName
        self.model = model
        self.osVersion = osVersion
        self.uptime = uptime
        self.battery = battery
        self.cpuUsage = cpuUsage
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.diskFree = diskFree
        self.diskTotal = diskTotal
        self.localAddresses = localAddresses
        self.keepAwake = keepAwake
        self.sampledAt = sampledAt
        self.fileVault = fileVault
        self.lidClosed = lidClosed
    }
}

/// Modo tapa cerrada (experimental).
public enum LidClosedMode: String, Codable, Equatable, Sendable {
    /// No se ha activado el permiso en el Mac (Ajustes → Experimental).
    case unavailable
    case off
    case on
}

/// Cuándo apaga el agente el modo tapa cerrada por su cuenta.
public enum LidClosedPolicy {
    public static let minimumBattery = 20

    /// Sin cargador y con poca batería se apaga: mejor que el Mac se duerma a que se quede
    /// sin batería (o se caliente dentro de una funda) sin que nadie lo vea.
    public static func shouldTurnOff(battery: MacStatus.Battery?) -> Bool {
        guard let battery, !battery.onACPower else { return false }
        return battery.level <= minimumBattery
    }
}

public struct QuickAction: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// Nombre de un SF Symbol para el icono.
    public var symbol: String
    /// Si es true, el iPhone pide confirmación antes de lanzarla.
    public var confirm: Bool

    public init(id: String, title: String, symbol: String, confirm: Bool) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.confirm = confirm
    }
}

public struct ActionResult: Codable, Equatable, Sendable {
    public var actionID: String
    public var exitCode: Int32
    public var output: String
    public var truncated: Bool
    public var duration: TimeInterval

    public init(actionID: String, exitCode: Int32, output: String, truncated: Bool, duration: TimeInterval) {
        self.actionID = actionID
        self.exitCode = exitCode
        self.output = output
        self.truncated = truncated
        self.duration = duration
    }

    public var succeeded: Bool { exitCode == 0 }
}
