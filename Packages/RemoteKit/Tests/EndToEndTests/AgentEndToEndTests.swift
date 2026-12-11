import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

/// The real Mac agent (test mode) + the local signaling server + a test iPhone that uses
/// the same code as the app. scripts/test-all.sh starts all of it.
@MainActor
@Suite(.serialized, .enabled(if: E2E.isConfigured, "Requires scripts/test-all.sh"))
struct AgentEndToEndTests {

    // MARK: Helpers

    func pairedPhone(name: String = "iPhone de pruebas", connect: Bool = true) async throws -> TestPhone {
        let phone = TestPhone(name: name)
        let invite = try await E2E.nextInvite(after: nil)
        let outcome = try await phone.pair(with: invite)
        #expect(outcome == .accepted(invite.macName))
        if connect { #expect(try await phone.connect()) }
        return phone
    }

    func run(_ phone: TestPhone, _ id: String, timeout: Duration = .seconds(90)) async throws -> ActionResult {
        guard case .actionResult(let result) = try await phone.request(.runAction(id: id), timeout: timeout) else {
            throw RemoteError.remote("Respuesta inesperada")
        }
        return result
    }

    func action(_ id: String, _ command: String, timeout: Double? = nil, confirm: Bool = false) -> [String: Any] {
        var action: [String: Any] = ["id": id, "title": id, "symbol": "terminal", "command": command, "confirm": confirm]
        if let timeout { action["timeout"] = timeout }
        return action
    }

    // MARK: Pairing

    @Test func pairingWithTheQRWorksAndIsRemembered() async throws {
        let phone = TestPhone(name: "iPhone 16 de José")
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        #expect(E2E.trustedIDs().contains(phone.identity.deviceID))
        // The Mac showed the same code the iPhone shows.
        #expect(phone.codeShownOnMac == phone.code(for: invite))
        phone.leave()
    }

    @Test func rejectingOnTheMacRejectsAndBurnsTheLink() async throws {
        let phone = TestPhone(name: "Intruso")
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite, decision: .deny) == .rejected("Se rechazó en el Mac."))
        #expect(!E2E.trustedIDs().contains(phone.identity.deviceID))
        // That link can't even get into the room anymore.
        let retry = TestPhone()
        #expect(try await retry.pair(with: invite) == .refusedByServer)
        phone.leave()
        retry.leave()
    }

    @Test func nobodyAnsweringOnTheMacRejects() async throws {
        let phone = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite, decision: nil) == .rejected("No se confirmó en el Mac a tiempo."))
        #expect(!E2E.trustedIDs().contains(phone.identity.deviceID))
        phone.leave()
    }

    @Test func aSecondPhoneWhileTheMacIsConfirmingIsTurnedAway() async throws {
        let invite = try await E2E.nextInvite(after: nil)
        let first = TestPhone(name: "Primero")
        let pending = Task { try await first.pair(with: invite, decision: nil) }
        try await waitUntil(timeout: .seconds(10)) { E2E.pairingRequest()?["phone"] == first.identity.deviceID }

        let second = TestPhone(name: "Segundo")
        guard case .rejected(let reason) = try await second.pair(with: invite, decision: nil) else {
            Issue.record("The second one wasn't rejected")
            return
        }
        #expect(reason.contains("otro emparejamiento"))
        // The request shown on the Mac is still the first one's.
        #expect(E2E.pairingRequest()?["phone"] == first.identity.deviceID)
        try E2E.decide(true)
        #expect(try await pending.value == .accepted(invite.macName))
        #expect(!E2E.trustedIDs().contains(second.identity.deviceID))
        first.leave()
        second.leave()
    }

    @Test func aPhoneWithItsClockTenMinutesOffStillPairsAndConnects() async throws {
        let phone = TestPhone(clockSkew: 600)
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        #expect(abs((phone.clockOffset ?? 0) + 600) < 5)
        #expect(try await phone.connect())
        guard case .status = try await phone.request(.status) else { Issue.record("No status"); return }
        phone.leave()
    }

    @Test func aWrongTokenIsRejected() async throws {
        let phone = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        let outcome = try await phone.pair(with: invite, token: RandomBytes.make(16))
        #expect(outcome == .rejected("Código de emparejamiento incorrecto."))
        #expect(!E2E.trustedIDs().contains(phone.identity.deviceID))
        phone.leave()
    }

    @Test func aUsedInviteCannotBeUsedAgain() async throws {
        let first = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await first.pair(with: invite) == .accepted(invite.macName))
        // The invite closes once used: the server no longer lets anyone in with it.
        let second = TestPhone()
        #expect(try await second.pair(with: invite) == .refusedByServer)
        #expect(!E2E.trustedIDs().contains(second.identity.deviceID))
        first.leave()
        second.leave()
    }

    @Test func aStrangerWhoKnowsTheMacCannotEvenEnterItsRoom() async throws {
        let stranger = TestPhone()
        stranger.know(try await E2E.nextInvite(after: nil))
        try await stranger.joinRoom(server: try #require(E2E.server))
        #expect(stranger.notPaired)
    }

    @Test func anUnpairedPhoneWithTheLinkCannotOpenASession() async throws {
        // It joins the room with the QR password but hasn't paired: the Mac won't negotiate.
        let stranger = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        stranger.know(invite)
        try await stranger.joinRoom(server: try #require(E2E.server), pass: invite.roomPass)
        #expect(!stranger.notPaired)
        #expect(try await stranger.connect(timeout: .seconds(4)) == false)
        #expect(!stranger.signalsFromMac.contains { if case .answer = $0 { true } else { false } })
        #expect(stranger.signalsFromMac.contains { if case .pairRejected = $0 { true } else { false } })
        stranger.leave()
    }

    @Test func repeatingTheSamePairingIsAccepted() async throws {
        // The Mac's reply got lost and the iPhone sends the same token again.
        let phone = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        // Another iPhone with that link still can't.
        let other = TestPhone()
        #expect(try await other.pair(with: invite) == .refusedByServer)
        phone.leave()
        other.leave()
    }

    @Test func unpairRemovesTheTrust() async throws {
        let phone = try await pairedPhone()
        try phone.sendSignal(.unpair)
        try await waitUntil(timeout: .seconds(5)) { !E2E.trustedIDs().contains(phone.identity.deviceID) }
        // The server kicks it out of the room and the open session drops.
        try await waitUntil(timeout: .seconds(5)) { phone.notPaired }
        try await waitUntil(timeout: .seconds(20)) { phone.linkState != .connected }
        phone.leave()
        try await phone.joinRoom(server: try #require(E2E.server))
        #expect(phone.notPaired)
    }
}

func pgrep(_ pattern: String) -> [pid_t] {
    let output = shell("/usr/bin/pgrep", ["-f", pattern])
    return output.split(separator: "\n").compactMap { pid_t($0) }
}

func pmsetAssertions() -> String {
    shell("/usr/bin/pmset", ["-g", "assertions"])
}

func shell(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    try? process.run()
    process.waitUntilExit()
    return String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
}
