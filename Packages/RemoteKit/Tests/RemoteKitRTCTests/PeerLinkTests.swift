import CoreVideo
import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing
import WebRTC

/// Two PeerLinks wired together in the same process: whatever one emits via `onSignal` reaches the other.
/// No STUN servers: local candidates are enough.
@MainActor
final class Loopback {
    let phone: PeerLink
    let mac: PeerLink
    var phoneStates: [PeerLink.State] = []
    var macStates: [PeerLink.State] = []
    var phoneReceived: [Data] = []
    var macReceived: [Data] = []
    /// If true, the iPhone's candidates reach the Mac before the offer.
    var candidatesBeforeOffer = false
    private var heldOffer: SignalMessage?
    private var heldCandidates: [SignalMessage] = []

    init(candidatesBeforeOffer: Bool = false, media: PeerLink.Media = .macScreen) {
        phone = PeerLink(role: .offerer, media: media, iceServers: [])
        mac = PeerLink(role: .answerer, media: media, iceServers: [])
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

        // Picture in Picture gets the same frames as pixel buffers.
        let tapped = TappedFrames()
        let tap = try #require(loop.phone.tapScreenFrames { tapped.add($0) })
        try await waitUntil(timeout: .seconds(15)) { counter.count >= 5 && tapped.count >= 2 }
        #expect(counter.lastSize == CGSize(width: 640, height: 400))
        #expect(tapped.lastSize == CGSize(width: 640, height: 400))
        tap.stop()
        tap.stop()
        loop.phone.close()
        loop.mac.close()
    }

    @Test func theIPhoneScreenReachesTheMacTheOtherWay() async throws {
        let loop = Loopback(media: .phoneScreen)
        try await loop.connect()
        #expect(loop.phone.remoteVideoTrack == nil)
        #expect(loop.mac.screenSource == nil)
        #expect(loop.mac.media == .phoneScreen)
        let track = try #require(loop.mac.remoteVideoTrack)
        let sink = try #require(loop.phone.makeScreenSink())
        let limit = ScreenFrameSink.fitting(width: 640, height: 1280, longSide: 640)
        sink.limit(width: Int32(limit.width), height: Int32(limit.height), fps: 30)
        let counter = FrameCounter()
        track.add(counter)
        defer { track.remove(counter) }

        let pusher = Task {
            var frame: Int64 = 0
            while !Task.isCancelled {
                // A portrait iPhone screen, bigger than the limit: it arrives scaled down.
                if let buffer = ScreenFrameSink.solidFrame(width: 640, height: 1280, luma: UInt8(frame % 200 + 20)) {
                    sink.push(buffer, timestampNs: frame * 33_333_333, rotation: 90)
                }
                frame += 1
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        defer { pusher.cancel() }
        try await waitUntil(timeout: .seconds(15)) { counter.count >= 5 }
        // Scaled down, keeping the iPhone's shape (the rotation travels as metadata).
        #expect(counter.lastSize.width * 2 == counter.lastSize.height || counter.lastSize.height * 2 == counter.lastSize.width)
        #expect(max(counter.lastSize.width, counter.lastSize.height) <= 640)
        #expect(ScreenFrameSink.fitting(width: 1284, height: 2778, longSide: 1280) == (592, 1280))
        #expect(ScreenFrameSink.fitting(width: 640, height: 400, longSide: 1280) == (640, 400))
        #expect(ScreenFrameSink.rotation(270) == ._270)
        #expect(ScreenFrameSink.rotation(180) == ._180)
        #expect(ScreenFrameSink.rotation(45) == ._0)
        // Both ends report the video: what PhoneScreenBenchmark measures quality and delay with.
        let sent = try #require(await loop.phone.videoStats()?.outbound)
        let received = try #require(await loop.mac.videoStats()?.inbound)
        #expect(sent.framesEncoded > 0 && sent.bytesSent > 0 && sent.qpSum > 0)
        #expect(received.framesDecoded > 0)
        #expect(ScreenVideoTuning(.phoneScreen).startBitrate > ScreenVideoTuning(.macScreen).startBitrate)
        loop.phone.close()
        loop.mac.close()
        #expect(await loop.phone.videoStats() == nil)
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

    @Test func i420FramesBecomeNV12() throws {
        let i420 = RTCMutableI420Buffer(width: 4, height: 2)
        for index in 0..<Int(i420.strideY) * 2 { i420.mutableDataY[index] = UInt8(index) }
        for index in 0..<Int(i420.strideU) { i420.mutableDataU[index] = 10 + UInt8(index) }
        for index in 0..<Int(i420.strideV) { i420.mutableDataV[index] = 20 + UInt8(index) }
        let buffer = try #require(ScreenFrameTap.pixelBuffer(of: i420))
        #expect(CVPixelBufferGetWidth(buffer) == 4)
        #expect(CVPixelBufferGetHeight(buffer) == 2)
        #expect(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self))
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt8.self))
        #expect(Array(UnsafeBufferPointer(start: luma, count: 4)) == [0, 1, 2, 3])
        let secondRow = luma + CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        #expect(secondRow[0] == UInt8(i420.strideY))
        #expect(Array(UnsafeBufferPointer(start: chroma, count: 4)) == [10, 20, 11, 21])
        // A hardware-decoded frame is passed through as it is.
        let native = try #require(ScreenFrameSink.solidFrame(width: 8, height: 8, luma: 9))
        #expect(ScreenFrameTap.pixelBuffer(of: RTCCVPixelBuffer(pixelBuffer: native)) === native)
    }

    @Test func videoSizeKeepsAspectAndEvenSides() {
        #expect(ScreenSizing.videoSize(width: 3456, height: 2234) == (1920, 1240))
        #expect(ScreenSizing.videoSize(width: 1280, height: 800) == (1280, 800))
        #expect(ScreenSizing.videoSize(width: 1001, height: 501) == (1000, 500))
        #expect(ScreenSizing.videoSize(width: 0, height: 0) == (2, 2))
    }
}

/// What a `ScreenFrameTap` handed over, from WebRTC's thread.
private final class TappedFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var size = CGSize.zero

    var count: Int { lock.withLock { frames } }
    var lastSize: CGSize { lock.withLock { size } }

    func add(_ buffer: CVPixelBuffer) {
        lock.withLock {
            frames += 1
            size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        }
    }
}
