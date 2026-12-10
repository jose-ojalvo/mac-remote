import Foundation
import RemoteKit
import RemoteKitRTC

/// Empareja este iPhone con el Mac del QR.
///
/// Manda el token del QR firmado con la clave del iPhone y solo acepta la respuesta
/// si viene firmada con la clave del Mac que venía en el QR. El Mac, además, pide que
/// alguien lo confirme delante de él comparando el código que se muestra en los dos.
@MainActor
enum PairingService {
    /// Hasta que el Mac contesta (aceptado, rechazado o pendiente de confirmar).
    static let answerTimeout: Duration = .seconds(20)
    /// Lo que puede tardar alguien en confirmarlo en el Mac (el Mac espera 2 minutos).
    static let confirmationTimeout: Duration = .seconds(130)

    static func code(for invite: PairingInvite, identity: DeviceIdentity) -> String {
        PairingCode.make(macKey: invite.macKey, phoneKey: identity.publicKey, token: invite.token)
    }

    /// `onAwaitingConfirmation` se llama cuando el Mac ya ha visto la solicitud y espera
    /// a que alguien la acepte: es el momento de enseñar el código.
    static func pair(
        with invite: PairingInvite, identity: DeviceIdentity, onAwaitingConfirmation: @escaping (String) -> Void
    ) async throws -> PairedMac {
        guard !invite.isExpired() else { throw RemoteError.inviteExpired }

        // La contraseña de sala deja entrar a un iPhone sin emparejar mientras dura la invitación.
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
                        // El servidor ya no acepta esta invitación: caducó o se generó otra.
                        finish(.failure(RemoteError.pairingRejected("Esta invitación ya no es válida. Genera un código nuevo en el Mac.")))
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
