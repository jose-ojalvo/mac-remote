import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

/// Two PeerLinks wired together in the same process: whatever one emits via `onSignal` reaches the other.
/// No STUN servers: local candidates are enough.
@MainActor
final class Loopback {
    let phone = PeerLink(role: .offerer, iceServers: [])
    let mac = PeerLink(role: .answerer, iceServers: [])
    var phoneStates: [PeerLink.State] = []
    var macStates: [PeerLink.State] = []
    var phoneReceived: [Data] = []
    var macReceived: [Data] = []
    /// If true, the iPhone's candidates reach the Mac before the offer.
    var candidatesBeforeOffer = false
    private var heldOffer: SignalMessage?
    private var heldCandidates: [SignalMessage] = []

    init(candidatesBeforeOffer: Bool = false) {
        self.candidatesBeforeOffer = candidatesBeforeOffer
        phone.onState = { [weak self] in self?.phoneStates.append($0) }
        mac.onState = { [weak self] in self?.macStates.append($0) }
        phone.onMessage = { [weak self] in self?.phoneReceived.append($0) }
        mac.onMessage = { [weak self] in self?.macReceived.append($0) }
        mac.onSignal = { [weak phone] message in Task { try await phone?.handle(message) } }
        phone.onSignal = { [weak self, weak mac] message in
            guard let self, let mac else { return }
            guard self.candidatesBeforeOffer else {
                Task { try await mac.handle(message) }
                return
            }
            switch message {
            case .offer: heldOffer = message
            case .ice: heldCandidates.append(message)
            default: break
            }
            // Once the offer and at least one candidate are held, send them in reverse order.
            if let offer = heldOffer, !heldCandidates.isEmpty {
                self.candidatesBeforeOffer = false
                let candidates = heldCandidates
                Task {
                    for candidate in candidates { try await mac.handle(candidate) }
                    try await mac.handle(offer)
                }
            }
        }
    }

    func connect() async throws {
        try await phone.start()
        try await waitUntil(timeout: .seconds(15)) { phone.state == .connected && mac.state == .connected }
    }
}

@MainActor
@Suite(.serialized) struct PeerLinkTests {
    @Test func connectsAndCarriesDataBothWays() async throws {
        let loop = Loopback()
        try await loop.connect()
        try loop.phone.send(Data("hola Mac".utf8))
        try loop.mac.send(Data("hola iPhone".utf8))
        try await waitUntil { loop.macReceived.count == 1 && loop.phoneReceived.count == 1 }
        #expect(loop.macReceived == [Data("hola Mac".utf8)])
        #expect(loop.phoneReceived == [Data("hola iPhone".utf8)])
        #expect(loop.phoneStates.first == .connecting)
        #expect(loop.phoneStates.last == .connected)
        loop.phone.close()
        loop.mac.close()
    }

    @Test func candidatesArrivingBeforeTheOfferAreKept() async throws {
        let loop = Loopback(candidatesBeforeOffer: true)
        try await loop.connect()
        try loop.phone.send(Data("ok".utf8))
        try await waitUntil { loop.macReceived.count == 1 }
        loop.phone.close()
        loop.mac.close()
    }

    @Test func keepsOrderAndCarriesLargeMessages() async throws {
        let loop = Loopback()
        try await loop.connect()
        let messages = (0..<200).map { Data("mensaje \($0)".utf8) }
        for message in messages { try loop.phone.send(message) }
        let big = RandomBytes.make(200 * 1024)
        try loop.mac.send(big)
        try await waitUntil { loop.macReceived.count == messages.count && loop.phoneReceived.count == 1 }
        #expect(loop.macReceived == messages)
        #expect(loop.phoneReceived.first == big)
        loop.phone.close()
        loop.mac.close()
    }

    @Test func sendingBeforeConnectingFails() throws {
        let link = PeerLink(role: .offerer, iceServers: [])
        #expect(throws: RemoteError.notConnected) { try link.send(Data([1])) }
        link.close()
        #expect(link.state == .closed)
        #expect(throws: RemoteError.notConnected) { try link.send(Data([1])) }
    }

    @Test func byeClosesTheOtherSide() async throws {
        let loop = Loopback()
        try await loop.connect()
        try await loop.mac.handle(.bye)
        #expect(loop.mac.state == .closed)
        // The iPhone finds out through WebRTC (the channel closes).
        try await waitUntil(timeout: .seconds(20)) { loop.phone.state != .connected }
        loop.phone.close()
    }

    @Test func closingIsIdempotentAndFinal() async throws {
        let loop = Loopback()
        try await loop.connect()
        loop.phone.close()
        loop.phone.close()
        #expect(loop.phoneStates.filter { $0 == .closed }.count == 1)
        #expect(throws: RemoteError.notConnected) { try loop.phone.send(Data([1])) }
        loop.mac.close()
    }

