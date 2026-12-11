import Foundation
import RemoteKit

/// The paired Mac, as the features see it: the closed list of things they may ask for, plus the
/// updates the connection pushes. Implemented by `MacConnection` (WebRTC) and by fakes in tests.
@MainActor
public protocol MacControlling: AnyObject {
    var phase: ConnectionPhase { get }
    /// Every update from now on; the first ones repeat the current phase and link.
    func updates() -> AsyncStream<MacUpdate>

    /// Sends the app's language, then fetches the status and the quick actions (pushed as updates).
    func refresh() async
    func run(_ action: QuickAction) async throws -> ActionResult
    /// Details for disk, CPU, memory or battery.
    func run(_ tool: MacTool) async throws -> ActionResult
    /// Keep awake, closed-lid mode, lock, display off, restart. Returns the new status, if the Mac sent it.
    func perform(_ command: PowerCommand) async throws -> MacStatus?

    /// The Mac's trash folders, one per volume.
    func trashes() async throws -> [Trash]
    func emptyTrash(_ trash: Trash) async throws -> TrashEmptied
}

/// What the dashboard's system section can ask the Mac to do.
public enum PowerCommand: Equatable, Sendable {
    case keepAwake(Bool)
    case lidClosedMode(Bool)
    case lockScreen
    case sleepDisplay
    case restart

    public var request: ControlRequest {
        switch self {
        case .keepAwake(let enabled): .setKeepAwake(enabled)
        case .lidClosedMode(let enabled): .setLidClosedMode(enabled)
        case .lockScreen: .lockScreen
        case .sleepDisplay: .sleepDisplay
        case .restart: .restart
        }
    }
}
