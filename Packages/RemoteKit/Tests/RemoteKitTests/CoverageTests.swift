import CryptoKit
import Foundation
import Testing
@testable import RemoteKit

// Casos que completan RemoteKitTests.swift: cada rama de validación y el cliente de control.

@Suite struct IdentityEdgeTests {
    @Test func signaturesVerifyOnlyWithTheRightKeyAndData() throws {
        let identity = DeviceIdentity()
        let data = Data("hola".utf8)
        let signature = try identity.sign(data)
        #expect(DeviceIdentity.isValidSignature(signature, of: data, publicKey: identity.publicKey))
        #expect(!DeviceIdentity.isValidSignature(signature, of: Data("hola!".utf8), publicKey: identity.publicKey))
        #expect(!DeviceIdentity.isValidSignature(signature, of: data, publicKey: DeviceIdentity().publicKey))
        #expect(!DeviceIdentity.isValidSignature(signature, of: data, publicKey: Data([1, 2, 3])))
    }

    @Test func rejectsMalformedPrivateKeys() {
        #expect(throws: (any Error).self) { try DeviceIdentity(rawRepresentation: Data([1, 2, 3])) }
    }

    @Test func deviceIDMatchesSHA256Prefix() {
        let key = Data(repeating: 7, count: 32)
        let expected = SHA256.hash(data: key).prefix(16).map { String(format: "%02x", $0) }.joined()
        #expect(DeviceIdentity.deviceID(for: key) == expected)
        #expect(expected.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil)
    }

    @Test func randomBytesHaveTheRequestedLengthAndVary() {
        #expect(RandomBytes.make(0).isEmpty)
        #expect(RandomBytes.make(16).count == 16)
        #expect(RandomBytes.make(16) != RandomBytes.make(16))
    }
}

@Suite struct Base64URLTests {
    @Test func roundTripsEveryLength() {
        for length in 0...40 {
            let data = RandomBytes.make(length)
            let text = data.base64URLEncodedString()
            #expect(!text.contains("+") && !text.contains("/") && !text.contains("="))
            #expect(Data(base64URLEncoded: text) == data)
        }
    }

    @Test func rejectsGarbage() {
        #expect(Data(base64URLEncoded: "@@@") == nil)
    }
}

@Suite struct InviteValidationTests {
    let mac = DeviceIdentity()

    private func link(_ json: [String: Any]) throws -> URL {
        let data = try JSONSerialization.data(withJSONObject: json)
        return URL(string: "macremote://pair?d=\(data.base64URLEncodedString())")!
    }

    private func validJSON() -> [String: Any] {
        [
            "v": 1, "s": "https://signal.example.com", "k": mac.publicKey.base64EncodedString(),
            "n": "Mac", "t": RandomBytes.make(16).base64EncodedString(), "e": 2_000_000_000,
        ]
    }

    @Test func acceptsAWellFormedInvite() throws {
        let invite = try PairingInvite(link: link(validJSON()))
        #expect(invite.macID == mac.deviceID)
        #expect(invite.server.absoluteString == "https://signal.example.com")
    }

    @Test(arguments: [
        ("v", 2 as Any),                                               // versión desconocida
        ("k", Data(repeating: 1, count: 31).base64EncodedString()),    // clave corta
        ("t", RandomBytes.make(8).base64EncodedString()),              // token corto
        ("s", "file:///etc/passwd"),                                   // servidor que no es web
        ("e", "mañana"),                                               // fecha ilegible
    ])
    func rejectsInvalidFields(field: String, value: Any) throws {
        var json = validJSON()
        json[field] = value
        let url = try link(json)
        #expect(throws: RemoteError.invalidInvite) { try PairingInvite(link: url) }
    }

    @Test func rejectsMissingFields() throws {
        for field in ["v", "s", "k", "n", "t", "e"] {
            var json = validJSON()
            json[field] = nil
            let url = try link(json)
            #expect(throws: RemoteError.invalidInvite) { try PairingInvite(link: url) }
        }
    }

