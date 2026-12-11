import Foundation

/// Messages the iPhone and the Mac exchange through the signaling server.
public enum SignalMessage: Codable, Equatable, Sendable {
    /// iPhone → Mac: requests pairing by presenting the QR token.
    case pairRequest(token: Data, phoneName: String)
    /// Mac → iPhone: token is valid; someone still has to confirm in front of the Mac.
    case pairPending
    /// Mac → iPhone: pairing accepted.
    case pairAccepted(macName: String)
    /// Mac → iPhone: pairing rejected.
    case pairRejected(reason: String)
    /// WebRTC negotiation. The SDP includes the DTLS fingerprint: since it's signed, the
    /// signaling server can't insert itself into the connection.
    case offer(sdp: String)
    case answer(sdp: String)
    case ice(candidate: String, sdpMid: String?, sdpMLineIndex: Int32)
    /// Closes the WebRTC session.
    case bye
    /// iPhone → Mac: the iPhone has forgotten this Mac; the Mac stops trusting it.
    case unpair
}

public struct SignalBody: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    public var timestamp: Date
    public var nonce: Data
    public var message: SignalMessage
}

/// Message signed with the sender's key. The signaling server relays it without
/// understanding it or being able to tamper with it.
public struct SignedEnvelope: Codable, Equatable, Sendable {
    public var body: Data
    public var signature: Data
    public var key: Data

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

    public static func seal(
        _ message: SignalMessage, to recipient: String, from identity: DeviceIdentity, now: Date = .now
    ) throws -> SignedEnvelope {
        let body = SignalBody(
            from: identity.deviceID, to: recipient, timestamp: now,
            nonce: RandomBytes.make(12), message: message
        )
        let bodyData = try encoder.encode(body)
        return SignedEnvelope(body: bodyData, signature: try identity.sign(bodyData), key: identity.publicKey)
    }
}

/// Checks signature, recipient, age and replays of incoming messages.
///
/// A valid signature only proves who sent it. Whether that sender is authorized
/// (paired iPhone, expected Mac) is up to the caller.
public final class EnvelopeVerifier: @unchecked Sendable {
    public static let maxClockSkew: TimeInterval = 120

    private let myID: String
    private var seenNonces: [Data: Date] = [:]
    private let lock = NSLock()

    public init(myID: String) {
        self.myID = myID
    }

    public func open(_ envelope: SignedEnvelope, now: Date = .now) throws -> SignalBody {
        guard DeviceIdentity.isValidSignature(envelope.signature, of: envelope.body, publicKey: envelope.key) else {
            throw RemoteError.badSignature
        }
        let body = try SignedEnvelope.decoder.decode(SignalBody.self, from: envelope.body)
        guard body.from == DeviceIdentity.deviceID(for: envelope.key) else { throw RemoteError.badSignature }
        guard body.to == myID else { throw RemoteError.wrongRecipient }
        guard abs(body.timestamp.timeIntervalSince(now)) <= Self.maxClockSkew else { throw RemoteError.staleMessage }

        lock.lock()
        defer { lock.unlock() }
        seenNonces = seenNonces.filter { now.timeIntervalSince($0.value) <= Self.maxClockSkew * 2 }
        guard seenNonces[body.nonce] == nil else { throw RemoteError.replayedMessage }
        seenNonces[body.nonce] = now
        return body
    }
}

public enum RemoteError: LocalizedError, Equatable, Sendable {
    case invalidInvite
    case inviteExpired
    case badSignature
    case wrongRecipient
    case staleMessage
    case replayedMessage
    case untrustedPeer
    case peerOffline
    case pairingRejected(String)
    case timeout
    case notConnected
    case remote(String)

    public var errorDescription: String? {
        switch self {
        case .invalidInvite: L("El código QR no es una invitación válida de Mac Remote.")
        case .inviteExpired: L("La invitación ha caducado. Genera un QR nuevo en el Mac.")
        case .badSignature: L("La firma del mensaje no es válida.")
        case .wrongRecipient: L("El mensaje no iba dirigido a este dispositivo.")
        case .staleMessage: L("El mensaje es demasiado antiguo. Revisa la hora de los dispositivos.")
        case .replayedMessage: L("Mensaje repetido descartado.")
        case .untrustedPeer: L("Este dispositivo no está emparejado.")
        case .peerOffline: L("El Mac no está conectado al servidor.")
        case .pairingRejected(let reason): L("El Mac rechazó el emparejamiento: \(reason)")
        case .timeout: L("El Mac no ha respondido a tiempo.")
        case .notConnected: L("No hay conexión con el Mac.")
        case .remote(let message): message
        }
    }
}

/// Signature a device presents to the signaling server when connecting.
///
/// The server checks that the id matches the key and that the signature is valid, so
/// nobody can take over a Mac's room or impersonate an iPhone just by knowing its id.
public enum SignalingAuth {
    /// Must match AUTH_CONTEXT in signaling/src/index.ts.
    public static let context = "macremote-ws1"

    public static func queryItems(
        room: String, role: String, identity: DeviceIdentity, now: Date = .now
    ) throws -> [URLQueryItem] {
        let timestamp = String(Int64((now.timeIntervalSince1970 * 1000).rounded()))
        let signed = Data("\(context)|\(room)|\(identity.deviceID)|\(role)|\(timestamp)".utf8)
        return [
            URLQueryItem(name: "room", value: room),
            URLQueryItem(name: "id", value: identity.deviceID),
            URLQueryItem(name: "role", value: role),
            URLQueryItem(name: "key", value: identity.publicKey.base64URLEncodedString()),
            URLQueryItem(name: "ts", value: timestamp),
            URLQueryItem(name: "sig", value: try identity.sign(signed).base64URLEncodedString()),
        ]
    }
}
