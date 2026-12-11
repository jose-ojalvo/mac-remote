import Foundation
import RemoteKit

/// The signaling server's wire format and the client's pure rules, without sockets: what
/// `SignalingClient` sends and receives, its reconnection backoff and the server's URLs.
enum SignalingWire {
    /// First wait after a failed connection; it doubles on every failure up to `maxRetryDelay`.
    static let firstRetryDelay: TimeInterval = 1
    static let maxRetryDelay: TimeInterval = 30

    static func nextRetryDelay(after delay: TimeInterval) -> TimeInterval {
        min(delay * 2, maxRetryDelay)
    }

    /// The Mac's room: `{"type":"room","allowed":[…],"pairing":{"pass":…,"ttl":ms} | null}`.
    /// The pairing carries the time remaining, not a timestamp: it doesn't depend on anyone's clock.
    static func roomMessage(_ config: SignalingClient.RoomConfig, now: Date) -> String? {
        var payload: [String: Any] = ["type": "room", "allowed": config.allowed]
        if let pass = config.pairingPass, let until = config.pairingUntil {
            let ttl = max(0, Int(until.timeIntervalSince(now) * 1000))
            payload["pairing"] = ["pass": pass, "ttl": ttl]
        } else {
            payload["pairing"] = NSNull()
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    /// `{"type":"signal","to":…,"data":<signed envelope>}`
    static func signalMessage(_ envelope: SignedEnvelope, to recipient: String) throws -> String {
        let data = try JSONEncoder().encode(Outbound(type: "signal", to: recipient, data: envelope))
        guard let text = String(bytes: data, encoding: .utf8) else { throw RemoteError.notConnected }
        return text
    }

    /// What the server sent, or nil for keep-alives («pong») and anything not understood.
    static func parse(_ text: String) -> SignalingClient.Inbound? {
        guard text != "pong", let data = text.data(using: .utf8),
              let message = try? JSONDecoder().decode(ServerMessage.self, from: data) else { return nil }
        switch message.type {
        case "signal":
            return message.data.map { .signal($0) }
        case "presence":
            return .presence(peer: message.peer, online: message.online)
        case "error":
            return .error(code: message.code ?? "unknown", peer: message.peer)
        default:
            return nil
        }
    }

    /// The server's URL with another scheme pair (`https`/`http` or `wss`/`ws`) and `path` appended.
    static func endpoint(_ server: URL, secure: String, plain: String, path: String) -> URLComponents? {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = (components.scheme == "https" || components.scheme == "wss") ? secure : plain
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + path
        components.query = nil
        return components
    }

    /// GET /time answers `{"now": <ms>}`: the offset is measured against the request's midpoint.
    static func clockOffset(timeResponse data: Data, sent: Date, received: Date) -> TimeInterval? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let serverMillis = (object["now"] as? NSNumber)?.doubleValue else { return nil }
        let midpoint = sent.addingTimeInterval(received.timeIntervalSince(sent) / 2)
        return serverMillis / 1000 - midpoint.timeIntervalSince1970
    }

    private struct Outbound: Encodable {
        let type: String
        let to: String
        let data: SignedEnvelope
    }

    private struct ServerMessage: Decodable {
        let type: String
        let data: SignedEnvelope?
        let peer: String?
        /// Missing means offline.
        let online: Bool
        let code: String?

        private enum CodingKeys: String, CodingKey { case type, data, peer, online, code }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            data = try container.decodeIfPresent(SignedEnvelope.self, forKey: .data)
            peer = try container.decodeIfPresent(String.self, forKey: .peer)
            online = try container.decodeIfPresent(Bool.self, forKey: .online) ?? false
            code = try container.decodeIfPresent(String.self, forKey: .code)
        }
    }
}
