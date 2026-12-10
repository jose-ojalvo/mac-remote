import Foundation
import Testing
@testable import RemoteKit

@Suite struct IdentityTests {
    @Test func deviceIDIsStableAndDerivedFromKey() throws {
        let identity = DeviceIdentity()
        let restored = try DeviceIdentity(rawRepresentation: identity.privateKey.rawRepresentation)
        #expect(identity.deviceID == restored.deviceID)
        #expect(identity.deviceID.count == 32)
        #expect(identity.deviceID != DeviceIdentity().deviceID)
    }
}

@Suite struct InviteTests {
    @Test func roundTripsThroughLink() throws {
        let mac = DeviceIdentity()
        let invite = PairingInvite(
            server: URL(string: "https://signal.example.com")!, macKey: mac.publicKey,
            macName: "MacBook de José", token: RandomBytes.make(16),
            expires: Date(timeIntervalSince1970: 2_000_000_000)
        )
        let decoded = try PairingInvite(link: try invite.link())
        #expect(decoded == invite)
        #expect(decoded.macID == mac.deviceID)
    }

    @Test func rejectsForeignLinks() {
        #expect(throws: RemoteError.invalidInvite) { try PairingInvite(linkString: "https://example.com") }
        #expect(throws: RemoteError.invalidInvite) { try PairingInvite(linkString: "macremote://pair?d=@@@") }
    }

    @Test func expires() {
        let invite = PairingInvite(
            server: URL(string: "https://x")!, macKey: DeviceIdentity().publicKey, macName: "Mac",
            token: RandomBytes.make(16), expires: .now.addingTimeInterval(-1)
        )
        #expect(invite.isExpired())
    }
}

@Suite struct EnvelopeTests {
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()

    @Test func validEnvelopeOpens() throws {
        let envelope = try SignedEnvelope.seal(.offer(sdp: "v=0"), to: mac.deviceID, from: phone)
        let body = try EnvelopeVerifier(myID: mac.deviceID).open(envelope)
        #expect(body.from == phone.deviceID)
        #expect(body.message == .offer(sdp: "v=0"))
    }

    @Test func tamperedBodyIsRejected() throws {
        var envelope = try SignedEnvelope.seal(.offer(sdp: "v=0"), to: mac.deviceID, from: phone)
        envelope.body = try SignedEnvelope.encoder.encode(
            SignalBody(from: phone.deviceID, to: mac.deviceID, timestamp: .now, nonce: Data([1]), message: .offer(sdp: "evil"))
        )
        #expect(throws: RemoteError.badSignature) { try EnvelopeVerifier(myID: mac.deviceID).open(envelope) }
    }

    @Test func keySwapIsRejected() throws {
        // Un atacante firma con su clave pero se hace pasar por el iPhone.
        let attacker = DeviceIdentity()
        let body = SignalBody(from: phone.deviceID, to: mac.deviceID, timestamp: .now, nonce: Data([2]), message: .bye)
        let data = try SignedEnvelope.encoder.encode(body)
        let envelope = SignedEnvelope(body: data, signature: try attacker.sign(data), key: attacker.publicKey)
        #expect(throws: RemoteError.badSignature) { try EnvelopeVerifier(myID: mac.deviceID).open(envelope) }
    }

    @Test func wrongRecipientStaleAndReplayAreRejected() throws {
        let verifier = EnvelopeVerifier(myID: mac.deviceID)

        let other = try SignedEnvelope.seal(.bye, to: DeviceIdentity().deviceID, from: phone)
        #expect(throws: RemoteError.wrongRecipient) { try verifier.open(other) }

        let old = try SignedEnvelope.seal(.bye, to: mac.deviceID, from: phone, now: .now.addingTimeInterval(-600))
        #expect(throws: RemoteError.staleMessage) { try verifier.open(old) }

        let fresh = try SignedEnvelope.seal(.bye, to: mac.deviceID, from: phone)
        _ = try verifier.open(fresh)
        #expect(throws: RemoteError.replayedMessage) { try verifier.open(fresh) }
    }
}

@Suite struct ControlProtocolTests {
    @Test func framesRoundTrip() throws {
        let frames: [ControlFrame] = [
            .request(id: 1, .runAction(id: "disk")),
            .request(id: 2, .setKeepAwake(true)),
            .response(id: 1, .actionResult(.init(actionID: "disk", exitCode: 0, output: "ok", truncated: false, duration: 0.2))),
            .response(id: 3, .failure("nope")),
            .event(.statusChanged(.init(
                hostName: "mac", model: "Mac15,6", osVersion: "27.0", uptime: 10, battery: nil, cpuUsage: 0.3,
                memoryUsed: 1, memoryTotal: 2, diskFree: 3, diskTotal: 4, localAddresses: ["192.168.1.2"],
                keepAwake: false, sampledAt: Date(timeIntervalSince1970: 1_700_000_000)
            ))),
        ]
        for frame in frames {
            #expect(try ControlFrame(data: frame.encoded()) == frame)
        }
    }
}
