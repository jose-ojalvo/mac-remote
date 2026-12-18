import CoreVideo
import Foundation
import os
import RemoteKit

private let videoLog = Logger(subsystem: "com.joseojalvo.macremote.ios.broadcast", category: "video")

/// Sends the iPhone's screen to its Mac: what the ReplayKit broadcast extension runs.
///
/// The extension is a separate process, so it can't use the app's connection or key: it signs
/// with its own key, which the app registered on the Mac over its session
/// (`ControlRequest.registerScreenCaster`). It enters the Mac's room like an iPhone and offers a
/// send-only video track; it only accepts messages signed by the paired Mac.
@MainActor
public final class ScreenCaster {
    public enum State: Equatable, Sendable {
        /// Waiting for the Mac (not on the server yet, or negotiating).
        case connecting
        /// The Mac is receiving the screen.
        case live
        /// The Mac doesn't accept this broadcast (not registered, or the iPhone was forgotten).
        case refused
        /// Stopped from the Mac's menu.
        case stoppedByMac
    }

    /// The broadcast's frames are scaled down to this (long side) before encoding.
    public nonisolated static let maxLongSide: Int32 = 1280
    /// ReplayKit sends up to the display's rate; WebRTC lowers it when the network can't keep up.
    public nonisolated static let maxFramerate: Int32 = 60

    public var onState: ((State) -> Void)?
    public private(set) var state = State.connecting {
        didSet {
            gate.set(state == .live ? sink : nil)
            if oldValue != state { onState?(state) }
        }
    }

    /// ReplayKit hands frames over on its own queue: they go straight to the sink while live.
    private nonisolated let gate = FrameGate()

    private let macID: String
    private let macKey: Data
    private let signaling: SignalingClient
    private let verifier: EnvelopeVerifier
    private var link: PeerLink?
    private var sink: ScreenFrameSink?
    private var macOnline = false
    private var retry: Task<Void, Never>?

    public init(server: URL, macKey: Data, identity: DeviceIdentity) {
        macID = DeviceIdentity.deviceID(for: macKey)
        self.macKey = macKey
        verifier = EnvelopeVerifier(myID: identity.deviceID)
        signaling = SignalingClient(server: server, room: macID, identity: identity, role: .phone)
        signaling.onInbound = { [weak self] inbound in self?.handle(inbound) }
    }

    public func start() {
        signaling.start()
    }

    /// Ends the broadcast: the Mac closes its window at once.
    public func stop() {
        retry?.cancel()
        if link != nil { try? signaling.send(.bye, to: macID) }
        closeLink()
        signaling.onInbound = nil
        signaling.stop()
    }

    /// A screen frame from ReplayKit, from any thread (dropped while there's no connection).
    /// `rotation`: degrees the Mac has to turn it clockwise.
    public nonisolated func push(_ pixelBuffer: CVPixelBuffer, timestampNs: Int64, rotation: Int) {
        gate.push(pixelBuffer, timestampNs: timestampNs, rotation: rotation)
    }

    // MARK: - Signaling

    private func handle(_ inbound: SignalingClient.Inbound) {
        switch inbound {
        case .presence(let peer, let online):
            guard peer == nil || peer == macID else { return }
            macOnline = online
            if online, link == nil, !isOver { connect() }
        case .signal(let envelope):
            guard envelope.key == macKey, let body = try? verifier.open(envelope, now: signaling.now) else { return }
            if body.message == .bye {
                end(.stoppedByMac)
                return
            }
            Task {
                do {
                    try await link?.handle(body.message)
                } catch {
                    self.linkFailed()
                }
            }
        case .error(let code, _):
            if code == "not-paired" { end(.refused) }
        }
    }

    private var isOver: Bool { state == .refused || state == .stoppedByMac }

    private func end(_ final: State) {
        retry?.cancel()
        closeLink()
        state = final
        signaling.onInbound = nil
        signaling.stop()
    }

    // MARK: - WebRTC

