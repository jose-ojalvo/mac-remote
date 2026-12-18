import Foundation
import RemoteKit

/// What the pairing state machine needs from outside, injected so it stays pure.
public struct PairingEnvironment {
    /// The Mac's public key (nil if the identity couldn't be created: pairing is then impossible).
    public var macKey: Data?
    /// The Mac's name as the iPhone shows it (read each time: it can be renamed).
    public var macName: () -> String
    public var server: URL
    public var now: () -> Date
    /// The invitation's secret (16 random bytes in the app).
    public var makeToken: () -> Data
    /// Test mode: a fresh invitation after every attempt, so tests can pair again at once.
    public var reopensAfterEachAttempt = false

    public init(macKey: Data?, macName: @escaping () -> String, server: URL, now: @escaping () -> Date, makeToken: @escaping () -> Data) {
        self.macKey = macKey
        self.macName = macName
        self.server = server
        self.now = now
        self.makeToken = makeToken
    }
}

/// Pairing and trust: invitations, the confirmation at the Mac and the list of paired iPhones.
///
/// Pure: every method returns the effects to carry out, in order.
public struct Pairing {
    public static let invitationLifetime: TimeInterval = 5 * 60
    public static let maxRoomMembers = 64

    public private(set) var state: PairingState = .idle
    public private(set) var trusted: [TrustedDevice]
    public var environment: PairingEnvironment
    private var lastAccepted: (invite: PairingInvite, phoneID: String, token: Data)?

    public init(trusted: [TrustedDevice], environment: PairingEnvironment) {
        self.trusted = trusted
        self.environment = environment
    }

    public func isTrusted(_ phoneID: String) -> Bool {
        trusted.contains { $0.id == phoneID }
    }

    /// The server accepts up to 64: if there were more, the most recent ones.
    public var roomAccess: RoomAccess {
        let members = trusted.flatMap { device in [device.id] + (device.casterID.map { [$0] } ?? []) }
        var access = RoomAccess(allowed: Array(members.suffix(Self.maxRoomMembers)))
        switch state {
        case .waiting(let invite, _), .confirming(let invite, _):
            access.pairingPass = invite.roomPass
            access.pairingUntil = invite.expires
        default:
            break
        }
        return access
    }

    /// What to do with a signed message from `phoneID`.
    public func route(_ message: SignalMessage, from phoneID: String) -> SignalRoute {
        // A screen broadcast only sends its screen: it can't pair, forget or make requests.
        if let owner = casterOwner(phoneID) {
            switch message {
            case .offer: return .newCast(owner: owner)
            case .ice, .bye: return .cast
            default: return .ignore(reply: nil)
            }
        }
        if case .pairRequest(let token, let phoneName) = message { return .pairRequest(token: token, phoneName: phoneName) }
        // From here on only paired iPhones talk.
        guard isTrusted(phoneID) else {
            // Only to offers: that way a revoked iPhone knows it has to pair again
            // instead of waiting forever, without every message triggering a reply.
            guard case .offer = message else { return .ignore(reply: nil) }
            return .ignore(reply: .pairRejected(reason: L("Este Mac ya no reconoce este iPhone. Vuelve a emparejarlo.")))
        }
        switch message {
        case .unpair: return .forget
        case .offer: return .newSession
        default: return .session
        }
    }

    // MARK: - Invitations

    public mutating func start() -> [PairingEffect] {
        guard let macKey = environment.macKey else { return [] }
        var effects: [PairingEffect] = []
        if case .confirming = state { effects += answer(allow: false) }
        let invite = PairingInvite(
            server: environment.server, macKey: macKey, macName: environment.macName(),
            token: environment.makeToken(), expires: environment.now().addingTimeInterval(Self.invitationLifetime)
        )
        do {
            let link = try invite.link()
            state = .waiting(invite, link)
            return effects + [.syncRoom(roomAccess), .invitationReady(link)]
        } catch {
            state = .failed(error.localizedDescription)
            return effects + [.syncRoom(roomAccess)]
        }
    }

    public mutating func cancel() -> [PairingEffect] {
        if case .confirming = state { return answer(allow: false) }
        state = .idle
        return [.syncRoom(roomAccess)]
    }

