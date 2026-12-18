import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

/// The broadcast extension's caster against the fake server, with a real WebRTC answerer playing
/// the Mac: it relays the caster's signals and signs its replies with the Mac's key.
@MainActor
@Suite(.serialized) struct ScreenCasterTests {
    let mac = DeviceIdentity()
    let caster = DeviceIdentity()

    private struct Relayed: Decodable { let data: SignedEnvelope }

    private func signal(_ message: SignalMessage, from identity: DeviceIdentity) throws -> String {
        let envelope = try SignedEnvelope.seal(message, to: caster.deviceID, from: identity)
        let data = try String(bytes: JSONEncoder().encode(envelope), encoding: .utf8) ?? ""
        return #"{"type":"signal","data":\#(data)}"#
    }

    /// Plays the server's part for the Mac: hands it what the caster signals.
    private func relaySignals(from server: FakeSignalingServer, to theMac: PeerLink) -> Task<Void, any Error> {
        let verifier = EnvelopeVerifier(myID: mac.deviceID)
        var relayed = 0
        return Task {
            while !Task.isCancelled {
                let signals = server.received.filter { $0.contains(#""type":"signal""#) }
                for text in signals.dropFirst(relayed) {
                    relayed += 1
                    let envelope = try JSONDecoder().decode(Relayed.self, from: Data(text.utf8)).data
                    try await theMac.handle(verifier.open(envelope).message)
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    @Test func itGoesLiveSendsTheScreenAndTheMacCanStopIt() async throws {
        let server = try FakeSignalingServer()
        defer { server.stop() }
        let screenCaster = ScreenCaster(server: try await server.url(), macKey: mac.publicKey, identity: caster)
        var states: [ScreenCaster.State] = []
        screenCaster.onState = { states.append($0) }
        // Frames before the Mac is there go nowhere.
        if let frame = ScreenFrameSink.solidFrame(width: 390, height: 844, luma: 100) {
            screenCaster.push(frame, timestampNs: 0, rotation: 0)
        }
        screenCaster.start()
        try await waitUntil(timeout: .seconds(10)) { server.connectionCount == 1 }

        let theMac = PeerLink(role: .answerer, media: .phoneScreen)
        theMac.onSignal = { message in
            if let text = try? signal(message, from: mac) { server.send(text) }
        }
        // Someone else's presence, then the Mac's.
        server.send(#"{"type":"presence","peer":"otro","online":true}"#)
        server.send(#"{"type":"presence","peer":"\#(mac.deviceID)","online":true}"#)
        let relay = relaySignals(from: server, to: theMac)
        defer { relay.cancel() }
        try await waitUntil(timeout: .seconds(15)) { screenCaster.state == .live }
        #expect(states == [.live])

        let frames = FrameCounter()
        let track = try #require(theMac.remoteVideoTrack)
        track.add(frames)
        defer { track.remove(frames) }
        let pusher = Task {
            var index: Int64 = 0
            while !Task.isCancelled {
                if let frame = ScreenFrameSink.solidFrame(width: 390, height: 844, luma: UInt8(index % 200 + 20)) {
                    screenCaster.push(frame, timestampNs: index * 16_666_667, rotation: 90)
                }
                index += 1
                try? await Task.sleep(for: .milliseconds(17))
            }
        }
        defer { pusher.cancel() }
        try await waitUntil(timeout: .seconds(10)) { frames.count >= 5 }

        // A «bye» signed by someone else is ignored; the Mac's ends it.
        server.send(try signal(.bye, from: DeviceIdentity()))
        server.send(try signal(.bye, from: mac))
        try await waitUntil(timeout: .seconds(5)) { screenCaster.state == .stoppedByMac }
        #expect(states == [.live, .stoppedByMac])
        theMac.close()
    }

    @Test func theLogSaysWhatTheIPhoneSends() {
        var before = VideoStats.Outbound()
        before.framesEncoded = 100
        before.qpSum = 2000
        var now = before
        now.framesEncoded = 400
        now.qpSum = 2000 + 300 * 19
        now.framesPerSecond = 59.8
        now.width = 592
        now.height = 1280
        now.targetBitrate = 8_000_000
        now.qualityLimitation = "none"
        let line = ScreenCaster.summary(now, since: before, input: 74.6)
        #expect(line.contains("iOS 75 fps in, 60 fps encoded, 592x1280, QP 19.0, target 8000 kbps, limited by none"))
    }

    @Test func aBroadcastTheMacDoesNotKnowIsRefused() async throws {
        let server = try FakeSignalingServer()
        defer { server.stop() }
        let screenCaster = ScreenCaster(server: try await server.url(), macKey: mac.publicKey, identity: caster)
        screenCaster.start()
        try await waitUntil(timeout: .seconds(10)) { server.connectionCount == 1 }
        server.send(#"{"type":"error","code":"rate-limited"}"#)
        server.send(#"{"type":"error","code":"not-paired"}"#)
        try await waitUntil(timeout: .seconds(5)) { screenCaster.state == .refused }
    }

    @Test func stoppingFromTheIPhoneSaysByeToTheMac() async throws {
        let server = try FakeSignalingServer()
        defer { server.stop() }
        let screenCaster = ScreenCaster(server: try await server.url(), macKey: mac.publicKey, identity: caster)
        screenCaster.start()
        try await waitUntil(timeout: .seconds(10)) { server.connectionCount == 1 }
        server.send(#"{"type":"presence","peer":"\#(mac.deviceID)","online":true}"#)
        try await waitUntil(timeout: .seconds(10)) { server.received.contains { $0.contains(#""type":"signal""#) } }
        let before = server.received.count(where: { $0.contains(#""type":"signal""#) })
        screenCaster.stop()
        try await waitUntil(timeout: .seconds(5)) {
            server.received.count(where: { $0.contains(#""type":"signal""#) }) > before
        }
        #expect(screenCaster.state == .connecting)
    }

    @Test func credentialsCarryTheBroadcastsIdentity() throws {
        let identity = DeviceIdentity()
        let server = try #require(URL(string: "https://example.com"))
        let credentials = CasterCredentials(
            privateKey: identity.privateKey.rawRepresentation, server: server, macKey: mac.publicKey
        )
        #expect(try credentials.identity().publicKey == identity.publicKey)
        #expect(throws: (any Error).self) {
            try CasterCredentials(privateKey: Data([1, 2]), server: server, macKey: mac.publicKey).identity()
        }
        // Tests aren't signed with a team, so there's no shared group.
        #expect(CasterKeychain.accessGroup == nil)
        let group = "TEST.\(UUID().uuidString)"
        if (try? CasterKeychain.save(credentials, accessGroup: group)) != nil {
            #expect(CasterKeychain.load(accessGroup: group) == credentials)
            try CasterKeychain.save(credentials, accessGroup: group)
        }
        CasterKeychain.delete(accessGroup: group)
        #expect(CasterKeychain.load(accessGroup: group) == nil)
    }
}
