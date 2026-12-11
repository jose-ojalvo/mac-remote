import Foundation
import RemoteKit

/// The Mac's trash folders, one per volume.
public protocol TrashStoring: Sendable {
    /// The visible volumes, boot volume first.
    func volumes() -> [MountedVolume]
    /// Whether the agent knows where that volume's trash is.
    func hasTrash(on volume: MountedVolume) -> Bool
    /// How much space it takes. 0 if the disk has no trash yet; nil if macOS won't let us read it.
    func trashSize(of volume: MountedVolume) -> UInt64?
    /// Permanently deletes what's in it. Returns how many items couldn't be deleted.
    func emptyTrash(of volume: MountedVolume) -> Int
}

/// The quick actions in actions.json and running them.
public protocol ActionRunning: Sendable {
    func load() -> [ActionDefinition]
    func run(_ action: ActionDefinition) async -> ActionResult
}

/// Where the paired iPhones are kept.
public protocol TrustStore {
    func load() -> [TrustedDevice]
    func save(_ devices: [TrustedDevice])
}