    @Test func rejectsWrongSchemeHostOrPayload() {
        let payload = (try? JSONSerialization.data(withJSONObject: validJSON()).base64URLEncodedString()) ?? ""
        for text in [
            "otro://pair?d=\(payload)", "macremote://otra?d=\(payload)", "macremote://pair",
            "macremote://pair?x=\(payload)", "macremote://pair?d=bm8gZXMganNvbg", "", "   ",
        ] {
            #expect(throws: RemoteError.invalidInvite) { try PairingInvite(linkString: text) }
        }
    }

    @Test func toleratesSurroundingWhitespaceWhenPasted() throws {
        let invite = PairingInvite(
            server: URL(string: "https://x.example")!, macKey: mac.publicKey, macName: "Mac",
            token: RandomBytes.make(16), expires: .now.addingTimeInterval(60)
        )
        let text = "  \n\(try invite.link().absoluteString)\n "
        #expect(try PairingInvite(linkString: text).macKey == mac.publicKey)
    }

    @Test func expiryBoundary() {
        let expires = Date(timeIntervalSince1970: 1_000)
        let invite = PairingInvite(server: URL(string: "https://x")!, macKey: mac.publicKey, macName: "Mac",
                                   token: RandomBytes.make(16), expires: expires)
        #expect(!invite.isExpired(now: expires.addingTimeInterval(-1)))
        #expect(invite.isExpired(now: expires))
    }

    @Test func keepsUnicodeNames() throws {
        let invite = PairingInvite(server: URL(string: "https://x")!, macKey: mac.publicKey, macName: "MacBook de José 🍎",
                                   token: RandomBytes.make(16), expires: .now.addingTimeInterval(60))
        #expect(try PairingInvite(link: invite.link()).macName == "MacBook de José 🍎")
    }
}

@Suite struct EnvelopeEdgeTests {
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()

    @Test func clockSkewWindowIsSymmetric() throws {
        let now = Date()
        let verifier = EnvelopeVerifier(myID: mac.deviceID)
        for offset in [-110.0, 110.0] {
            let envelope = try SignedEnvelope.seal(.bye, to: mac.deviceID, from: phone, now: now.addingTimeInterval(offset))
            #expect(throws: Never.self) { try verifier.open(envelope, now: now) }
        }
        for offset in [-130.0, 130.0] {
            let envelope = try SignedEnvelope.seal(.bye, to: mac.deviceID, from: phone, now: now.addingTimeInterval(offset))
            #expect(throws: RemoteError.staleMessage) { try verifier.open(envelope, now: now) }
        }
    }

    @Test func rejectsBodyThatIsNotJSON() throws {
        let data = Data("no es json".utf8)
        let envelope = SignedEnvelope(body: data, signature: try phone.sign(data), key: phone.publicKey)
        #expect(throws: (any Error).self) { try EnvelopeVerifier(myID: mac.deviceID).open(envelope) }
    }

    @Test func rejectsGarbageKeyAndSignature() throws {
        var envelope = try SignedEnvelope.seal(.bye, to: mac.deviceID, from: phone)
        envelope.key = Data([1, 2, 3])
        #expect(throws: RemoteError.badSignature) { try EnvelopeVerifier(myID: mac.deviceID).open(envelope) }
        envelope = try SignedEnvelope.seal(.bye, to: mac.deviceID, from: phone)
        envelope.signature = Data(repeating: 0, count: 64)
        #expect(throws: RemoteError.badSignature) { try EnvelopeVerifier(myID: mac.deviceID).open(envelope) }
    }

    @Test func distinctMessagesWithFreshNoncesAllOpen() throws {
        let verifier = EnvelopeVerifier(myID: mac.deviceID)
        for index in 0..<50 {
            let envelope = try SignedEnvelope.seal(.ice(candidate: "c\(index)", sdpMid: "0", sdpMLineIndex: 0), to: mac.deviceID, from: phone)
            _ = try verifier.open(envelope)
        }
    }

