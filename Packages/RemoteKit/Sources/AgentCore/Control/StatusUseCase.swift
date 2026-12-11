import Foundation
import RemoteKit

/// The status card and everything about power: keep awake, lock, display, restart and closed-lid mode.
@MainActor
public final class StatusUseCase {
    public private(set) var keepAwake = false {
        didSet { if keepAwake != oldValue { onChange?() } }
    }

    public private(set) var lidClosed: LidClosedMode = .unavailable {
        didSet { if lidClosed != oldValue { onChange?() } }
    }

    public var onChange: (() -> Void)?
    private let power: PowerControlling
    private let reader: StatusReading
    private let preferences: AgentPreferences

    public init(power: PowerControlling, reader: StatusReading, preferences: AgentPreferences) {
        self.power = power
        self.reader = reader
        self.preferences = preferences
    }

    public func snapshot() -> MacStatus {
        reader.snapshot(keepAwake: keepAwake, lidClosed: lidClosed)
    }

    /// The permission or pmset may have been changed externally (Settings, Terminal): read it before answering.
    func freshSnapshot() async -> MacStatus {
        await refreshLidClosed()
        return snapshot()
    }

    public func setKeepAwake(_ enabled: Bool) {
        power.setKeepAwake(enabled)
        keepAwake = power.keepAwake
        preferences.keepAwake = keepAwake
    }

    func lockScreen() async throws { try await power.lockScreen() }
    func sleepDisplay() async throws { try await power.sleepDisplay() }

    /// We wait for macOS to accept the command: if the Automation permission is missing
    /// or an app with unsaved changes blocks it, the iPhone finds out.
    func restart() async throws { try await power.restart() }

    // MARK: - Closed-lid mode (experimental)

    public func refreshLidClosed() async {
        lidClosed = await power.lidClosedState()
    }

    public func setLidClosed(_ enabled: Bool) async throws {
        if enabled, LidClosedPolicy.shouldTurnOff(battery: reader.battery()) {
            throw AgentError(L("Con menos del \(LidClosedPolicy.minimumBattery) % de batería y sin cargador no se puede activar. Enchufa el Mac.")) // swiftlint:disable:this line_length
        }
        defer { Task { await refreshLidClosed() } }
        try await power.setLidClosed(enabled)
        preferences.lidClosedWanted = enabled
        lidClosed = await power.lidClosedState()
    }

    /// On exit, the agent turns it off (it's useless without the agent and the Mac could overheat). If it was
    /// on, it's restored at the next launch (for example, after a restart from the iPhone):
    /// otherwise, with the lid closed the Mac would go to sleep and you couldn't get back in.
    public func restoreLidClosed() async throws {
        await refreshLidClosed()
        guard preferences.lidClosedWanted, lidClosed == .off else { return }
        try await setLidClosed(true)
    }

    /// The permission was enabled or removed at the Mac.
    public func lidClosedPermissionChanged(allowed: Bool) async {
        if !allowed { preferences.lidClosedWanted = false }
        await refreshLidClosed()
    }

    /// On battery and with low charge, closed-lid mode turns itself off. Returns whether it did.
    public func guardBattery() async -> Bool {
        guard lidClosed == .on, LidClosedPolicy.shouldTurnOff(battery: reader.battery()) else { return false }
        try? await setLidClosed(false)
        return true
    }
}
