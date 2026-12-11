import Foundation
import RemoteKit
import RemoteKitRTC

/// Pairs this iPhone with the Mac from the QR code.
///
/// Sends the QR token signed with the iPhone's key and only accepts the response
/// if it is signed with the Mac's key that came in the QR. The Mac also requires
/// someone in front of it to confirm by comparing the code shown on both.
@MainActor
enum PairingService {
    /// Until the Mac replies (accepted, rejected or awaiting confirmation).
    static let answerTimeout: Duration = .seconds(20)
    /// How long someone may take to confirm it on the Mac (the Mac waits 2 minutes).
    static let confirmationTimeout: Duration = .seconds(130)

    static func code(for invite: PairingInvite, identity: DeviceIdentity) -> String {
        PairingCode.make(macKey: invite.macKey, phoneKey: identity.publicKey, token: invite.token)
    }

    /// `onAwaitingConfirmation` is called once the Mac has seen the request and is waiting
    /// for someone to accept it: that's the moment to show the code.
    static func pair(
        with invite: PairingInvite, identity: DeviceIdentity, onAwaitingConfirmation: @escaping (String) -> Void
    ) async throws -> PairedMac {
        guard !invite.isExpired() else { throw RemoteError.inviteExpired }

        // The room password lets an unpaired iPhone in while the invite lasts.
        let client = SignalingClient(
            server: invite.server, room: invite.macID, identity: identity, role: .phone, roomPass: invite.roomPass
        )
        let verifier = EnvelopeVerifier(myID: identity.deviceID)
        let phoneName = PhoneInfo.name

        defer {
            client.onInbound = nil
            client.stop()
        }

        return try await withCheckedThrowingContinuation { continuation in
            var finished = false
            var requested = false
            var timeout: Task<Void, Never>?

            func finish(_ result: Result<PairedMac, Error>) {
                guard !finished else { return }
                finished = true
                timeout?.cancel()
                continuation.resume(with: result)
            }

            func restartTimeout(_ duration: Duration) {
                timeout?.cancel()
                timeout = Task {
                    try? await Task.sleep(for: duration)
                    guard !Task.isCancelled else { return }
                    finish(.failure(RemoteError.timeout))
                }
            }

            client.onInbound = { inbound in
                switch inbound {
                case .presence(let peer, let online):
                    guard online, peer == invite.macID else {
                        finish(.failure(RemoteError.peerOffline))
                        return
                    }
                    guard !requested else { return }
                    requested = true
                    do {
                        try client.send(.pairRequest(token: invite.token, phoneName: phoneName), to: invite.macID)
                    } catch {
                        finish(.failure(error))
                    }

                case .signal(let envelope):
                    guard envelope.key == invite.macKey,
                          let body = try? verifier.open(envelope, now: client.now) else { return }
                    switch body.message {
                    case .pairPending:
                        onAwaitingConfirmation(code(for: invite, identity: identity))
                        restartTimeout(confirmationTimeout)
                    case .pairAccepted(let macName):
                        finish(.success(PairedMac(publicKey: invite.macKey, name: macName, server: invite.server, pairedAt: .now)))
                    case .pairRejected(let reason):
                        finish(.failure(RemoteError.pairingRejected(reason)))
                    default:
                        break
                    }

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

            client.start()
            restartTimeout(answerTimeout)
        }
    }
}
