import CryptoKit
import Foundation

/// What travels inside the QR code the Mac shows to pair an iPhone.
///
/// It carries the Mac's public key (so the iPhone can later verify it's talking
/// to that Mac and not an impostor) and a single-use token that expires within minutes.
public struct PairingInvite: Codable, Equatable, Sendable {
    public static let scheme = "macremote"
    public static let currentVersion = 1

    public var version: Int
    public var server: URL
    public var macKey: Data
    public var macName: String
    public var token: Data
    public var expires: Date

    public init(server: URL, macKey: Data, macName: String, token: Data, expires: Date) {
        self.version = Self.currentVersion
        self.server = server
        self.macKey = macKey
        self.macName = macName
        self.token = token
        self.expires = expires
    }

    public var macID: String { DeviceIdentity.deviceID(for: macKey) }

    public func isExpired(now: Date = .now) -> Bool { now >= expires }

    /// What a not-yet-paired iPhone presents to enter the Mac's room while
    /// this invite is open. It's derived from the token but can't be used to pair:
    /// the server only sees this, and the Mac requires the token.
    public var roomPass: String {
        SHA256.hash(data: Data("macremote-room-pass|".utf8) + token).map { String(format: "%02x", $0) }.joined()
    }

    enum CodingKeys: String, CodingKey {
        case version = "v", server = "s", macKey = "k", macName = "n", token = "t", expires = "e"
    }

    // MARK: Link macremote://pair?d=...

    public func link() throws -> URL {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let payload = try encoder.encode(self).base64URLEncodedString()
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "pair"
        components.queryItems = [URLQueryItem(name: "d", value: payload)]
        guard let url = components.url else { throw RemoteError.invalidInvite }
        return url
    }

    public init(link: URL) throws {
        let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems
        guard
            link.scheme == Self.scheme, link.host == "pair",
            let payload = items?.first(where: { $0.name == "d" })?.value,
            let data = Data(base64URLEncoded: payload)
        else { throw RemoteError.invalidInvite }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let invite = try? decoder.decode(PairingInvite.self, from: data),
              invite.version == Self.currentVersion, invite.macKey.count == 32, invite.token.count >= 16,
              ["http", "https", "ws", "wss"].contains(invite.server.scheme?.lowercased() ?? "")
        else {
            throw RemoteError.invalidInvite
        }
        self = invite
    }

    public init(linkString: String) throws {
        guard let url = URL(string: linkString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw RemoteError.invalidInvite
        }
        try self.init(link: url)
    }
}

public extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded string: String) {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}

/// 6-digit code shown on both the Mac and the iPhone while pairing.
///
/// It comes from both public keys and the token: if someone with a copied link sneaks in,
/// the Mac shows a different code from the one on your iPhone and you just reject it.
public enum PairingCode {
    public static func make(macKey: Data, phoneKey: Data, token: Data) -> String {
        let digest = SHA256.hash(data: Data("macremote-pair-code|".utf8) + macKey + phoneKey + token)
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let digits = String(format: "%06u", value)
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }
}
