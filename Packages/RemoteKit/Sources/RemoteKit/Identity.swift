import CryptoKit
import Foundation

/// Identidad criptográfica de un dispositivo (Mac o iPhone).
///
/// Cada dispositivo tiene un par de claves Ed25519 que no sale nunca de él. El id del
/// dispositivo se deriva de la clave pública, así que nadie puede presentarse con el id
/// de otro sin tener su clave privada.
public struct DeviceIdentity: Sendable {
    public let privateKey: Curve25519.Signing.PrivateKey

    public init(privateKey: Curve25519.Signing.PrivateKey = .init()) {
        self.privateKey = privateKey
    }

    public init(rawRepresentation: Data) throws {
        self.privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)
    }

    public var publicKey: Data { privateKey.publicKey.rawRepresentation }
    public var deviceID: String { Self.deviceID(for: publicKey) }

    public func sign(_ data: Data) throws -> Data {
        try privateKey.signature(for: data)
    }

    /// 128 bits del SHA-256 de la clave pública, en hexadecimal (32 caracteres).
    public static func deviceID(for publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public static func isValidSignature(_ signature: Data, of data: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}

public enum RandomBytes {
    public static func make(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}