    private func connect() {
        closeLink()
        state = .connecting
        let link = PeerLink(role: .offerer, media: .phoneScreen)
        link.onSignal = { [weak self] message in
            guard let self else { return }
            try? signaling.send(message, to: macID)
        }
        link.onState = { [weak self, weak link] state in
            guard let self, let link, self.link === link else { return }
            switch state {
            case .connected:
                self.state = .live
                report(link)
            case .failed, .closed: linkFailed()
            default: break
            }
        }
        let sink = link.makeScreenSink()
        self.link = link
        self.sink = sink
        Task {
            do {
                try await link.start()
            } catch {
                self.linkFailed()
            }
        }
    }

    /// Every 5 s while live, what the iPhone sends (Console → the iPhone → subsystem
    /// com.joseojalvo.macremote.ios.broadcast), also told to the Mac so its log shows both ends:
    /// frames iOS handed over, frames encoded, quality (QP) and what holds it back.
    private func report(_ link: PeerLink) {
        let gate = gate
        Task { [weak link] in
            var last: VideoStats.Outbound?
            var lastPushed = gate.pushed
            var lastTime = Date()
            while let current = link, current.state == .connected {
                try? await Task.sleep(for: .seconds(5))
                guard let sent = await current.videoStats()?.outbound else { continue }
                let pushed = gate.pushed
                let input = Double(pushed - lastPushed) / max(0.1, Date().timeIntervalSince(lastTime))
                let line = Self.summary(sent, since: last, input: input)
                videoLog.info("\(line, privacy: .public)")
                try? current.send(Data((Self.statsPrefix + line).utf8))
                (last, lastPushed, lastTime) = (sent, pushed, Date())
            }
        }
    }

    /// Marks the broadcast's report on its data channel (the Mac only logs it).
    public nonisolated static let statsPrefix = "stats "

    nonisolated static func summary(_ sent: VideoStats.Outbound, since last: VideoStats.Outbound?, input: Double) -> String {
        let frames = sent.framesEncoded - (last?.framesEncoded ?? 0)
        let qp = (sent.qpSum - (last?.qpSum ?? 0)) / Double(max(1, frames))
        let encode = String(format: "%.1f", sent.averageEncodeMs)
        let pacer = String(format: "%.0f", sent.averagePacerMs)
        return """
        iPhone sends: iOS \(Int(input.rounded())) fps in, \(Int(sent.framesPerSecond.rounded())) fps encoded, \
        \(sent.width)x\(sent.height), \
        QP \(String(format: "%.1f", qp)), target \(Int(sent.targetBitrate / 1000)) kbps, \
        limited by \(sent.qualityLimitation), \(sent.encoder) \(encode) ms, pacer \(pacer) ms, \
        keyframes \(sent.keyFrames), huge \(sent.hugeFrames)
        """
    }

    private func linkFailed() {
        closeLink()
        guard !isOver else { return }
        state = .connecting
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.macOnline, self.link == nil else { return }
            self.connect()
        }
    }

    private func closeLink() {
        gate.set(nil)
        link?.onState = nil
        link?.close()
        link = nil
        sink = nil
    }
}

/// The sink frames go to, readable from ReplayKit's queue. It also keeps the size limit in step
/// with the frames' shape: WebRTC crops to the shape of the limit it's given.
private final class FrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var sink: ScreenFrameSink?
    private var limitedFor: (width: Int, height: Int)?
    private var pushedFrames = 0

    /// Frames ReplayKit has handed over so far.
    var pushed: Int { lock.withLock { pushedFrames } }

    func set(_ sink: ScreenFrameSink?) {
        lock.withLock {
            self.sink = sink
            limitedFor = nil
        }
    }

    func push(_ pixelBuffer: CVPixelBuffer, timestampNs: Int64, rotation: Int) {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let sink: ScreenFrameSink? = lock.withLock {
            pushedFrames += 1
            guard let current = self.sink else { return nil }
            if limitedFor?.width != width || limitedFor?.height != height {
                limitedFor = (width, height)
                let size = ScreenFrameSink.fitting(width: width, height: height, longSide: Int(ScreenCaster.maxLongSide))
                current.limit(width: Int32(size.width), height: Int32(size.height), fps: ScreenCaster.maxFramerate)
            }
            return current
        }
        sink?.push(pixelBuffer, timestampNs: timestampNs, rotation: rotation)
    }
}
