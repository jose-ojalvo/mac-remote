import Foundation
import LocalAuthentication
import Observation
import RemoteKit

@MainActor
@Observable
final class AppModel {
    private(set) var macs: [PairedMac] = PairedMacStore.load()
    private(set) var connection: MacConnection?
    private(set) var isUnlocked = false
    private(set) var identityError: String?
    var pairingError: String?
    var isPairing = false
    /// Código que hay que ver también en el Mac para aceptar el emparejamiento.
    private(set) var pairingCode: String?
    /// Invitación llegada por un enlace externo (web, mensaje…): se confirma antes de emparejar.
    var pendingInvite: PairingInvite?

    private var identity: DeviceIdentity?
    private var isAuthenticating = false
    /// Tras cancelar Face ID no lo volvemos a pedir solo: el usuario pulsa «Desbloquear».
    private var autoUnlockAllowed = true

    init() {
        do {
            identity = try PhoneIdentityStore.loadOrCreate()
        } catch {
            identityError = error.localizedDescription
        }
    }

    var currentMac: PairedMac? { macs.first }

    // MARK: - Bloqueo con Face ID

    /// Lo llama la app al volver a primer plano. Mientras se muestra Face ID la app pasa
    /// por inactiva y activa: sin estas guardas, cancelar abriría Face ID otra vez sin fin.
    func autoUnlock() async {
        guard autoUnlockAllowed else { return }
        await unlock()
    }

    func unlock() async {
        guard !isUnlocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        #if targetEnvironment(simulator)
        isUnlocked = true
        #else
        let context = LAContext()
        context.localizedCancelTitle = "Cancelar"
        do {
            isUnlocked = try await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "Desbloquea el acceso a tu Mac"
            )
        } catch {
            isUnlocked = false
        }
        #endif
        autoUnlockAllowed = isUnlocked
        if isUnlocked { connect() }
    }

    func lock() {
        isUnlocked = false
        autoUnlockAllowed = true
        // Oyendo el Mac o hablando por él (una llamada), la conexión sigue con el iPhone
        // bloqueado; la app sí se bloquea y pide Face ID al volver.
        if connection?.isUsingAudio != true { connection?.stop() }
    }

    // MARK: - Conexión

    func connect() {
        guard isUnlocked, let identity, let mac = currentMac else { return }
        if connection?.mac != mac {
            connection?.stop()
            connection = MacConnection(mac: mac, identity: identity)
        }
        connection?.start()
    }

    // MARK: - Emparejamiento

    /// Enlace abierto desde fuera de la app: no emparejamos sin que el usuario lo confirme.
    func receivedLink(_ url: URL) {
        do {
            pendingInvite = try PairingInvite(link: url)
        } catch {
            pairingError = error.localizedDescription
        }
    }

    /// Recibe la invitación ya capturada: al cerrarse, la alerta borra `pendingInvite`
    /// antes de que llegue a ejecutarse la tarea asíncrona del botón.
    func confirm(_ invite: PairingInvite) async {
        pendingInvite = nil
        await pair(with: invite)
    }

    func pair(withLink text: String) async {
        do {
            await pair(with: try PairingInvite(linkString: text))
        } catch {
            pairingError = error.localizedDescription
        }
    }

    private func pair(with invite: PairingInvite) async {
        guard let identity else { return }
        pairingError = nil
        pairingCode = nil
        isPairing = true
        defer {
            isPairing = false
            pairingCode = nil
        }
        do {
            let mac = try await PairingService.pair(with: invite, identity: identity) { [weak self] code in
                self?.pairingCode = code
            }
            macs.removeAll { $0.id == mac.id }
            macs.insert(mac, at: 0)
            PairedMacStore.save(macs)
            connection?.stop()
            connection = nil
            connect()
        } catch {
            pairingError = error.localizedDescription
        }
    }

    func forget(_ mac: PairedMac) {
        if connection?.mac == mac {
            connection?.unpair()
            connection?.stop()
            connection = nil
        }
        macs.removeAll { $0.id == mac.id }
        PairedMacStore.save(macs)
        connect()
    }
}

#if DEBUG
extension AppModel {
    /// Solo para las pruebas de interfaz: empieza sin Macs emparejados.
    func resetForUITests() {
        connection?.stop()
        connection = nil
        macs = []
        PairedMacStore.save([])
    }
}
#endif
