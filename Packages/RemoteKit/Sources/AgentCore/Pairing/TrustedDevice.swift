import Foundation
import RemoteKit

/// An iPhone paired with this Mac.
public struct TrustedDevice: Codable, Identifiable, Equatable, Sendable {
    public var id: String { DeviceIdentity.deviceID(for: publicKey) }
    public var publicKey: Data
    public var name: String
    public var pairedAt: Date
    public var lastSeen: Date?
    /// The key of this iPhone's screen broadcast (registered by the app over its session).
    public var casterKey: Data?

    public init(publicKey: Data, name: String, pairedAt: Date, lastSeen: Date? = nil, casterKey: Data? = nil) {
        self.publicKey = publicKey
        self.name = name
        self.pairedAt = pairedAt
        self.lastSeen = lastSeen
        self.casterKey = casterKey
    }

    /// The broadcast's id in the room (nil until the iPhone registers one).
    public var casterID: String? { casterKey.map(DeviceIdentity.deviceID(for:)) }
}

/// An iPhone has presented the correct token and is waiting for someone at the Mac to accept it.
public struct PairingRequest: Equatable, Sendable {
    public let phoneID: String
    public let key: Data
    public let name: String
    public let token: Data
    /// The same code the iPhone shows: if it doesn't match, it isn't your iPhone.
    public let code: String

    public init(phoneID: String, key: Data, name: String, token: Data, code: String) {
        self.phoneID = phoneID
        self.key = key
        self.name = name
        self.token = token
        self.code = code
    }
}

public enum PairingState: Equatable, Sendable {
    case idle
    case waiting(PairingInvite, URL)
    case confirming(PairingInvite, PairingRequest)
    case paired(name: String)
    case failed(String)
}

/// Who may enter this Mac's room on the signaling server and, while a pairing is open, with which password.
public struct RoomAccess: Equatable, Sendable {
    public var allowed: [String]
    public var pairingPass: String?
    public var pairingUntil: Date?

    public init(allowed: [String], pairingPass: String? = nil, pairingUntil: Date? = nil) {
        self.allowed = allowed
        self.pairingPass = pairingPass
        self.pairingUntil = pairingUntil
    }
}

/// What the pairing state machine asks the outside world to do, in order.
public enum PairingEffect: Equatable, Sendable {
    /// Send this message to the iPhone through the signaling server.
    case reply(SignalMessage, to: String)
    /// Tell the signaling server who may enter the room now.
    case syncRoom(RoomAccess)
    /// Persist the paired iPhones.
    case saveTrust([TrustedDevice])
    /// A new invitation is ready (its QR link).
    case invitationReady(URL)
    /// Ask the person at the Mac (start the confirmation timeout).
    case askForConfirmation(PairingRequest)
    /// The confirmation is over: stop its timeout and close any prompt.
    case confirmationEnded
    /// Close any live session with that iPhone.
    case closeSession(String)
}

/// What to do with a signed message from an iPhone, decided before any session work.
public enum SignalRoute: Equatable, Sendable {
    case pairRequest(token: Data, phoneName: String)
    /// Not paired: ignore it, answering only `reply` if there is one.
    case ignore(reply: SignalMessage?)
    /// The iPhone forgot this Mac.
    case forget
    /// A paired iPhone starts a new WebRTC session.
    case newSession
    /// Goes to the iPhone's current session, if any.
    case session
    /// A paired iPhone's screen broadcast offers its screen (`owner` is that iPhone's id).
    case newCast(owner: String)
    /// Goes to the broadcast's current session, if any.
    case cast
}