    public mutating func receivePairRequest(from phoneID: String, key: Data, token: Data, phoneName: String) -> [PairingEffect] {
        // If the reply got lost (4G, app suspended) and the same iPhone repeats the same
        // token before it expires, we confirm again instead of rejecting it.
        if let accepted = lastAccepted, accepted.phoneID == phoneID, accepted.token == token,
           !accepted.invite.isExpired(now: environment.now()), isTrusted(phoneID) {
            return [.reply(.pairAccepted(macName: environment.macName()), to: phoneID)]
        }
        if case .confirming(_, let request) = state {
            guard request.phoneID == phoneID, request.token == token else {
                let reason = L("El Mac ya está confirmando otro emparejamiento. Si no es el tuyo, recházalo en el Mac y genera un código nuevo.") // swiftlint:disable:this line_length
                return [.reply(.pairRejected(reason: reason), to: phoneID)]
            }
            return [.reply(.pairPending, to: phoneID)]
        }
        guard case .waiting(let invite, _) = state else {
            return [.reply(.pairRejected(reason: L("El Mac no está esperando un emparejamiento.")), to: phoneID)]
        }
        guard !invite.isExpired(now: environment.now()) else {
            state = .failed(L("La invitación caducó."))
            // Reply first: when the room closes, the server kicks out the unpaired iPhone.
            return [.reply(.pairRejected(reason: L("La invitación ha caducado.")), to: phoneID), .syncRoom(roomAccess)] + reopenIfNeeded()
        }
        guard token == invite.token, let macKey = environment.macKey else {
            return [.reply(.pairRejected(reason: L("Código de emparejamiento incorrecto.")), to: phoneID)]
        }
        // The token only proves the requester has the QR. The person at the Mac decides:
        // so having copied the link isn't enough.
        let request = PairingRequest(
            phoneID: phoneID, key: key, name: String(phoneName.prefix(60)), token: token,
            code: PairingCode.make(macKey: macKey, phoneKey: key, token: token)
        )
        state = .confirming(invite, request)
        return [.reply(.pairPending, to: phoneID), .askForConfirmation(request)]
    }

    /// The person at the Mac (or, in tests, the pairing-decision file) decides. `reason` is what a
    /// rejected iPhone is told (by default, that it was rejected at the Mac).
    public mutating func answer(allow: Bool, reason: String? = nil) -> [PairingEffect] {
        guard case .confirming(let invite, let request) = state else { return [] }
        var effects: [PairingEffect] = [.confirmationEnded]
        if allow, !invite.isExpired(now: environment.now()) {
            let now = environment.now()
            trusted.removeAll { $0.id == request.phoneID }
            trusted.append(TrustedDevice(publicKey: request.key, name: request.name, pairedAt: now, lastSeen: now))
            state = .paired(name: request.name)
            lastAccepted = (invite, request.phoneID, request.token)
            // Room first (the iPhone can now enter as paired) and then the reply.
            let accepted = SignalMessage.pairAccepted(macName: environment.macName())
            effects += [.saveTrust(trusted), .syncRoom(roomAccess), .reply(accepted, to: request.phoneID)]
        } else {
            // The invitation is discarded: if someone had the link, it's no longer any use.
            let message = allow ? L("La invitación ha caducado.") : reason ?? L("Se rechazó en el Mac.")
            state = .failed(allow ? L("La invitación caducó.") : L("Emparejamiento rechazado. Genera un código nuevo si quieres volver a intentarlo.")) // swiftlint:disable:this line_length
            // The opposite of accepting: reply first and then close the room
            // (the server kicks out the unpaired iPhone and the reason would never reach it).
            effects += [.reply(.pairRejected(reason: message), to: request.phoneID), .syncRoom(roomAccess)]
        }
        return effects + reopenIfNeeded()
    }

    /// The confirmation's time ran out. Ignored if that request is no longer the one being confirmed.
    public mutating func confirmationTimedOut(_ request: PairingRequest) -> [PairingEffect] {
        guard case .confirming(_, let pending) = state, pending == request else { return [] }
        return answer(allow: false, reason: L("No se confirmó en el Mac a tiempo."))
    }

    private mutating func reopenIfNeeded() -> [PairingEffect] {
        environment.reopensAfterEachAttempt ? start() : []
    }

    // MARK: - Trust

    /// Forgets an iPhone (and its screen broadcast): the server kicks them out of the room right then.
    public mutating func revoke(_ phoneID: String) -> [PairingEffect] {
        let caster = trusted.first { $0.id == phoneID }?.casterID
        trusted.removeAll { $0.id == phoneID }
        return [.saveTrust(trusted), .syncRoom(roomAccess), .closeSession(phoneID)] + (caster.map { [.closeSession($0)] } ?? [])
    }

    /// The paired iPhone whose screen broadcast has this id.
    public func casterOwner(_ id: String) -> String? {
        trusted.first { $0.casterID == id }?.id
    }

    /// A paired iPhone registers its screen broadcast's key over its (already authenticated)
    /// session. Refused for keys that aren't Ed25519 public keys or that belong to a device.
    public mutating func registerCaster(_ key: Data, for phoneID: String) -> [PairingEffect]? {
        guard key.count == 32, let index = trusted.firstIndex(where: { $0.id == phoneID }) else { return nil }
        let id = DeviceIdentity.deviceID(for: key)
        guard key != environment.macKey, !trusted.contains(where: { $0.id == id }),
              casterOwner(id) ?? phoneID == phoneID else { return nil }
        guard trusted[index].casterKey != key else { return [] }
        let old = trusted[index].casterID
        trusted[index].casterKey = key
        return [.saveTrust(trusted), .syncRoom(roomAccess)] + (old.map { [.closeSession($0)] } ?? [])
    }

    public mutating func markSeen(_ phoneID: String) -> [PairingEffect] {
        guard let index = trusted.firstIndex(where: { $0.id == phoneID }) else { return [] }
        trusted[index].lastSeen = environment.now()
        return [.saveTrust(trusted)]
    }

    public func deviceName(_ phoneID: String) -> String {
        trusted.first { $0.id == phoneID }?.name ?? "iPhone"
    }
}
