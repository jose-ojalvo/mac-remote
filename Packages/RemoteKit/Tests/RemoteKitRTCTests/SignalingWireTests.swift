import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

// The signaling client's wire format and rules, without a server.

@Suite struct SignalingWireTests {
    private func json(_ text: String?) throws -> [String: Any] {
        let data = try #require(text.map { Data($0.utf8) })
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func theRoomCarriesTheAllowedPhonesAndThePairingTimeLeft() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let open = SignalingClient.RoomConfig(allowed: ["a", "b"], pairingPass: "secreto", pairingUntil: now.addingTimeInterval(90))
        let message = try json(SignalingWire.roomMessage(open, now: now))
        #expect(message["type"] as? String == "room")
        #expect(message["allowed"] as? [String] == ["a", "b"])
        let pairing = try #require(message["pairing"] as? [String: Any])
        #expect(pairing["pass"] as? String == "secreto")
        #expect(pairing["ttl"] as? Int == 90_000)

        // An invite that already expired is sent with no time left, never a negative one.
        let expired = SignalingClient.RoomConfig(allowed: [], pairingPass: "x", pairingUntil: now.addingTimeInterval(-5))
        #expect(try json(SignalingWire.roomMessage(expired, now: now))["pairing"].flatMap { $0 as? [String: Any] }?["ttl"] as? Int == 0)

        // Without a pairing (or with half of one) the server is told to close it.
        for closed in [SignalingClient.RoomConfig(allowed: ["a"]), .init(allowed: ["a"], pairingPass: "x")] {
            #expect(try json(SignalingWire.roomMessage(closed, now: now))["pairing"] is NSNull)
        }
    }

    @Test func signalsAreAddressedAndCarryTheSealedEnvelope() throws {
        let phone = DeviceIdentity()
        let mac = DeviceIdentity()
        let envelope = try SignedEnvelope.seal(.bye, to: mac.deviceID, from: phone)
        let message = try json(SignalingWire.signalMessage(envelope, to: mac.deviceID))
        #expect(message["type"] as? String == "signal")
        #expect(message["to"] as? String == mac.deviceID)
        let data = try JSONSerialization.data(withJSONObject: try #require(message["data"]))
        #expect(try JSONDecoder().decode(SignedEnvelope.self, from: data) == envelope)
    }

    @Test func understandsWhatTheServerSends() throws {
        let phone = DeviceIdentity()
        let envelope = try SignedEnvelope.seal(.bye, to: "mac", from: phone)
        let text = try SignalingWire.signalMessage(envelope, to: "mac")
        guard case .signal(let received)? = SignalingWire.parse(text) else { Issue.record("No signal"); return }
        #expect(received == envelope)

        guard case .presence(let peer, let online)? = SignalingWire.parse(#"{"type":"presence","peer":"p","online":true}"#)
        else { Issue.record("No presence"); return }
        #expect(peer == "p" && online)
        // Without «online» the peer counts as gone.
        guard case .presence(nil, false)? = SignalingWire.parse(#"{"type":"presence"}"#) else { Issue.record("Presence"); return }

        guard case .error(let code, let errorPeer)? = SignalingWire.parse(#"{"type":"error","code":"not-paired","peer":"q"}"#)
        else { Issue.record("No error"); return }
        #expect(code == "not-paired" && errorPeer == "q")
        guard case .error("unknown", nil)? = SignalingWire.parse(#"{"type":"error"}"#) else { Issue.record("Error"); return }
    }

    @Test(arguments: ["pong", "", "no es json", #"{"type":"signal"}"#, #"{"type":"nuevo"}"#, #"{"peer":"p"}"#])
    func ignoresKeepAlivesAndAnythingItDoesNotKnow(text: String) {
        #expect(SignalingWire.parse(text) == nil)
    }

    @Test func endpointsSwapTheSchemeAndAppendThePath() throws {
        let secure = try #require(URL(string: "https://x.workers.dev/?a=1"))
        #expect(SignalingWire.endpoint(secure, secure: "wss", plain: "ws", path: "/ws")?.url?.absoluteString == "wss://x.workers.dev/ws")
        let local = try #require(URL(string: "http://127.0.0.1:8788/base"))
        #expect(SignalingWire.endpoint(local, secure: "https", plain: "http", path: "/time")?.url?.absoluteString
            == "http://127.0.0.1:8788/base/time")
        let socket = try #require(URL(string: "wss://x.dev"))
        #expect(SignalingWire.endpoint(socket, secure: "https", plain: "http", path: "/time")?.url?.scheme == "https")
    }

    @Test func retriesBackOffUpToHalfAMinute() {
        var delays = [SignalingWire.firstRetryDelay]
        for _ in 0..<7 { delays.append(SignalingWire.nextRetryDelay(after: delays[delays.count - 1])) }
        #expect(delays == [1, 2, 4, 8, 16, 30, 30, 30])
    }

    @Test func theClockOffsetIsMeasuredAgainstTheRequestsMidpoint() {
        let sent = Date(timeIntervalSince1970: 100)
        let received = Date(timeIntervalSince1970: 102)
        // The server said 701 s while the local clock said 101 s (the midpoint): 600 s ahead.
        let offset = SignalingWire.clockOffset(timeResponse: Data(#"{"now":701000}"#.utf8), sent: sent, received: received)
        #expect(offset == 600)
        #expect(SignalingWire.clockOffset(timeResponse: Data(#"{"later":1}"#.utf8), sent: sent, received: received) == nil)
        #expect(SignalingWire.clockOffset(timeResponse: Data("roto".utf8), sent: sent, received: received) == nil)
    }
}

extension SignalingClient.Inbound: @retroactive Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.signal(let a), .signal(let b)): a == b
        case (.presence(let a, let x), .presence(let b, let y)): a == b && x == y
        case (.error(let a, let x), .error(let b, let y)): a == b && x == y
        default: false
        }
    }
}
