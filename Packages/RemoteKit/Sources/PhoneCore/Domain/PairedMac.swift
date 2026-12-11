import Foundation
import RemoteKit

/// A Mac this iPhone is paired with.
public struct PairedMac: Codable, Identifiable, Equatable, Sendable {
    public var id: String { DeviceIdentity.deviceID(for: publicKey) }
    public var publicKey: Data
    public var name: String
    public var server: URL
    public var pairedAt: Date

    public init(publicKey: Data, name: String, server: URL, pairedAt: Date) {
        self.publicKey = publicKey
        self.name = name
        self.server = server
        self.pairedAt = pairedAt
    }
}