    @Test func rolesIgnoreMessagesThatAreNotTheirs() async throws {
        let phone = PeerLink(role: .offerer, iceServers: [])
        let mac = PeerLink(role: .answerer, iceServers: [])
        var macSignals: [SignalMessage] = []
        mac.onSignal = { macSignals.append($0) }
        try await phone.handle(.offer(sdp: "v=0"))   // an offerer doesn't accept offers
        try await mac.handle(.answer(sdp: "v=0"))    // an answerer doesn't accept answers
        try await mac.start()                        // start only applies to the offerer
        #expect(macSignals.isEmpty)
        #expect(mac.state == .new && phone.state == .new)
        phone.close()
        mac.close()
    }

    @Test func malformedOfferThrowsInsteadOfHanging() async throws {
        let mac = PeerLink(role: .answerer, iceServers: [])
        await #expect(throws: (any Error).self) { try await mac.handle(.offer(sdp: "esto no es SDP")) }
        mac.close()
    }

    @Test func reconnectsWithAFreshPairAfterClosing() async throws {
        for _ in 0..<3 {
            let loop = Loopback()
            try await loop.connect()
            loop.phone.close()
            loop.mac.close()
        }
    }
}

@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now > deadline { throw RemoteError.timeout }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
@Suite struct SignalingURLTests {
    let identity = DeviceIdentity()
    let room = String(repeating: "a", count: 32)

    @Test func carriesTheRoomPassOnlyWhenThereIsOne() throws {
        let plain = try SignalingClient.webSocketURL(server: URL(string: "https://x.workers.dev/")!, room: room, identity: identity, role: .phone)
        #expect(plain.scheme == "wss" && plain.path == "/ws")
        #expect(!plain.absoluteString.contains("pair="))

        let pass = String(repeating: "f", count: 64)
        let local = try #require(URL(string: "http://127.0.0.1:8788"))
        let pairing = try SignalingClient.webSocketURL(server: local, room: room, identity: identity, role: .phone, roomPass: pass)
        #expect(pairing.scheme == "ws")
        let items = URLComponents(url: pairing, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "pair" }?.value == pass)
        #expect(items.first { $0.name == "id" }?.value == identity.deviceID)
    }

    @Test func clockSyncWithoutAServerGivesNothingInsteadOfHanging() async {
        let started = Date()
        let offset = await SignalingClient.measureClockOffset(server: URL(string: "http://127.0.0.1:9")!, clock: { Date() })
        #expect(offset == nil)
        #expect(Date().timeIntervalSince(started) < 6)
    }
}

/// The Mac's screen travels over the video track the iPhone offers.
@MainActor
@Suite(.serialized) struct ScreenVideoTests {
    @Test func theMacScreenReachesThePhoneAsVideo() async throws {
        let loop = Loopback()
        try await loop.connect()
        let track = try #require(loop.phone.remoteVideoTrack)
        let source = try #require(loop.mac.screenSource)
        let counter = FrameCounter()
        track.add(counter)
        defer { track.remove(counter) }

        let sink = ScreenFrameSink(source: source)
        let pusher = Task {
            var frame: Int64 = 0
            while !Task.isCancelled {
                if let buffer = ScreenFrameSink.solidFrame(width: 640, height: 400, luma: UInt8(frame % 200 + 20)) {
                    sink.push(buffer, timestampNs: frame * 33_333_333)
                }
                frame += 1
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        defer { pusher.cancel() }

        try await waitUntil(timeout: .seconds(15)) { counter.count >= 5 }
        #expect(counter.lastSize == CGSize(width: 640, height: 400))
        loop.phone.close()
        loop.mac.close()
    }

    @Test func onlyThePhoneReceivesAndOnlyTheMacSends() async throws {
        let loop = Loopback()
        try await loop.connect()
        #expect(loop.phone.screenSource == nil)
        #expect(loop.mac.remoteVideoTrack == nil)
        loop.phone.close()
        loop.mac.close()
        #expect(loop.phone.remoteVideoTrack == nil)
        #expect(loop.mac.screenSource == nil)
    }

    @Test func videoSizeKeepsAspectAndEvenSides() {
        #expect(ScreenSizing.videoSize(width: 3456, height: 2234) == (1920, 1240))
        #expect(ScreenSizing.videoSize(width: 1280, height: 800) == (1280, 800))
        #expect(ScreenSizing.videoSize(width: 1001, height: 501) == (1000, 500))
        #expect(ScreenSizing.videoSize(width: 0, height: 0) == (2, 2))
    }
}
