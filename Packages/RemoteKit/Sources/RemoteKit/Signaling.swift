import Foundation

/// Mensajes que el iPhone y el Mac se intercambian a través del servidor de enlace.
public enum SignalMessage: Codable, Equatable, Sendable {
    /// iPhone → Mac: pide emparejarse presentando el token del QR.
    case pairRequest(token: Data, phoneName: String)
    /// Mac → iPhone: token correcto; falta que alguien lo confirme delante del Mac.
    case pairPending
    /// Mac → iPhone: emparejamiento aceptado.
    case pairAccepted(macName: String)
    /// Mac → iPhone: emparejamiento rechazado.
    case pairRejected(reason: String)
    /// Negociación WebRTC. El SDP incluye la huella DTLS: al ir firmado, el servidor
    /// de enlace no puede colarse en medio de la conexión.
    case offer(sdp: String)
    case answer(sdp: String)
    case ice(candidate: String, sdpMid: String?, sdpMLineIndex: Int32)
    /// Cierra la sesión WebRTC.
    case bye
    /// iPhone → Mac: el iPhone ha olvidado este Mac; el Mac deja de confiar en él.
    case unpair
}

public struct SignalBody: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    public var timestamp: Date
    public var nonce: Data
    public var message: SignalMessage
}

/// Mensaje firmado con la clave del emisor. El servidor de enlace lo reenvía sin
/// entenderlo ni poder alterarlo.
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

/// Comprueba firma, destinatario, antigüedad y repeticiones de los mensajes entrantes.
///
/// Que la firma sea válida solo demuestra quién lo envía. Si ese emisor está autorizado
/// (iPhone emparejado, Mac esperado) lo decide quien llama.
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
        case .invalidInvite: "El código QR no es una invitación válida de Mac Remote."
        case .inviteExpired: "La invitación ha caducado. Genera un QR nuevo en el Mac."
        case .badSignature: "La firma del mensaje no es válida."
        case .wrongRecipient: "El mensaje no iba dirigido a este dispositivo."
        case .staleMessage: "El mensaje es demasiado antiguo. Revisa la hora de los dispositivos."
        case .replayedMessage: "Mensaje repetido descartado."
        case .untrustedPeer: "Este dispositivo no está emparejado."
        case .peerOffline: "El Mac no está conectado al servidor."
        case .pairingRejected(let reason): "El Mac rechazó el emparejamiento: \(reason)"
        case .timeout: "El Mac no ha respondido a tiempo."
        case .notConnected: "No hay conexión con el Mac."
        case .remote(let message): message
        }
    }
}

/// Firma con la que un dispositivo se presenta al servidor de enlace al conectar.
///
/// El servidor comprueba que el id es el de la clave y que la firma es válida, así que
/// nadie puede ocupar la sala de un Mac ni hacerse pasar por un iPhone conociendo su id.
public enum SignalingAuth {
    /// Debe coincidir con AUTH_CONTEXT en signaling/src/index.ts.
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