    @Test func everySignalMessageRoundTrips() throws {
        let messages: [SignalMessage] = [
            .pairRequest(token: RandomBytes.make(16), phoneName: "iPhone de José"),
            .pairPending, .pairAccepted(macName: "Mac"), .pairRejected(reason: "no"),
            .offer(sdp: "v=0\r\n"), .answer(sdp: "v=0\r\n"),
            .ice(candidate: "candidate:1 1 udp 1 1.2.3.4 5 typ host", sdpMid: nil, sdpMLineIndex: 0),
            .bye, .unpair,
        ]
        let verifier = EnvelopeVerifier(myID: mac.deviceID)
        for message in messages {
            let envelope = try SignedEnvelope.seal(message, to: mac.deviceID, from: phone)
            // Pasa por JSON como en el servidor de enlace.
            let relayed = try JSONDecoder().decode(SignedEnvelope.self, from: JSONEncoder().encode(envelope))
            #expect(try verifier.open(relayed).message == message)
        }
    }

    @Test func everyErrorHasASpanishDescription() {
        let errors: [RemoteError] = [
            .invalidInvite, .inviteExpired, .badSignature, .wrongRecipient, .staleMessage, .replayedMessage,
            .untrustedPeer, .peerOffline, .pairingRejected("x"), .timeout, .notConnected, .remote("y"),
        ]
        for error in errors { #expect(!(error.errorDescription ?? "").isEmpty) }
    }
}

@Suite struct SignalingAuthTests {
    @Test func signsTheExactStringTheServerChecks() throws {
        let identity = DeviceIdentity()
        let now = Date(timeIntervalSince1970: 1_800_000_000.123)
        let items = try SignalingAuth.queryItems(room: "a".padding(toLength: 32, withPad: "a", startingAt: 0), role: "phone", identity: identity, now: now)
        let value = { (name: String) in items.first { $0.name == name }?.value ?? "" }

        #expect(value("id") == identity.deviceID)
        #expect(value("ts") == "1800000000123")
        #expect(Data(base64URLEncoded: value("key")) == identity.publicKey)
        let signed = Data("macremote-ws1|\(value("room"))|\(identity.deviceID)|phone|1800000000123".utf8)
        let signature = try #require(Data(base64URLEncoded: value("sig")))
        #expect(signature.count == 64)
        #expect(DeviceIdentity.isValidSignature(signature, of: signed, publicKey: identity.publicKey))
    }
}

@Suite struct ControlProtocolCoverageTests {
    static let status = MacStatus(
        hostName: "Mac", model: "Mac15,6", osVersion: "27.0", uptime: 99,
        battery: .init(level: 50, isCharging: false, onACPower: true, minutesRemaining: nil),
        cpuUsage: 0.5, memoryUsed: 8, memoryTotal: 16, diskFree: 1, diskTotal: 2,
        localAddresses: [], keepAwake: true, sampledAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    @Test func everyRequestResponseAndEventRoundTrips() throws {
        let requests: [ControlRequest] = [
            .status, .listActions, .runAction(id: "x"), .lockScreen, .sleepDisplay,
            .setKeepAwake(true), .setKeepAwake(false), .setLidClosedMode(true), .setLidClosedMode(false), .restart,
        ]
        var full = Self.status
        full.fileVault = true
        full.lidClosed = .on
        let responses: [ControlResponse] = [
            .status(Self.status), .status(full), .actions([QuickAction(id: "a", title: "A", symbol: "cpu", confirm: true)]),
            .actionResult(ActionResult(actionID: "a", exitCode: 3, output: "ñ\n", truncated: true, duration: 1)),
            .ok, .failure("mal"),
        ]
        for (index, request) in requests.enumerated() {
            let frame = ControlFrame.request(id: index, request)
            #expect(try ControlFrame(data: frame.encoded()) == frame)
        }
        for (index, response) in responses.enumerated() {
            let frame = ControlFrame.response(id: index, response)
            #expect(try ControlFrame(data: frame.encoded()) == frame)
        }
        let event = ControlFrame.event(.statusChanged(Self.status))
        #expect(try ControlFrame(data: event.encoded()) == event)
    }

    @Test func rejectsUnknownFrames() {
        for text in ["{}", "[]", "nada", #"{"request":{"id":1,"_1":{"formatDisk":{}}}}"#] {
            #expect(throws: (any Error).self) { try ControlFrame(data: Data(text.utf8)) }
        }
    }

    @Test func actionResultSuccessIsExitCodeZero() {
        #expect(ActionResult(actionID: "a", exitCode: 0, output: "", truncated: false, duration: 0).succeeded)
        #expect(!ActionResult(actionID: "a", exitCode: 1, output: "", truncated: false, duration: 0).succeeded)
        #expect(!ActionResult(actionID: "a", exitCode: -1, output: "", truncated: false, duration: 0).succeeded)
    }
}

/// Un "Mac" de mentira que responde a lo que le llega por el canal.
@MainActor
private final class FakeChannel {
    var sent: [ControlFrame] = []
    var failSends = false
    weak var client: ControlClient?

