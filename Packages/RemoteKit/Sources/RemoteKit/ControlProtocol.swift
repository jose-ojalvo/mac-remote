import Foundation

/// Control protocol carried over the already-encrypted WebRTC data channel.
///
/// The iPhone can only request operations from this closed list: it never sends arbitrary
/// commands. Quick actions are defined on the Mac and the iPhone just picks one.
public enum ControlRequest: Codable, Equatable, Sendable {
    case status
    case listActions
    case runAction(id: String)
    case lockScreen
    case sleepDisplay
    case setKeepAwake(Bool)
    /// Experimental: keep the Mac awake even with the lid closed (pmset disablesleep).
    case setLidClosedMode(Bool)
    case restart
    /// Starts sending a display over the video track (nil: the main one, or whichever was
    /// already being viewed). If another was being sent, switches to this one. Responds `.screen` or `.failure`.
    case startScreen(displayID: UInt32? = nil)
    case stopScreen
    /// Which macOS permissions the agent has for screen sharing. Responds `.permissions`.
    case screenPermissions
    /// Opens the assistant on the Mac that walks through granting those permissions. Responds `.ok`.
    case showPermissionsAssistant
    /// Starts or stops sending the Mac's audio over the audio channel. Responds `.ok`.
    case setMacSound(Bool)
    /// Starts or stops using the iPhone's microphone input as the Mac's microphone
    /// («Mac Remote» in apps). Responds `.ok`, or `.failure` if it isn't installed on the Mac yet.
    case setPhoneMicrophone(Bool)
    /// Fixed Mac tools (disk, processes, memory, battery, empty the trash), which
    /// the iPhone opens from the status cards. Responds `.actionResult`.
    case macTool(MacTool)
    /// Puts text on the Mac's clipboard and, with `paste`, pastes it at the cursor (⌘V).
    /// Only while the screen is being viewed. Responds `.ok`.
    case setClipboard(String, paste: Bool)
    /// The Mac's trashes, one per volume, with how much they take up. Responds `.trashes`.
    case trashes
    /// Empties a volume's trash (its path, from `.trashes`). Responds `.trashEmptied`.
    case emptyTrash(volume: String)
    /// The language the iPhone shows (`AppLanguage` code), so the Mac answers in it:
    /// reports, errors and anything else it writes. Responds `.ok`.
    case setLanguage(String)
    /// Registers the public key of this iPhone's screen broadcast (the ReplayKit extension, which
    /// can't use the app's key or connection). The Mac then lets that key into its room, but only
    /// to send the iPhone's screen: it can't make requests or pair. Responds `.ok`.
    case registerScreenCaster(publicKey: Data)
}

public struct Trash: Codable, Equatable, Sendable, Identifiable {
    /// Volume path on the Mac («/», «/Volumes/Disco»).
    public var volume: String
    /// Same title as the volume's block in the disk detail.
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
    /// What couldn't be deleted (in use or no permission).
    public var remainingItems: Int

    public init(freed: UInt64, remainingItems: Int) {
        self.freed = freed
        self.remainingItems = remainingItems
    }
}

public enum Clipboard {
    /// What fits in a message: anything beyond this isn't shared.
    public static let maxBytes = 64 * 1024
}

/// What the iPhone can query or do from the status cards.
public enum MacTool: String, Codable, Equatable, Sendable, CaseIterable {
    /// Disk in detail (usage, purgeable space, health, trash, other disks).
    case diskDetails
    /// CPU in detail (usage, cores, load average, system temperature).
    case cpu
    /// The processes using the most CPU.
    case processes
    /// Memory in detail (pressure, Activity Monitor-style breakdown, swap).
    case memory
    /// The apps using the most memory.
    case memoryProcesses
    /// Battery: charge, health, cycles, power draw, charger and temperature.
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
    /// The Mac stopped sharing the screen on its own (stopped in front of the Mac, or it failed).
    case screenStopped(reason: String)
    /// The Mac's displays changed (lid closed, monitor connected…): this is the one
    /// now being shown, with the new list. `note` explains the change if it moved to another display.
    case screenChanged(ScreenInfo, note: String?)
    /// The Mac stopped sending its audio (permission revoked, error…).
    case macSoundStopped(reason: String)
    /// Text was copied on the Mac (only sent while the screen is being viewed).
    case clipboardChanged(String)
}

public enum ControlFrame: Codable, Equatable, Sendable {
    case request(id: Int, ControlRequest)
    case response(id: Int, ControlResponse)
    case event(ControlEvent)
    /// Mouse and keyboard: no response, so we don't wait on every movement.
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

// MARK: - Models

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
    /// nil if the Mac doesn't know (or it's an older agent).
    /// Optional on the wire (older agents omit it): a third state, not a default.
    public var fileVault: Bool? // swiftlint:disable:this discouraged_optional_boolean
    public var lidClosed: LidClosedMode?

    public init(
        hostName: String, model: String, osVersion: String, uptime: TimeInterval, battery: Battery?,
        cpuUsage: Double, memoryUsed: UInt64, memoryTotal: UInt64, diskFree: UInt64, diskTotal: UInt64,
        localAddresses: [String], keepAwake: Bool, sampledAt: Date = .now,
        fileVault: Bool? = nil, lidClosed: LidClosedMode? = nil // swiftlint:disable:this discouraged_optional_boolean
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

/// Closed-lid mode (experimental).
public enum LidClosedMode: String, Codable, Equatable, Sendable {
    /// The permission hasn't been enabled on the Mac (Settings → Experimental).
    case unavailable
    case off
    case on
}

/// When the agent turns closed-lid mode off on its own.
public enum LidClosedPolicy {
    public static let minimumBattery = 20

    /// On battery and running low it turns off: better for the Mac to sleep than to run
    /// out of battery (or overheat inside a case) without anyone noticing.
    public static func shouldTurnOff(battery: MacStatus.Battery?) -> Bool {
        guard let battery, !battery.onACPower else { return false }
        return battery.level <= minimumBattery
    }
}

public struct QuickAction: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// SF Symbol name for the icon.
    public var symbol: String
    /// If true, the iPhone asks for confirmation before running it.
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
