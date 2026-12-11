import Foundation
import RemoteKit

/// The paired Macs and pairing a new one: by QR, pasted link or a link opened from outside the app.
public struct OnboardingState: Equatable {
    public var macs: [PairedMac]
    public var isPairing = false
    /// Code that must also be checked on the Mac to accept the pairing.
    public var code: String?
    public var error: String?
    /// The iPhone's key couldn't be read or created: pairing is impossible.
    public var identityError: String?
    /// Invite that came in through an external link (web, message…): confirmed before pairing.
    public var pendingInvite: PairingInvite?
    public var showingScanner = false
    public var showingPaste = false
    public var pastedLink = ""

    public init(macs: [PairedMac], identityError: String? = nil) {
        self.macs = macs
        self.identityError = identityError
    }

    /// The Mac being controlled: the last one paired.
    public var currentMac: PairedMac? { macs.first }
    public var visibleError: String? { error ?? identityError }
}

public enum OnboardingIntent: Equatable {
    /// Link opened from outside the app: we don't pair without the user confirming.
    case receivedLink(URL)
    case confirmInvite(PairingInvite)
    case cancelInvite
    case pairLink(String)
    case showScanner(Bool)
    case scanned(String)
    case showPaste(Bool)
    case editPastedLink(String)
    case submitPastedLink
    case cancelPaste
    case awaitingConfirmation(code: String)
    case paired(PairedMac)
    case failed(String)
    case forget(PairedMac)
    /// UI tests only: no paired Macs.
    case reset
}

public struct OnboardingFeature {
    /// nil when the iPhone has no identity (then pairing does nothing, the error is already shown).
    let pairer: MacPairing?
    let storage: PairingStoring
    /// A new Mac was paired: the app connects to it.
    let onPaired: @MainActor () -> Void

    public init(pairer: MacPairing?, storage: PairingStoring, onPaired: @escaping @MainActor () -> Void) {
        self.pairer = pairer
        self.storage = storage
        self.onPaired = onPaired
    }

    public func reduce(_ state: inout OnboardingState, _ intent: OnboardingIntent) -> Effect<OnboardingIntent> {
        switch intent {
        case .receivedLink(let url):
            do {
                state.pendingInvite = try PairingInvite(link: url)
            } catch {
                state.error = error.localizedDescription
            }
        case .confirmInvite(let invite):
            // Takes the invite already captured: the alert clears `pendingInvite` as it closes.
            state.pendingInvite = nil
            return pair(invite, in: &state)
        case .cancelInvite:
            state.pendingInvite = nil
        case .pairLink(let text):
            do {
                return pair(try PairingInvite(linkString: text), in: &state)
            } catch {
                state.error = error.localizedDescription
            }
        case .scanned(let code):
            state.showingScanner = false
            return reduce(&state, .pairLink(code))
        case .submitPastedLink:
            let link = state.pastedLink
            state.pastedLink = ""
            return reduce(&state, .pairLink(link))
        default:
            return reduceProgress(&state, intent)
        }
        return .none
    }

    private func reduceProgress(_ state: inout OnboardingState, _ intent: OnboardingIntent) -> Effect<OnboardingIntent> {
        switch intent {
        case .showScanner(let showing):
            state.showingScanner = showing
        case .showPaste(let showing):
            state.showingPaste = showing
        case .editPastedLink(let text):
            state.pastedLink = text
        case .cancelPaste:
            state.pastedLink = ""
        case .awaitingConfirmation(let code):
            state.code = code
        case .paired(let mac):
            state.macs.removeAll { $0.id == mac.id }
            state.macs.insert(mac, at: 0)
            finish(&state)
            return save(state.macs, then: onPaired)
        case .failed(let message):
            state.error = message
            finish(&state)
        case .forget(let mac):
            state.macs.removeAll { $0.id == mac.id }
            return save(state.macs)
        case .reset:
            state.macs = []
            return save([])
        default:
            break
        }
        return .none
    }

    private func pair(_ invite: PairingInvite, in state: inout OnboardingState) -> Effect<OnboardingIntent> {
        guard let pairer else { return .none }
        state.error = nil
        state.code = nil
        state.isPairing = true
        return .run { send in
            do {
                let mac = try await pairer.pair(with: invite) { code in send.start(.awaitingConfirmation(code: code)) }
                await send(.paired(mac))
            } catch {
                await send(.failed(error.localizedDescription))
            }
        }
    }

    private func finish(_ state: inout OnboardingState) {
        state.isPairing = false
        state.code = nil
    }

    private func save(_ macs: [PairedMac], then next: (@MainActor () -> Void)? = nil) -> Effect<OnboardingIntent> {
        .immediate { [storage] in
            storage.save(macs)
            next?()
        }
    }
}