    func send(_ data: Data) throws {
        if failSends { throw RemoteError.notConnected }
        sent.append(try ControlFrame(data: data))
    }

    func respond(to index: Int, with response: ControlResponse) throws {
        guard case .request(let id, _) = sent[index] else { return }
        client?.receive(try ControlFrame.response(id: id, response).encoded())
    }
}

@MainActor
@Suite struct ControlClientTests {
    private func make() -> (ControlClient, FakeChannel) {
        let channel = FakeChannel()
        let client = ControlClient { data in try channel.send(data) }
        channel.client = client
        return (client, channel)
    }

    @Test func matchesResponsesByIDEvenOutOfOrder() async throws {
        let (client, channel) = make()
        async let first = client.request(.status)
        async let second = client.request(.listActions)
        try await waitUntil { channel.sent.count == 2 }
        // Respondemos primero a la segunda.
        let requests = channel.sent.map { frame -> ControlRequest? in
            if case .request(_, let request) = frame { return request } else { return nil }
        }
        let actionsIndex = requests.firstIndex(of: .listActions)!
        let statusIndex = requests.firstIndex(of: .status)!
        try channel.respond(to: actionsIndex, with: .actions([]))
        try channel.respond(to: statusIndex, with: .ok)
        #expect(try await first == .ok)
        #expect(try await second == .actions([]))
    }

    @Test func remoteFailureBecomesAnError() async throws {
        let (client, channel) = make()
        let response = Task { try await client.request(.lockScreen) }
        try await waitUntil { channel.sent.count == 1 }
        try channel.respond(to: 0, with: .failure("No hay permiso"))
        await #expect(throws: RemoteError.remote("No hay permiso")) { try await response.value }
    }

    @Test func timesOutWhenTheMacNeverAnswers() async throws {
        let (client, _) = make()
        await #expect(throws: RemoteError.timeout) { try await client.request(.status, timeout: .milliseconds(100)) }
    }

    @Test func lateResponseAfterTimeoutIsIgnored() async throws {
        let (client, channel) = make()
        await #expect(throws: RemoteError.timeout) { try await client.request(.status, timeout: .milliseconds(50)) }
        try channel.respond(to: 0, with: .ok) // no debe reventar
        async let again = client.request(.status)
        try await waitUntil { channel.sent.count == 2 }
        try channel.respond(to: 1, with: .ok)
        #expect(try await again == .ok)
    }

    @Test func sendFailureFailsTheRequestAtOnce() async throws {
        let (client, channel) = make()
        channel.failSends = true
        await #expect(throws: RemoteError.notConnected) { try await client.request(.status) }
    }

    @Test func cancelAllFailsEveryPendingRequest() async throws {
        let (client, channel) = make()
        let first = Task { try await client.request(.status) }
        let second = Task { try await client.request(.restart) }
        try await waitUntil { channel.sent.count == 2 }
        client.cancelAll()
        await #expect(throws: RemoteError.notConnected) { try await first.value }
        await #expect(throws: RemoteError.notConnected) { try await second.value }
    }

