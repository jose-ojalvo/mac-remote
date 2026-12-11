@testable import AgentCore
import Foundation
import RemoteKit
import Testing

/// A clock the test moves by hand.
private final class TestTime: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 2_000_000)
}

@Suite("Pairing state machine")
struct PairingTests {
    private let time = TestTime()
    private let token = Data(repeating: 7, count: 16)
    private let mac = DeviceIdentity()
    private let phoneKey = DeviceIdentity().publicKey
    private var phoneID: String { DeviceIdentity.deviceID(for: phoneKey) }

    private func makePairing(trusted: [TrustedDevice] = [], reopens: Bool = false) -> Pairing {
        let time = time
        let token = token
        var environment = PairingEnvironment(
            macKey: mac.publicKey, macName: { "Mac de prueba" }, server: URL(string: "https://relay.example") ?? URL(fileURLWithPath: "/"),
            now: { time.now }, makeToken: { token }
        )
        environment.reopensAfterEachAttempt = reopens
        return Pairing(trusted: trusted, environment: environment)
    }

    /// Waiting with an invitation, and the iPhone's request already being confirmed.
    private func confirming() -> (Pairing, PairingRequest) {
        var pairing = makePairing()
        _ = pairing.start()
        let effects = pairing.receivePairRequest(from: phoneID, key: phoneKey, token: token, phoneName: "iPhone de Ana")
        guard case .askForConfirmation(let request) = effects.last else {
            Issue.record("Expected a confirmation, got \(effects)")
            return (pairing, PairingRequest(phoneID: "", key: Data(), name: "", token: Data(), code: ""))
        }
        return (pairing, request)
    }

    private func rejection(_ effects: [PairingEffect]) -> String? {
        for effect in effects {
            if case .reply(.pairRejected(let reason), _) = effect { return reason }
        }
        return nil
    }

    @Test func startingOpensTheRoomWithTheInvitation() throws {
        var pairing = makePairing()
        let effects = pairing.start()
        guard case .waiting(let invite, let link) = pairing.state else {
            Issue.record("Should be waiting")
            return
        }
        #expect(invite.token == token)
        #expect(invite.expires == time.now.addingTimeInterval(Pairing.invitationLifetime))
        #expect(try PairingInvite(link: link) == invite)
        let room = RoomAccess(allowed: [], pairingPass: invite.roomPass, pairingUntil: invite.expires)
        #expect(effects == [.syncRoom(room), .invitationReady(link)])
    }

