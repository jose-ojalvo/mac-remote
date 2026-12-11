import Foundation
import RemoteKit

/// Keeping the Mac awake, locking it, turning off the display, restarting and closed-lid mode.
@MainActor
public protocol PowerControlling: AnyObject {
    var keepAwake: Bool { get }
    func setKeepAwake(_ enabled: Bool)
    /// Wakes the display if it was off due to inactivity (so there's something to see).
    func wakeDisplay()
    func lockScreen() async throws
    func sleepDisplay() async throws
    func restart() async throws
    func lidClosedState() async -> LidClosedMode
    func setLidClosed(_ enabled: Bool) async throws
}

/// The agent's own settings that the core changes.
@MainActor
public protocol AgentPreferences: AnyObject {
    var keepAwake: Bool { get set }
    /// Whether closed-lid mode was on (to restore it at launch).
    var lidClosedWanted: Bool { get set }
}