    @Test func deliversEventsAndIgnoresJunk() async throws {
        let (client, _) = make()
        var received: [ControlEvent] = []
        client.onEvent = { received.append($0) }
        client.receive(Data("basura".utf8))
        client.receive(try ControlFrame.response(id: 999, .ok).encoded()) // id desconocido
        client.receive(try ControlFrame.request(id: 1, .restart).encoded()) // el iPhone no atiende peticiones
        client.receive(try ControlFrame.event(.statusChanged(ControlProtocolCoverageTests.status)).encoded())
        #expect(received == [.statusChanged(ControlProtocolCoverageTests.status)])
    }

    @Test func requestIDsAreUnique() async throws {
        let (client, channel) = make()
        for round in 1...5 {
            async let response = client.request(.status)
            try await waitUntil { channel.sent.count == round }
            try channel.respond(to: channel.sent.count - 1, with: .ok)
            _ = try await response
        }
        let ids = channel.sent.compactMap { frame -> Int? in
            if case .request(let id, _) = frame { return id } else { return nil }
        }
        #expect(Set(ids).count == ids.count)
    }
}

@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now > deadline { throw RemoteError.timeout }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Suite struct PairingCodeTests {
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()
    let token = RandomBytes.make(16)

    @Test func isSixDigitsAndTheSameOnBothSides() {
        let onMac = PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: token)
        let onPhone = PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: token)
        #expect(onMac == onPhone)
        #expect(onMac.range(of: #"^\d{3} \d{3}$"#, options: .regularExpression) != nil, "\(onMac)")
    }

    @Test func anotherPhoneWithTheSameLinkGetsAnotherCode() {
        let mine = PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: token)
        // Con 100 intrusos, como mucho una coincidencia por azar (1 entre un millón cada uno).
        let intruders = (0..<100).map { _ in
            PairingCode.make(macKey: mac.publicKey, phoneKey: DeviceIdentity().publicKey, token: token)
        }
        #expect(intruders.filter { $0 == mine }.count <= 1)
        #expect(Set(intruders).count > 95)
        #expect(PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: RandomBytes.make(16)) != mine)
    }

    @Test func roomPassDependsOnTheTokenButDoesNotRevealIt() {
        let invite = PairingInvite(server: URL(string: "https://x.dev")!, macKey: mac.publicKey, macName: "Mac", token: token, expires: .now)
        var other = invite
        other.token = RandomBytes.make(16)
        #expect(invite.roomPass.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
        #expect(invite.roomPass != other.roomPass)
        #expect(!invite.roomPass.contains(token.map { String(format: "%02x", $0) }.joined()))
        #expect(invite.roomPass == PairingInvite(server: invite.server, macKey: mac.publicKey, macName: "Otro", token: token, expires: .distantFuture).roomPass)
    }
}

@Suite struct StatusCompatibilityTests {
    @Test func aStatusFromAnOlderAgentStillDecodes() throws {
        // Sin fileVault ni lidClosed, como lo mandaba la versión anterior del agente.
        let json = #"{"hostName":"Mac","model":"Mac15,6","osVersion":"27","uptime":1,"cpuUsage":0.1,"memoryUsed":1,"memoryTotal":2,"diskFree":1,"diskTotal":2,"localAddresses":[],"keepAwake":false,"sampledAt":0}"#
        let status = try ControlCoding.decoder.decode(MacStatus.self, from: Data(json.utf8))
        #expect(status.fileVault == nil && status.lidClosed == nil)
    }

    @Test(arguments: [
        (nil, false), (MacStatus.Battery(level: 15, isCharging: false, onACPower: true, minutesRemaining: nil), false),
        (MacStatus.Battery(level: 21, isCharging: false, onACPower: false, minutesRemaining: 90), false),
        (MacStatus.Battery(level: 20, isCharging: false, onACPower: false, minutesRemaining: 60), true),
        (MacStatus.Battery(level: 3, isCharging: false, onACPower: false, minutesRemaining: 5), true),
    ] as [(MacStatus.Battery?, Bool)])
    func lidClosedTurnsOffOnLowBatteryWithoutCharger(battery: MacStatus.Battery?, turnsOff: Bool) {
        #expect(LidClosedPolicy.shouldTurnOff(battery: battery) == turnsOff)
    }
}
