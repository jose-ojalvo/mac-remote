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
    /// Code that must also be checked on the Mac to accept the pairing.
    private(set) var pairingCode: String?
    /// Invite that came in through an external link (web, message…): confirmed before pairing.
    var pendingInvite: PairingInvite?

    /// App language. Changing it redraws every screen and tells the connected Mac.
    var language: AppLanguage = .stored {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.storageKey)
            Localization.apply(language)
            Task { await connection?.refresh() }
        }
    }

    private var identity: DeviceIdentity?
    private var isAuthenticating = false
    /// After Face ID is cancelled we don't ask again on our own: the user taps «Desbloquear» (Unlock).
    private var autoUnlockAllowed = true

    init() {
        Localization.apply(language)
        do {
            identity = try PhoneIdentityStore.loadOrCreate()
        } catch {
            identityError = error.localizedDescription
        }
    }

    var currentMac: PairedMac? { macs.first }

    // MARK: - Face ID lock

    /// Called by the app when it returns to the foreground. While Face ID is showing, the app goes
    /// inactive and active again: without these guards, cancelling would reopen Face ID endlessly.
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
            context.localizedCancelTitle = L("Cancelar")
            do {
                isUnlocked = try await context.evaluatePolicy(
                    .deviceOwnerAuthentication, localizedReason: L("Desbloquea el acceso a tu Mac")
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
        // While listening to the Mac or talking through it (a call), the connection stays up with the iPhone
        // locked; the app itself does lock and asks for Face ID on return.
        if connection?.isUsingAudio != true { connection?.stop() }
    }

    // MARK: - Connection

    func connect() {
        guard isUnlocked, let identity, let mac = currentMac else { return }
        if connection?.mac != mac {
            connection?.stop()
            connection = MacConnection(mac: mac, identity: identity)
        }
        connection?.start()
    }

    // MARK: - Pairing

    /// Link opened from outside the app: we don't pair without the user confirming.
    func receivedLink(_ url: URL) {
        do {
            pendingInvite = try PairingInvite(link: url)
        } catch {
            pairingError = error.localizedDescription
        }
    }

    /// Takes the invite already captured: when it closes, the alert clears `pendingInvite`
    /// before the button's async task gets to run.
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
        /// UI tests only: starts with no paired Macs.
        func resetForUITests() {
            connection?.stop()
            connection = nil
            macs = []
            PairedMacStore.save([])
            language = .system
        }
    }
#endif
