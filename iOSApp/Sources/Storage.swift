import Foundation
import RemoteKit
import Security
import UIKit

/// The iPhone's private key, stored in the keychain for this device only
/// (not copied to iCloud or to another iPhone's backups).
enum PhoneIdentityStore {
    private static let service = "com.joseojalvo.macremote.identity"

    static func loadOrCreate() throws -> DeviceIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data {
            return try DeviceIdentity(rawRepresentation: data)
        }

        let identity = DeviceIdentity()
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: identity.privateKey.rawRepresentation,
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: L("No se pudo guardar la clave en el llavero (\(Int(status)))."),
            ])
        }
        return identity
    }
}

/// A Mac this iPhone is paired with.
struct PairedMac: Codable, Identifiable, Equatable {
    var id: String { DeviceIdentity.deviceID(for: publicKey) }
    var publicKey: Data
    var name: String
    var server: URL
    var pairedAt: Date
}

enum PairedMacStore {
    private static let key = "pairedMacs"

    static func load() -> [PairedMac] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PairedMac].self, from: data)) ?? []
    }

    static func save(_ macs: [PairedMac]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(macs), forKey: key)
    }
}

enum PhoneInfo {
    @MainActor static var name: String { UIDevice.current.name }
}
