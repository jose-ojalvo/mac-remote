import CoreVideo
import Foundation
@testable import RemoteKitRTC
import Testing
import WebRTC

/// Measures the iPhone → Mac screen video: end-to-end delay (each frame carries its number in its
/// pixels) and quality (the encoder's QP) while a detailed, text-like screen scrolls fast, as when
/// scrolling a list on the iPhone. Run with MACREMOTE_BENCH=1; it prints a table.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MACREMOTE_BENCH"] != nil))
struct PhoneScreenBenchmark {
    /// What an iPhone 13 Pro Max sends once scaled to 1280 on the long side.
    static let width = 592
    static let height = 1280
    static let markerBits = 12
    static let block = 48
    static let scrollSeconds = 8
    /// Frames a second pushed, like a 60 Hz iPhone screen (MACREMOTE_BENCH_FPS to change it).
    nonisolated static let sendRate = Int(ProcessInfo.processInfo.environment["MACREMOTE_BENCH_FPS"] ?? "") ?? 60
    /// Like a ProMotion iPhone (MACREMOTE_BENCH_PROMOTION=1): ReplayKit hands over frames on a 120 Hz
    /// grid, whenever the screen changed, so the gaps vary (8, 17, 25 ms…), about 75 a second.
    nonisolated static let proMotion = ProcessInfo.processInfo.environment["MACREMOTE_BENCH_PROMOTION"] != nil
    /// A slower network, capped at these kbps (MACREMOTE_BENCH_KBPS), to see what gives way.
    static let networkKbps = Int(ProcessInfo.processInfo.environment["MACREMOTE_BENCH_KBPS"] ?? "")

    @Test func scrollingScreen() async throws {
        let loop = Loopback(media: .phoneScreen)
        try await loop.connect()
        let track = try #require(loop.mac.remoteVideoTrack)
        let sink = try #require(loop.phone.makeScreenSink())
        let limit = ScreenFrameSink.fitting(width: Self.width, height: Self.height, longSide: Int(ScreenCaster.maxLongSide))
        sink.limit(width: Int32(limit.width), height: Int32(limit.height), fps: ScreenCaster.maxFramerate)
        if let kbps = Self.networkKbps { Self.cap(loop.phone, kbps: kbps) }
        let probe = DelayProbe()
        track.add(probe)
        defer { track.remove(probe) }

        let pusher = Self.scroll(into: sink, probe: probe)
        defer { pusher.cancel() }

        try await Task.sleep(for: .seconds(2))
        let still = await loop.phone.videoStats()?.outbound
        let firstSecondsDelay = probe.takeDelays()
        try await Task.sleep(for: .seconds(1))
        let rampStart = await loop.phone.videoStats()?.outbound
        _ = probe.takeDelays()
        let shownBefore = probe.shown
        try await Task.sleep(for: .seconds(Self.scrollSeconds))
        let end = await loop.phone.videoStats()
        let received = await loop.mac.videoStats()?.inbound
        let delays = probe.takeDelays()
        let shownFPS = Double(probe.shown - shownBefore) / Double(Self.scrollSeconds)

        let out = try #require(end?.outbound)
        let start = try #require(rampStart)
        Self.report(still: still, stillDelays: firstSecondsDelay, start: start, end: out, received: received, delays: delays)
        let pushed = Self.proMotion ? "~75 (ProMotion)" : String(Self.sendRate)
        print("BENCH fps: pushed \(pushed), shown on the Mac \(String(format: "%.1f", shownFPS)) (end to end)")
        #expect(!delays.isEmpty)
        loop.phone.close()
        loop.mac.close()
    }

