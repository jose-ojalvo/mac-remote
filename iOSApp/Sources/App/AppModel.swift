import Foundation
import Observation
import PhoneCore
import RemoteKit

/// The root coordinator: Face ID lock, the language, and the session with the current Mac.
/// Pairing lives in its own store; each connection gets a `MacSession` with its features.
@MainActor
@Observable
final class AppModel {
    @ObservationIgnored private(set) lazy var pairing = Store(
        OnboardingState(macs: storage.load(), identityError: identityError),
        reduce: OnboardingFeature(pairer: identity.map(PairingService.init), storage: storage) { [weak self] in
            self?.paired()
        }.reduce
    )
    /// The connection with the current Mac and its features (nil before pairing or while locked out).
    private(set) var session: MacSession?
    private(set) var isUnlocked = false

    /// App language. Changing it redraws every screen and tells the connected Mac.
    var language: AppLanguage = .stored {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.storageKey)
            Localization.apply(language)
            Task { await session?.connection.refresh() }
        }
    }

    @ObservationIgnored private let storage = PairedMacStore()
    @ObservationIgnored private let identity: DeviceIdentity?
    @ObservationIgnored private let identityError: String?
    @ObservationIgnored private var isAuthenticating = false
    /// After Face ID is cancelled we don't ask again on our own: the user taps «Desbloquear» (Unlock).
    @ObservationIgnored private var autoUnlockAllowed = true

    init() {
        // The language first, so a keychain error is already in it.
        Localization.apply(AppLanguage.stored)
        do {
            identity = try PhoneIdentityStore.loadOrCreate()
            identityError = nil
        } catch {
            identity = nil
            identityError = error.localizedDescription
        }
    }

    var currentMac: PairedMac? { pairing.state.currentMac }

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
        isUnlocked = await DeviceOwnerLock.authenticate()
        autoUnlockAllowed = isUnlocked
        if isUnlocked { connect() }
    }

    func lock() {
        isUnlocked = false
        autoUnlockAllowed = true
        session?.audio.send(.appActive(false))
        // While listening to the Mac or talking through it (a call), or with its screen floating, the
        // connection stays up with the iPhone locked; the app itself does lock and asks for Face ID on return.
        let keepsConnection = session?.connection.isUsingAudio == true || session?.audio.state.needsConnection == true
        if !keepsConnection { session?.connection.stop() }
    }

    /// Back in front: the floating screen closes and the screen view comes back (`AudioFeature`).
    func becameActive() async {
        session?.audio.send(.appActive(true))
        await autoUnlock()
    }

    // MARK: - Connection

    func connect() {
        guard isUnlocked, let identity, let mac = currentMac else { return }
        if session?.mac != mac {
            session?.end()
            session = MacSession(mac: mac, identity: identity)
        }
        session?.connection.start()
    }

    /// A new Mac was paired: start over with it.
    private func paired() {
        session?.end()
        session = nil
        connect()
    }

    func forget(_ mac: PairedMac) {
        if session?.mac == mac {
            session?.connection.unpair()
            session?.end()
            session = nil
        }
        pairing.send(.forget(mac))
        connect()
    }
}

#if DEBUG
    extension AppModel {
        /// UI tests only: starts with no paired Macs.
        func resetForUITests() {
            session?.end()
            session = nil
            pairing.send(.reset)
            ClipboardHistoryFile.erase()
            language = .system
        }
    }
#endif
