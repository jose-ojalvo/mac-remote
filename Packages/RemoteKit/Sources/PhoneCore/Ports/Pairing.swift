import Foundation
import RemoteKit

/// Pairs with a Mac from its invite: the Mac must confirm the same 6-digit code.
@MainActor
public protocol MacPairing: AnyObject {
    /// `onAwaitingConfirmation` receives the code once the Mac is waiting for someone to accept.
    func pair(with invite: PairingInvite, onAwaitingConfirmation: @escaping @MainActor (String) -> Void) async throws -> PairedMac
}

/// Where the paired Macs are kept between launches.
@MainActor
public protocol PairingStoring: AnyObject {
    func load() -> [PairedMac]
    func save(_ macs: [PairedMac])
}