    /// Pushes 30 frames a second: 2 s still (like a screen at rest), then fast scrolling.
    nonisolated static func scroll(into sink: ScreenFrameSink, probe: DelayProbe) -> Task<Void, Never> {
        let texture = texture()
        let started = Date()
        return Task.detached {
            var index = 0
            var tick = 0
            var seed: UInt32 = 7
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(started)
                let offset = elapsed < 2 ? 0 : scrollOffset(index)
                seed = seed &* 1_103_515_245 &+ 12345
                let changed = !proMotion || (seed >> 16) % 100 < 62
                let time = proMotion ? Double(tick) / 120 : elapsed
                if changed, let buffer = frame(texture: texture, offset: offset, index: index) {
                    probe.sent(index)
                    sink.push(buffer, timestampNs: Int64(time * 1_000_000_000))
                    index += 1
                }
                tick += 1
                // On schedule, as ReplayKit delivers them: the next frame's time, not "33 ms from now".
                let next = started.addingTimeInterval(Double(proMotion ? tick : index) / Double(proMotion ? 120 : sendRate))
                try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            }
        }
    }

    static func report(
        still: VideoStats.Outbound?, stillDelays: [Int], start: VideoStats.Outbound, end out: VideoStats.Outbound,
        received: VideoStats.Inbound?, delays: [Int]
    ) {
        let scrollQP = (out.qpSum - start.qpSum) / Double(max(1, out.framesEncoded - start.framesEncoded))
        let kbps = Double(out.bytesSent - start.bytesSent) * 8 / 1000 / Double(scrollSeconds)
        let format = { (value: Double) in String(format: "%.1f", value) }
        let stillQP = (still?.qpSum ?? 0) / Double(max(1, still?.framesEncoded ?? 0))
        print("""
        BENCH still: QP \(format(stillQP)), delay p50 \(percentile(stillDelays, 0.5)) ms
        BENCH scrolling: QP \(format(scrollQP)), \(Int(kbps)) kbps, \(out.width)x\(out.height) \
        @ \(Int(out.framesPerSecond)) fps, encoder \(out.encoder), limited by \(out.qualityLimitation), \
        target \(Int(out.targetBitrate / 1000)) kbps, keyframes \(out.keyFrames), huge frames \(out.hugeFrames)
        BENCH delay: p50 \(percentile(delays, 0.5)) ms, p95 \(percentile(delays, 0.95)) ms, \
        max \(delays.max() ?? -1) ms; encode \(format(out.averageEncodeMs)) ms, pacer \(format(out.averagePacerMs)) ms, \
        jitter buffer \(format(received?.averageJitterBufferMs ?? 0)) ms, decode \(format(received?.averageDecodeMs ?? 0)) ms
        BENCH network: decoded \(received?.framesDecoded ?? 0), dropped \(received?.framesDropped ?? 0), \
        lost \(received?.packetsLost ?? 0), nacks \(received?.nacks ?? 0), \
        keyframe requests \(received?.keyframeRequests ?? 0), freezes \(received?.freezes ?? 0)
        """)
    }

    /// Caps what the iPhone may send, as a slow network would.
    static func cap(_ link: PeerLink, kbps: Int) {
        guard let connection = link.peerConnection, let sender = connection.senders.first else { return }
        let parameters = sender.parameters
        for encoding in parameters.encodings {
            encoding.maxBitrateBps = NSNumber(value: kbps * 1000)
            encoding.minBitrateBps = nil
        }
        sender.parameters = parameters
        connection.setBweMinBitrateBps(nil, currentBitrateBps: NSNumber(value: kbps * 1000), maxBitrateBps: NSNumber(value: kbps * 1000))
    }

    /// Scrolls down and back up at 720 points a second, like flicking through a list: no cuts.
    nonisolated static func scrollOffset(_ index: Int) -> Int {
        let travel = (index * 24 * 30 / sendRate) % (2 * height)
        return travel < height ? travel : 2 * height - travel
    }

    static func percentile(_ values: [Int], _ fraction: Double) -> Int {
        guard !values.isEmpty else { return -1 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
    }

    /// Text-like rows: short dark strokes of varying length on light lines, twice the screen's height.
    nonisolated static func texture() -> [UInt8] {
        var bytes = [UInt8](repeating: 235, count: width * height * 2)
        var seed: UInt32 = 12345
        func next() -> Int {
            seed = seed &* 1_103_515_245 &+ 12345
            return Int(seed >> 16)
        }
        var y = 0
        while y + 18 < height * 2 {
            var x = 12
            while x < width - 12 {
                let word = 8 + next() % 60
                for row in y ..< y + 14 where next() % 4 != 0 {
                    for column in x ..< min(width - 12, x + word) where next() % 3 != 0 {
                        bytes[row * width + column] = UInt8(16 + next() % 60)
                    }
                }
                x += word + 10
            }
            y += 24
        }
        return bytes
    }

    /// A frame: the texture scrolled by `offset`, with the frame number in a band of blocks on top.
    nonisolated static func frame(texture: [UInt8], offset: Int, index: Int) -> CVPixelBuffer? {
        guard let buffer = ScreenFrameSink.solidFrame(width: width, height: height, luma: 235) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        texture.withUnsafeBufferPointer { source in
            for row in block ..< height {
                guard let from = source.baseAddress?.advanced(by: (row + offset) * width) else { continue }
                (base + row * stride).update(from: from, count: width)
            }
        }
        for bit in 0 ..< markerBits {
            let value: UInt8 = (index >> bit) & 1 == 1 ? 235 : 16
            for row in 0 ..< block {
                memset(base + row * stride + bit * block, Int32(value), block)
            }
        }
        return buffer
    }
}

/// Reads each decoded frame's number and how long it took since it was pushed.
final class DelayProbe: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var sentAt: [Int: Date] = [:]
    private var delays: [Int] = []
    private var shownFrames = 0

    /// Frames drawn on the Mac so far.
    var shown: Int { lock.withLock { shownFrames } }

    func sent(_ index: Int) {
        lock.withLock { sentAt[index % (1 << PhoneScreenBenchmark.markerBits)] = Date() }
    }

    func takeDelays() -> [Int] {
        lock.withLock {
            defer { delays.removeAll() }
            return delays
        }
    }

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let buffer = frame?.buffer.toI420() else { return }
        let block = Double(PhoneScreenBenchmark.block)
        let scaleX = Double(buffer.width) / Double(PhoneScreenBenchmark.width)
        let scaleY = Double(buffer.height) / Double(PhoneScreenBenchmark.height)
        var index = 0
        for bit in 0 ..< PhoneScreenBenchmark.markerBits {
            let x = Int((Double(bit) * block + block / 2) * scaleX)
            let y = Int(block / 2 * scaleY)
            if buffer.dataY[y * Int(buffer.strideY) + x] > 128 { index |= 1 << bit }
        }
        let now = Date()
        lock.withLock {
            shownFrames += 1
            guard let sent = sentAt.removeValue(forKey: index) else { return }
            delays.append(Int(now.timeIntervalSince(sent) * 1000))
        }
    }
}
