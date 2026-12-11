import Foundation
@testable import PhoneCore
import RemoteKit

// Test doubles for the iPhone's ports: they record what the features asked for and answer
// what each test sets.

struct FakeError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class FakeMac: MacControlling {
    var phase: ConnectionPhase = .connected
    var refreshes = 0
    var ran: [String] = []
    var ranTools: [MacTool] = []
    var commands: [PowerCommand] = []
    var emptied: [String] = []
    var actionResult: Result<ActionResult, FakeError> = .success(.done("a"))
    var toolError: FakeError?
    var commandError: FakeError?
    var commandStatus: MacStatus?
    var trashList: Result<[Trash], FakeError> = .success([])
    var emptyResult: Result<TrashEmptied, FakeError> = .success(TrashEmptied(freed: 0, remainingItems: 0))
    private var continuations: [AsyncStream<MacUpdate>.Continuation] = []

    func updates() -> AsyncStream<MacUpdate> {
        AsyncStream { continuation in
            continuation.yield(.phase(phase))
            continuations.append(continuation)
        }
    }

    /// Pushes an update to every listener.
    func push(_ update: MacUpdate) {
        continuations.forEach { $0.yield(update) }
    }

    /// Someone is listening (effects subscribe asynchronously).
    var isListening: Bool { !continuations.isEmpty }

    func finishUpdates() {
        continuations.forEach { $0.finish() }
        continuations = []
    }

    func refresh() async { refreshes += 1 }

    func run(_ action: QuickAction) async throws -> ActionResult {
        ran.append(action.id)
        return try actionResult.get()
    }

    func run(_ tool: MacTool) async throws -> ActionResult {
        ranTools.append(tool)
        if let toolError { throw toolError }
        return .done(tool.rawValue)
    }

    func perform(_ command: PowerCommand) async throws -> MacStatus? {
        commands.append(command)
        if let commandError { throw commandError }
        return commandStatus
    }

    func trashes() async throws -> [Trash] { try trashList.get() }

    func emptyTrash(_ trash: Trash) async throws -> TrashEmptied {
        emptied.append(trash.volume)
        return try emptyResult.get()
    }
}

@MainActor
final class FakeScreen: ScreenControlling {
    var events: [InputEvent] = []
    var started: [UInt32?] = []
    var stops = 0
    var pasted: [String] = []
    var pasteError: FakeError?
    var startResult: Result<ScreenInfo, FakeError> = .success(.twoDisplays)
    var permissions: Result<ScreenPermissions, FakeError> = .success(ScreenPermissions(screenRecording: true, accessibility: true))
    var assistantShown = 0
    var assistantError: FakeError?

    func startScreen(displayID: UInt32?) async throws -> ScreenInfo {
        started.append(displayID)
        var info = try startResult.get()
        if let displayID { info.displayID = displayID }
        return info
    }

    func stopScreen() { stops += 1 }
    func send(_ event: InputEvent) { events.append(event) }

    func pasteOnMac(_ text: String) async throws {
        if let pasteError { throw pasteError }
        pasted.append(text)
    }

    func screenPermissions() async throws -> ScreenPermissions { try permissions.get() }

    func showPermissionsAssistant() async throws {
        if let assistantError { throw assistantError }
        assistantShown += 1
    }
}

@MainActor
final class FakeAudio: MacAudio {
    var routeName = "Altavoz"
    var hearingError: FakeError?
    var talkingError: FakeError?
    var calls: [String] = []

    func setHearing(_ on: Bool) async throws {
        calls.append("hear \(on)")
        if let hearingError { throw hearingError }
    }

    func setTalking(_ on: Bool) async throws {
        calls.append("talk \(on)")
        if let talkingError { throw talkingError }
    }
}

@MainActor
final class FakePictureInPicture: PictureInPicture {
    var calls: [String] = []
    private var continuations: [AsyncStream<PictureInPictureEvent>.Continuation] = []

    func setAutomatic(_ on: Bool) { calls.append("automatic \(on)") }
    func start() { calls.append("start") }
    func stop() { calls.append("stop") }

    func events() -> AsyncStream<PictureInPictureEvent> {
        AsyncStream { continuations.append($0) }
    }

    /// What iOS does with the floating window.
    func push(_ event: PictureInPictureEvent) {
        continuations.forEach { $0.yield(event) }
    }

    var isListening: Bool { !continuations.isEmpty }
}

@MainActor
final class FakePairer: MacPairing {
    var result: Result<PairedMac, FakeError> = .success(.sample)
    var code = "123456"
    var invites: [PairingInvite] = []
    /// Waits for `answer()` before replying (to look at the state in between).
    var holdsAnswer = false
    private var release: CheckedContinuation<Void, Never>?

    func pair(with invite: PairingInvite, onAwaitingConfirmation: @escaping @MainActor (String) -> Void) async throws -> PairedMac {
        invites.append(invite)
        onAwaitingConfirmation(code)
        if holdsAnswer { await withCheckedContinuation { release = $0 } }
        return try result.get()
    }

    func answer() {
        release?.resume()
        release = nil
    }
}

@MainActor
final class FakePairingStore: PairingStoring {
    var macs: [PairedMac] = []
    var saves = 0
    func load() -> [PairedMac] { macs }
    func save(_ macs: [PairedMac]) {
        self.macs = macs
        saves += 1
    }
}

/// Never sleeps: timers fire as soon as the effect runs.
let noWait: Sleep = { _ in }

/// Sleeps until the test cancels (timers that must not fire).
let forever: Sleep = { _ in
    while !Task.isCancelled { await Task.yield() }
}

extension ActionResult {
    static func done(_ id: String, output: String = "ok", exitCode: Int32 = 0) -> ActionResult {
        ActionResult(actionID: id, exitCode: exitCode, output: output, truncated: false, duration: 0.5)
    }
}

extension ScreenInfo {
    static let twoDisplays = ScreenInfo(width: 1600, height: 1000, canControl: true, displayID: 1, displays: [
        DisplayInfo(id: 1, name: "Pantalla integrada", width: 1600, height: 1000, isMain: true),
        DisplayInfo(id: 2, name: "Monitor", width: 1920, height: 1080, isMain: false)
    ])
}

extension PairedMac {
    static let sample = PairedMac(
        publicKey: Data(repeating: 7, count: 32), name: "MacBook de Ana",
        server: URL(string: "https://example.com")!, pairedAt: Date(timeIntervalSince1970: 0)
    )
}

extension MacStatus {
    static func sample(
        battery: Battery? = Battery(level: 80, isCharging: false, onACPower: false, minutesRemaining: 135),
        fileVault: Bool? = nil, keepAwake: Bool = false // swiftlint:disable:this discouraged_optional_boolean
    ) -> MacStatus {
        MacStatus(
            hostName: "ana-mbp", model: "MacBook Pro", osVersion: "26.0", uptime: 3_700, battery: battery,
            cpuUsage: 0.42, memoryUsed: 8 << 30, memoryTotal: 16 << 30, diskFree: 100_000_000_000,
            diskTotal: 1_000_000_000_000, localAddresses: ["192.168.1.2"], keepAwake: keepAwake,
            sampledAt: Date(timeIntervalSince1970: 0), fileVault: fileVault
        )
    }
}

/// Runs `work` with the texts and numbers of a language (no translations in tests: texts stay Spanish).
func inLanguage<T>(_ language: AppLanguage, _ work: () throws -> T) rethrows -> T {
    try Localization.$requestLanguage.withValue(language, operation: work)
}
