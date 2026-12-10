import CryptoKit
import Foundation

/// Lo que viaja dentro del QR que muestra el Mac para emparejar un iPhone.
///
/// Lleva la clave pública del Mac (para que el iPhone pueda comprobar después que habla
/// con ese Mac y no con un impostor) y un token de un solo uso que caduca en minutos.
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

    /// Lo que presenta un iPhone aún no emparejado para entrar en la sala del Mac mientras
    /// esta invitación está abierta. Se deriva del token, pero no sirve para emparejarse:
    /// el servidor solo ve esto, y el Mac exige el token.
    public var roomPass: String {
        SHA256.hash(data: Data("macremote-room-pass|".utf8) + token).map { String(format: "%02x", $0) }.joined()
    }

    enum CodingKeys: String, CodingKey {
        case version = "v", server = "s", macKey = "k", macName = "n", token = "t", expires = "e"
    }

    // MARK: Enlace macremote://pair?d=...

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
        guard
            link.scheme == Self.scheme, link.host == "pair",
            let payload = URLComponents(url: link, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "d" })?.value,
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

extension Data {
    public func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public init?(base64URLEncoded string: String) {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}

/// Código de 6 cifras que muestran a la vez el Mac y el iPhone al emparejar.
///
/// Sale de las dos claves públicas y del token: si alguien con el enlace copiado se cuela,
/// el Mac enseña un código distinto del que ves en tu iPhone y basta con rechazarlo.
public enum PairingCode {
    public static func make(macKey: Data, phoneKey: Data, token: Data) -> String {
        let digest = SHA256.hash(data: Data("macremote-pair-code|".utf8) + macKey + phoneKey + token)
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let digits = String(format: "%06u", value)
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }
}
