import Foundation
@testable import RemoteKit
import Testing

// Every rejection branch of signed envelopes.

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
            let message = SignalMessage.ice(candidate: "c\(index)", sdpMid: "0", sdpMLineIndex: 0)
            let envelope = try SignedEnvelope.seal(message, to: mac.deviceID, from: phone)
            _ = try verifier.open(envelope)
        }
    }

    @Test func everySignalMessageRoundTrips() throws {
        let messages: [SignalMessage] = [
            .pairRequest(token: RandomBytes.make(16), phoneName: "iPhone de José"),
            .pairPending, .pairAccepted(macName: "Mac"), .pairRejected(reason: "no"),
            .offer(sdp: "v=0\r\n"), .answer(sdp: "v=0\r\n"),
            .ice(candidate: "candidate:1 1 udp 1 1.2.3.4 5 typ host", sdpMid: nil, sdpMLineIndex: 0),
            .bye, .unpair
        ]
        let verifier = EnvelopeVerifier(myID: mac.deviceID)
        for message in messages {
            let envelope = try SignedEnvelope.seal(message, to: mac.deviceID, from: phone)
            // Goes through JSON, as on the signaling server.
            let relayed = try JSONDecoder().decode(SignedEnvelope.self, from: JSONEncoder().encode(envelope))
            #expect(try verifier.open(relayed).message == message)
        }
    }

    @Test func everyErrorHasASpanishDescription() {
        let errors: [RemoteError] = [
            .invalidInvite, .inviteExpired, .badSignature, .wrongRecipient, .staleMessage, .replayedMessage,
            .untrustedPeer, .peerOffline, .pairingRejected("x"), .timeout, .notConnected, .remote("y")
        ]
        for error in errors { #expect(!(error.errorDescription ?? "").isEmpty) }
    }
}
