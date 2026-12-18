import Foundation
import os
import RemoteKit
import RemoteKitRTC

private let log = Logger(subsystem: "com.joseojalvo.macremote.ios", category: "broadcast")

/// Gets the iPhone's screen broadcast ready: its own key, registered on the Mac over this
/// session, and saved where the ReplayKit extension can read it.
extension MacConnection {
    func prepareScreenBroadcast() async {
        guard let group = CasterKeychain.accessGroup else { return }
        let saved = CasterKeychain.load(accessGroup: group)
        let identity = (try? saved?.identity()) ?? DeviceIdentity()
        do {
            try await requestOK(.registerScreenCaster(publicKey: identity.publicKey))
            let credentials = CasterCredentials(
                privateKey: identity.privateKey.rawRepresentation, server: mac.server, macKey: mac.publicKey
            )
            if credentials != saved { try CasterKeychain.save(credentials, accessGroup: group) }
        } catch {
            // An older agent doesn't know the request: the broadcast just isn't available.
            log.notice("Emisión de pantalla no disponible: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Forgetting the Mac also removes the broadcast's key for it (the Mac revokes it too).
    func forgetScreenBroadcast() {
        guard let group = CasterKeychain.accessGroup,
              CasterKeychain.load(accessGroup: group)?.macKey == mac.publicKey else { return }
        CasterKeychain.delete(accessGroup: group)
    }
}
