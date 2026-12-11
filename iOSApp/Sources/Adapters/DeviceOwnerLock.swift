import Foundation
import LocalAuthentication
import RemoteKit

/// Face ID / Touch ID / passcode before the app shows anything. In the simulator it always unlocks.
@MainActor
enum DeviceOwnerLock {
    static func authenticate() async -> Bool {
        #if targetEnvironment(simulator)
            return true
        #else
            let context = LAContext()
            context.localizedCancelTitle = L("Cancelar")
            do {
                return try await context.evaluatePolicy(
                    .deviceOwnerAuthentication, localizedReason: L("Desbloquea el acceso a tu Mac")
                )
            } catch {
                return false
            }
        #endif
    }
}
