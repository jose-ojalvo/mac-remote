@testable import AgentCore
import Foundation
import RemoteKit

// Test doubles for every port: they record what the core asked for and answer what each test sets.

final class FakeSink: ScreenSink {}

final class FakeChannel: AudioChannel, @unchecked Sendable {
    func onPacket(_ handler: (@Sendable (AudioPacket) -> Void)?) {}
    func send(_ packet: AudioPacket) -> Bool { true }
}

@MainActor
final class FakeSession: PeerSession {
    var frames: [ControlFrame] = []
    var supportsScreen = true
    let audioChannel: AudioChannel = FakeChannel()

    func send(_ frame: ControlFrame) { frames.append(frame) }
    func openScreenSink() -> ScreenSink? { supportsScreen ? FakeSink() : nil }

    var events: [ControlEvent] {
        frames.compactMap { if case .event(let event) = $0 { event } else { nil } }
    }
}

@MainActor
final class FakeSessions: SessionDirectory {
    var sessions: [String: FakeSession] = [:]
    func session(for phoneID: String) -> PeerSession? { sessions[phoneID] }
}

@MainActor
final class FakeScreen: ScreenSharing {
    var onStopped: ((String, Set<String>) -> Void)?
    var onDisplaysChanged: (() -> Void)?
    var viewers: [String: CGRect] = [:]
    var stopped: [String] = []
    var stoppedAll = false
    var startError: Error?
    var changes: [String: DisplayChange] = [:]
    /// Runs while the capture is starting (to replace the session in the meantime, for example).
    var whileStarting: (() -> Void)?
    let info = ScreenInfo(width: 1280, height: 800, canControl: true, displayID: 1, displays: [
        DisplayInfo(id: 1, name: "Pantalla integrada", width: 1280, height: 800, isMain: true)
    ])

    func displayFrame(for viewer: String) -> CGRect? { viewers[viewer] }

    func start(for viewer: String, sink: ScreenSink, displayID: UInt32?) async throws -> ScreenInfo {
        whileStarting?()
        if let startError { throw startError }
        viewers[viewer] = CGRect(x: 0, y: 0, width: 1280, height: 800)
        return info
    }

    func stop(for viewer: String) {
        viewers[viewer] = nil
        stopped.append(viewer)
    }

    func stopAll() {
        viewers.removeAll()
        stoppedAll = true
    }

    func displaysChanged() async -> [String: DisplayChange] { changes }
}

@MainActor
final class FakeInput: InputControlling {
    var events: [InputEvent] = []
    var releases = 0
    func handle(_ event: InputEvent, on frame: CGRect) { events.append(event) }
    func releaseAll() { releases += 1 }
}

@MainActor
final class FakeClipboard: ClipboardSharing {
    var onCopy: ((String) -> Void)?
    var watching = false
    var texts: [String] = []
    func start() { watching = true }
    func stop() { watching = false }
    func set(_ text: String) { texts.append(text) }
}

@MainActor
final class FakePermissions: PermissionsGuiding {
    var current = ScreenPermissions(screenRecording: true, accessibility: true)
    var canCapture: Bool { current.screenRecording }
    var shown = 0
    func show() { shown += 1 }
}

@MainActor
final class FakePower: PowerControlling {
    var keepAwake = false
    var commands: [String] = []
    var lidState: LidClosedMode = .off
    var failure: Error?

    func setKeepAwake(_ enabled: Bool) { keepAwake = enabled }
    func wakeDisplay() { commands.append("wake") }
    func lockScreen() async throws { try record("lock") }
    func sleepDisplay() async throws { try record("sleep") }
    func restart() async throws { try record("restart") }
    func lidClosedState() async -> LidClosedMode { lidState }

    func setLidClosed(_ enabled: Bool) async throws {
        try record(enabled ? "lid on" : "lid off")
        lidState = enabled ? .on : .off
    }

    private func record(_ command: String) throws {
        if let failure { throw failure }
        commands.append(command)
    }
}

@MainActor
final class FakeStatusReader: StatusReading {
    var batteryState: MacStatus.Battery?

    func snapshot(keepAwake: Bool, lidClosed: LidClosedMode) -> MacStatus {
        MacStatus(
            hostName: "Mac", model: "Mac15,3", osVersion: "15", uptime: 1, battery: batteryState, cpuUsage: 0,
            memoryUsed: 1, memoryTotal: 2, diskFree: 1, diskTotal: 2, localAddresses: [], keepAwake: keepAwake,
            fileVault: nil, lidClosed: lidClosed
        )
    }

    func battery() -> MacStatus.Battery? { batteryState }
}

