import Foundation
import RemoteKit
import Security

/// What the screen broadcast needs to reach the Mac: its own key (registered on the Mac by the
/// app) and which Mac and server. The app writes it to a keychain group shared with the
/// broadcast extension; it never leaves this iPhone.
public struct CasterCredentials: Codable, Equatable, Sendable {
    public var privateKey: Data
    public var server: URL
    public var macKey: Data

    public init(privateKey: Data, server: URL, macKey: Data) {
        self.privateKey = privateKey
        self.server = server
        self.macKey = macKey
    }

    public func identity() throws -> DeviceIdentity {
        try DeviceIdentity(rawRepresentation: privateKey)
    }
}

/// The shared keychain item. `accessGroup` is the team prefix plus `CasterKeychain.group`.
public enum CasterKeychain {
    public static let group = "com.joseojalvo.macremote.shared"
    private static let service = "com.joseojalvo.macremote.caster"

    /// The access group, from the `AppIdentifierPrefix` the target's Info.plist carries.
    public static var accessGroup: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String,
              !prefix.isEmpty, !prefix.hasPrefix("$") else { return nil }
        return prefix + group
    }

    public static func load(accessGroup: String) -> CasterCredentials? {
        var query = baseQuery(accessGroup)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(CasterCredentials.self, from: data)
    }

    public static func save(_ credentials: CasterCredentials, accessGroup: String) throws {
        let data = try JSONEncoder().encode(credentials)
        let query = baseQuery(accessGroup)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    public static func delete(accessGroup: String) {
        SecItemDelete(baseQuery(accessGroup) as CFDictionary)
    }

    private static func baseQuery(_ accessGroup: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup
        ]
    }
}
