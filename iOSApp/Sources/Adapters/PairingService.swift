import Foundation
import PhoneCore
import RemoteKit
import RemoteKitRTC

/// Pairs this iPhone with the Mac from the QR code.
///
/// Sends the QR token signed with the iPhone's key and only accepts the response
/// if it is signed with the Mac's key that came in the QR. The Mac also requires
/// someone in front of it to confirm by comparing the code shown on both.
@MainActor
final class PairingService: MacPairing {
    private let identity: DeviceIdentity

    init(identity: DeviceIdentity) {
        self.identity = identity
    }

    /// Until the Mac replies (accepted, rejected or awaiting confirmation).
    static let answerTimeout: Duration = .seconds(20)
    /// How long someone may take to confirm it on the Mac (the Mac waits 2 minutes).
    static let confirmationTimeout: Duration = .seconds(130)

    static func code(for invite: PairingInvite, identity: DeviceIdentity) -> String {
        PairingCode.make(macKey: invite.macKey, phoneKey: identity.publicKey, token: invite.token)
    }

    /// `onAwaitingConfirmation` is called once the Mac has seen the request and is waiting
    /// for someone to accept it: that's the moment to show the code.
    func pair(
        with invite: PairingInvite, onAwaitingConfirmation: @escaping @MainActor (String) -> Void
    ) async throws -> PairedMac {
        guard !invite.isExpired() else { throw RemoteError.inviteExpired }

        // The room password lets an unpaired iPhone in while the invite lasts.
        let client = SignalingClient(
            server: invite.server, room: invite.macID, identity: identity, role: .phone, roomPass: invite.roomPass
        )
        defer {
            client.onInbound = nil
            client.stop()
        }
        let attempt = PairingAttempt(
            invite: invite, client: client, identity: identity, onAwaitingConfirmation: onAwaitingConfirmation
        )
        return try await withCheckedThrowingContinuation { continuation in
            attempt.start(continuation)
        }
    }
}

/// One pairing request: sends it when the Mac is in the room and waits for its signed answer.
@MainActor
private final class PairingAttempt {
    private let invite: PairingInvite
    private let client: SignalingClient
    private let identity: DeviceIdentity
    private let verifier: EnvelopeVerifier
    private let onAwaitingConfirmation: @MainActor (String) -> Void
    private var continuation: CheckedContinuation<PairedMac, Error>?
    private var requested = false
    private var timeout: Task<Void, Never>?

    init(
        invite: PairingInvite, client: SignalingClient, identity: DeviceIdentity,
        onAwaitingConfirmation: @escaping @MainActor (String) -> Void
    ) {
        self.invite = invite
        self.client = client
        self.identity = identity
        self.verifier = EnvelopeVerifier(myID: identity.deviceID)
        self.onAwaitingConfirmation = onAwaitingConfirmation
    }

    func start(_ continuation: CheckedContinuation<PairedMac, Error>) {
        self.continuation = continuation
        client.onInbound = { [self] inbound in handle(inbound) }
        client.start()
        restartTimeout(PairingService.answerTimeout)
    }

    private func finish(_ result: Result<PairedMac, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        continuation.resume(with: result)
    }

    private func restartTimeout(_ duration: Duration) {
        timeout?.cancel()
        timeout = Task {
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            finish(.failure(RemoteError.timeout))
        }
    }

    private func handle(_ inbound: SignalingClient.Inbound) {
        switch inbound {
        case .presence(let peer, let online):
            guard online, peer == invite.macID else {
                finish(.failure(RemoteError.peerOffline))
                return
            }
            guard !requested else { return }
            requested = true
            do {
                try client.send(.pairRequest(token: invite.token, phoneName: PhoneInfo.name), to: invite.macID)
            } catch {
                finish(.failure(error))
            }

        case .signal(let envelope):
            guard envelope.key == invite.macKey,
                  let body = try? verifier.open(envelope, now: client.now) else { return }
            answered(body.message)

        case .error(let code, _):
            switch code {
            case "peer-offline":
                finish(.failure(RemoteError.peerOffline))
            case "not-paired":
                // The server no longer accepts this invite: it expired or another one was generated.
                finish(.failure(RemoteError.pairingRejected(L("Esta invitación ya no es válida. Genera un código nuevo en el Mac."))))
            default:
                break
            }
        }
    }

    private func answered(_ message: SignalMessage) {
        switch message {
        case .pairPending:
            onAwaitingConfirmation(PairingService.code(for: invite, identity: identity))
            restartTimeout(PairingService.confirmationTimeout)
        case .pairAccepted(let macName):
            finish(.success(PairedMac(publicKey: invite.macKey, name: macName, server: invite.server, pairedAt: .now)))
        case .pairRejected(let reason):
            finish(.failure(RemoteError.pairingRejected(reason)))
        default:
            break
        }
    }
}