@MainActor
final class FakePreferences: AgentPreferences {
    var keepAwake = false
    var lidClosedWanted = false
}

@MainActor
final class FakeSound: SoundSharing {
    var onStopped: ((String) -> Void)?
    var listeners: Set<String> = []
    var stoppedAll = false
    var startError: Error?

    func start(for listener: String, channel: AudioChannel) async throws {
        if let startError { throw startError }
        listeners.insert(listener)
    }

    func stop(for listener: String) { listeners.remove(listener) }

    func stopAll() {
        listeners.removeAll()
        stoppedAll = true
    }
}

@MainActor
final class FakeMicrophone: MicrophoneSharing {
    var user: String?
    var startError: Error?

    func start(for phoneID: String, channel: AudioChannel) throws {
        if let startError { throw startError }
        user = phoneID
    }

    func stop(for phoneID: String) { if user == phoneID { user = nil } }
}

final class FakeActions: ActionRunning, @unchecked Sendable {
    var actions: [ActionDefinition] = []
    var output = "hecho"
    var ran: [String] = []

    func load() -> [ActionDefinition] { actions }

    func run(_ action: ActionDefinition) async -> ActionResult {
        ran.append(action.id)
        return ActionResult(actionID: action.id, exitCode: 0, output: output, truncated: false, duration: 0)
    }
}

final class FakeTrash: TrashStoring, @unchecked Sendable {
    var mounted: [MountedVolume] = []
    /// Trash size by volume path (absent: can't be read).
    var sizes: [String: UInt64] = [:]
    var withoutTrash: Set<String> = []
    var failures = 0
    var emptied: [String] = []

    func volumes() -> [MountedVolume] { mounted }
    func hasTrash(on volume: MountedVolume) -> Bool { !withoutTrash.contains(volume.url.path) }
    func trashSize(of volume: MountedVolume) -> UInt64? { sizes[volume.url.path] }

    func emptyTrash(of volume: MountedVolume) -> Int {
        emptied.append(volume.url.path)
        sizes[volume.url.path] = UInt64(failures * 10)
        return failures
    }
}

final class FakeSystemReader: SystemReading, @unchecked Sendable {
    var cpu = CPUFacts(cores: 8)
    var memory = MemoryFacts(memory: nil)
    var disks: [VolumeFacts] = []
    var battery: BatteryFacts?

    func cpuFacts() async -> CPUFacts { cpu }
    func memoryFacts() -> MemoryFacts { memory }
    func diskFacts() -> [VolumeFacts] { disks }
    func batteryFacts() -> BatteryFacts? { battery }
}

final class FixedClock: WallClock, @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

/// Every port faked, wired as the composition root does.
@MainActor
final class AgentFixture {
    let sessions = FakeSessions()
    let screen = FakeScreen()
    let input = FakeInput()
    let clipboard = FakeClipboard()
    let permissions = FakePermissions()
    let power = FakePower()
    let statusReader = FakeStatusReader()
    let preferences = FakePreferences()
    let sound = FakeSound()
    let microphone = FakeMicrophone()
    let actions = FakeActions()
    let trash = FakeTrash()
    let reader = FakeSystemReader()
    let clock = FixedClock()
    lazy var dispatcher = makeDispatcher()

    func makeDispatcher() -> ControlDispatcher {
        let phones = ConnectedPhones(sessions: sessions)
        let status = StatusUseCase(power: power, reader: statusReader, preferences: preferences)
        let clipboardUseCase = ClipboardUseCase(phones: phones, clipboard: clipboard, screen: screen, input: input)
        let actionsUseCase = ActionsUseCase(runner: actions)
        return ControlDispatcher(phones: phones, useCases: ControlDispatcher.UseCases(
            status: status,
            screen: ScreenUseCase(
                phones: phones, screen: screen, input: input, clipboard: clipboardUseCase,
                permissions: permissions, power: power, status: status
            ),
            clipboard: clipboardUseCase,
            audio: AudioUseCase(phones: phones, sound: sound, microphone: microphone, permissions: permissions),
            tools: ToolsUseCase(reader: reader, actions: actionsUseCase, clock: clock),
            trash: TrashUseCase(store: trash),
            actions: actionsUseCase
        ))
    }

    /// A connected iPhone with its session.
    @discardableResult
    func connect(_ phoneID: String) -> FakeSession {
        let session = FakeSession()
        sessions.sessions[phoneID] = session
        return session
    }

    func perform(_ request: ControlRequest, from phoneID: String) async -> ControlResponse {
        let session = sessions.sessions[phoneID] ?? connect(phoneID)
        return await dispatcher.perform(request, from: phoneID, session: session)
    }
}