    @Test func acceptingTrustsThePhoneThenReplies() {
        let (initial, request) = confirming()
        var pairing = initial
        #expect(request.name == "iPhone de Ana")
        #expect(request.code == PairingCode.make(macKey: mac.publicKey, phoneKey: phoneKey, token: token))
        let effects = pairing.answer(allow: true)
        #expect(pairing.state == .paired(name: "iPhone de Ana"))
        #expect(pairing.isTrusted(phoneID))
        #expect(pairing.trusted.first?.pairedAt == time.now)
        // Room first (the iPhone can now enter as paired) and then the reply.
        #expect(effects == [
            .confirmationEnded, .saveTrust(pairing.trusted), .syncRoom(RoomAccess(allowed: [phoneID])),
            .reply(.pairAccepted(macName: "Mac de prueba"), to: phoneID)
        ])
    }

    @Test func rejectingRepliesBeforeClosingTheRoom() {
        var (pairing, _) = confirming()
        let effects = pairing.answer(allow: false)
        #expect(effects == [
            .confirmationEnded, .reply(.pairRejected(reason: "Se rechazó en el Mac."), to: phoneID), .syncRoom(RoomAccess(allowed: []))
        ])
        #expect(pairing.state == .failed("Emparejamiento rechazado. Genera un código nuevo si quieres volver a intentarlo."))
        #expect(!pairing.isTrusted(phoneID))
    }

    @Test func acceptingAnExpiredInvitationRejects() {
        var (pairing, _) = confirming()
        time.now += Pairing.invitationLifetime
        let effects = pairing.answer(allow: true)
        #expect(rejection(effects) == "La invitación ha caducado.")
        #expect(pairing.state == .failed("La invitación caducó."))
    }

    @Test func aWrongTokenIsRejected() {
        var pairing = makePairing()
        _ = pairing.start()
        let effects = pairing.receivePairRequest(from: phoneID, key: phoneKey, token: Data(repeating: 1, count: 16), phoneName: "x")
        #expect(effects == [.reply(.pairRejected(reason: "Código de emparejamiento incorrecto."), to: phoneID)])
        guard case .waiting = pairing.state else {
            Issue.record("A wrong token doesn't close the invitation")
            return
        }
    }

    @Test func anExpiredInvitationFailsAndClosesTheRoom() {
        var pairing = makePairing()
        _ = pairing.start()
        time.now += Pairing.invitationLifetime + 1
        let effects = pairing.receivePairRequest(from: phoneID, key: phoneKey, token: token, phoneName: "x")
        #expect(effects == [.reply(.pairRejected(reason: "La invitación ha caducado."), to: phoneID), .syncRoom(RoomAccess(allowed: []))])
        #expect(pairing.state == .failed("La invitación caducó."))
    }

    @Test func withoutAnInvitationRequestsAreRejected() {
        var pairing = makePairing()
        let effects = pairing.receivePairRequest(from: phoneID, key: phoneKey, token: token, phoneName: "x")
        #expect(rejection(effects) == "El Mac no está esperando un emparejamiento.")
    }

    @Test func aSecondRequestWhileConfirmingIsRejected() throws {
        let (initial, request) = confirming()
        var pairing = initial
        let other = DeviceIdentity().publicKey
        let otherID = DeviceIdentity.deviceID(for: other)
        let effects = pairing.receivePairRequest(from: otherID, key: other, token: token, phoneName: "Intruso")
        #expect(rejection(effects)?.hasPrefix("El Mac ya está confirmando otro emparejamiento.") == true)
        // The same iPhone repeating itself is just told to keep waiting.
        let again = pairing.receivePairRequest(from: phoneID, key: phoneKey, token: token, phoneName: "x")
        #expect(again == [.reply(.pairPending, to: phoneID)])
        #expect(pairing.state == .confirming(try #require(pairing.currentInvite), request))
    }

    @Test func repeatingTheRequestAfterAcceptingConfirmsAgain() {
        var (pairing, _) = confirming()
        _ = pairing.answer(allow: true)
        let effects = pairing.receivePairRequest(from: phoneID, key: phoneKey, token: token, phoneName: "x")
        #expect(effects == [.reply(.pairAccepted(macName: "Mac de prueba"), to: phoneID)])
        // Not once the invitation has expired.
        time.now += Pairing.invitationLifetime
        #expect(rejection(pairing.receivePairRequest(from: phoneID, key: phoneKey, token: token, phoneName: "x")) != nil)
    }

    @Test func theConfirmationTimesOut() {
        let (initial, request) = confirming()
        var pairing = initial
        let effects = pairing.confirmationTimedOut(request)
        #expect(rejection(effects) == "No se confirmó en el Mac a tiempo.")
        // A late timer for a request that's no longer pending does nothing.
        #expect(pairing.confirmationTimedOut(request).isEmpty)
    }

    @Test func aNewInvitationRejectsThePendingRequest() {
        var (pairing, _) = confirming()
        let effects = pairing.start()
        #expect(rejection(effects) == "Se rechazó en el Mac.")
        guard case .waiting = pairing.state else {
            Issue.record("Should be waiting again")
            return
        }
    }

    @Test func cancelling() {
        var pairing = makePairing()
        _ = pairing.start()
        #expect(pairing.cancel() == [.syncRoom(RoomAccess(allowed: []))])
        #expect(pairing.state == .idle)
        var (pending, _) = confirming()
        #expect(rejection(pending.cancel()) == "Se rechazó en el Mac.")
    }

    @Test func modeReopensAfterEveryAttempt() {
        var pairing = makePairing(reopens: true)
        _ = pairing.start()
        _ = pairing.receivePairRequest(from: phoneID, key: phoneKey, token: token, phoneName: "x")
        let effects = pairing.answer(allow: true)
        guard case .invitationReady = effects.last, case .waiting = pairing.state else {
            Issue.record("A new invitation should be ready: \(effects)")
            return
        }
        // The accepted reply still went out with the room that let the iPhone in.
        #expect(effects.contains(.syncRoom(RoomAccess(allowed: [phoneID]))))
    }

    @Test func withoutAnIdentityThereIsNoPairing() {
        var pairing = makePairing()
        pairing.environment.macKey = nil
        #expect(pairing.start().isEmpty)
        #expect(pairing.state == .idle)
    }

    @Test func routingSignals() {
        let trusted = TrustedDevice(publicKey: phoneKey, name: "iPhone", pairedAt: time.now)
        let pairing = makePairing(trusted: [trusted])
        let stranger = "otro"
        #expect(pairing.route(.pairRequest(token: token, phoneName: "x"), from: stranger) == .pairRequest(token: token, phoneName: "x"))
        // A revoked iPhone is only told so when it tries to connect.
        guard case .ignore(.pairRejected?) = pairing.route(.offer(sdp: "v=0"), from: stranger) else {
            Issue.record("An unknown offer should be answered")
            return
        }
        #expect(pairing.route(.bye, from: stranger) == .ignore(reply: nil))
        #expect(pairing.route(.unpair, from: phoneID) == .forget)
        #expect(pairing.route(.offer(sdp: "v=0"), from: phoneID) == .newSession)
        #expect(pairing.route(.answer(sdp: "v=0"), from: phoneID) == .session)
    }

    @Test func revokingAndSeeing() {
        var pairing = makePairing(trusted: [TrustedDevice(publicKey: phoneKey, name: "iPhone de Ana", pairedAt: .distantPast)])
        #expect(pairing.deviceName(phoneID) == "iPhone de Ana")
        #expect(pairing.markSeen(phoneID) == [.saveTrust(pairing.trusted)])
        #expect(pairing.trusted.first?.lastSeen == time.now)
        #expect(pairing.markSeen("nadie").isEmpty)
        #expect(pairing.revoke(phoneID) == [.saveTrust([]), .syncRoom(RoomAccess(allowed: [])), .closeSession(phoneID)])
        #expect(pairing.deviceName(phoneID) == "iPhone")
    }

    @Test func theRoomAdmitsTheLatest64() {
        let devices = (0..<70).map { _ in TrustedDevice(publicKey: DeviceIdentity().publicKey, name: "x", pairedAt: .now) }
        let pairing = makePairing(trusted: devices)
        #expect(pairing.roomAccess.allowed == devices.suffix(64).map(\.id))
        #expect(pairing.roomAccess.pairingPass == nil)
    }
}

private extension Pairing {
    var currentInvite: PairingInvite? {
        switch state {
        case .waiting(let invite, _), .confirming(let invite, _): invite
        default: nil
        }
    }
}

@Suite struct SystemClockTests {
    @Test func tellsTheRealTime() {
        #expect(abs(SystemClock().now.timeIntervalSinceNow) < 1)
    }
}
