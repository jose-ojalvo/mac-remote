import Foundation
import RemoteKit
import WebRTC

/// A direct WebRTC connection between the iPhone and the Mac.
///
/// The iPhone acts as the "offerer" and opens the `control` data channel; the Mac answers.
/// The offer already includes a receive-only video track: when the iPhone asks to see the
/// screen, the Mac starts sending frames over it without renegotiating.
/// Negotiation messages (SDP, ICE candidates) go out through `onSignal` so that
/// the caller can send them signed via the signaling server.
@MainActor
public final class PeerLink: NSObject {
    public enum Role: Sendable { case offerer, answerer }

    /// Whose screen travels on the video track: the Mac's (to the iPhone, the usual session) or
    /// the iPhone's (to the Mac, from the screen broadcast). The iPhone is the offerer in both.
    public enum Media: Sendable { case macScreen, phoneScreen }

    public enum State: Equatable, Sendable { case new, connecting, connected, disconnected, failed, closed }

    public var onSignal: ((SignalMessage) -> Void)?
    public var onState: ((State) -> Void)?
    public var onMessage: ((Data) -> Void)?

    public private(set) var state: State = .new {
        didSet { if oldValue != state { onState?(state) } }
    }

    public nonisolated static var defaultICEServers: [RTCIceServer] {
        [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478", "stun:stun.l.google.com:19302"])]
    }

    static let factory: RTCPeerConnectionFactory = {
        // Tuned for a remote screen, measured with PhoneScreenBenchmark:
        // - Each frame is shown as soon as it's decoded, not held in a jitter buffer meant for calls.
        // - The encoder gets the whole bitrate WebRTC estimates. Its adjuster, meant for encoders that
        //   overshoot, reads a screen's bursts (still, then a scroll) as overshoot and starved
        //   VideoToolbox in one session out of three: QP ~47, blocky text while moving.
        RTCInitFieldTrialDictionary([
            "WebRTC-ForcePlayoutDelay": "min_ms:0,max_ms:0",
            "WebRTC-VideoRateControl": "bitrate_adjuster:false"
        ])
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    private let role: Role
    public let media: Media
    private var connection: RTCPeerConnection?
    var peerConnection: RTCPeerConnection? { connection }
    private var channel: RTCDataChannel?
    private var pendingCandidates: [RTCIceCandidate] = []
    private var hasRemoteDescription = false
    /// The track the other side's screen arrives on: the Mac's on the iPhone, the iPhone's on the Mac.
    public private(set) var remoteVideoTrack: RTCVideoTrack?
    /// Where this side feeds its screen frames: the Mac's (answerer) or the iPhone's (offerer of a
    /// `.phoneScreen` link). nil if the other side didn't offer video.
    public private(set) var screenSource: RTCVideoSource?
    private var screenSender: RTCRtpSender?
    /// Mac audio and iPhone microphone. Usable from any thread.
    public nonisolated let audio = AudioLane()

    public init(role: Role, media: Media = .macScreen, iceServers: [RTCIceServer] = PeerLink.defaultICEServers) {
        self.role = role
        self.media = media
        super.init()

        let configuration = RTCConfiguration()
        configuration.iceServers = iceServers
        configuration.sdpSemantics = .unifiedPlan
        configuration.continualGatheringPolicy = .gatherContinually
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        connection = Self.factory.peerConnection(with: configuration, constraints: constraints, delegate: self)

        if role == .offerer, let connection {
            let channelConfiguration = RTCDataChannelConfiguration()
            channelConfiguration.isOrdered = true
            let channel = connection.dataChannel(forLabel: "control", configuration: channelConfiguration)
            channel?.delegate = self
            self.channel = channel

            if media == .phoneScreen {
                addPhoneScreenTrack(to: connection)
                return
            }
            if let audioChannel = connection.dataChannel(forLabel: AudioLane.label, configuration: AudioLane.configuration()) {
                audioChannel.delegate = self
                audio.attach(audioChannel)
            }

            let transceiverInit = RTCRtpTransceiverInit()
            transceiverInit.direction = .recvOnly
            let transceiver = connection.addTransceiver(of: .video, init: transceiverInit)
            remoteVideoTrack = transceiver?.receiver.track as? RTCVideoTrack
        }
    }

    /// Offerer of the iPhone's screen: a send-only track fed by the broadcast.
    private func addPhoneScreenTrack(to connection: RTCPeerConnection) {
        let transceiverInit = RTCRtpTransceiverInit()
        transceiverInit.direction = .sendOnly
        // Limits from the start, so the encoder is created with them instead of reconfigured later.
        let tuning = ScreenVideoTuning(media)
        let encoding = RTCRtpEncodingParameters()
        encoding.maxBitrateBps = NSNumber(value: tuning.maxBitrate)
        encoding.minBitrateBps = NSNumber(value: tuning.minBitrate)
        encoding.maxFramerate = NSNumber(value: tuning.maxFramerate)
        transceiverInit.sendEncodings = [encoding]
        connection.setBweMinBitrateBps(
            NSNumber(value: tuning.minBitrate), currentBitrateBps: NSNumber(value: tuning.startBitrate),
            maxBitrateBps: NSNumber(value: tuning.maxBitrate)
        )
        let source = Self.factory.videoSource(forScreenCast: true)
        let track = Self.factory.videoTrack(with: source, trackId: "phone-screen")
        let transceiver = connection.addTransceiver(with: track, init: transceiverInit)
        screenSource = source
        screenSender = transceiver?.sender
    }

    /// Answerer of the iPhone's screen: receives it instead of sending the Mac's.
    private func receivePhoneScreen() {
        guard let transceiver = connection?.transceivers.first(where: { $0.mediaType == .video }) else { return }
        transceiver.setDirection(.recvOnly, error: nil)
        remoteVideoTrack = transceiver.receiver.track as? RTCVideoTrack
    }

    /// Screen video: sharpness over smoothness (text has to be readable).
    public static let screenMaxFramerate = 30

    /// Answerer: attaches its own video track to the one the iPhone offered.
    private func attachScreenTrack() {
        guard role == .answerer, let connection,
              let transceiver = connection.transceivers.first(where: { $0.mediaType == .video }) else { return }
        let source = Self.factory.videoSource(forScreenCast: true)
        let track = Self.factory.videoTrack(with: source, trackId: "screen")
        transceiver.sender.track = track
        transceiver.setDirection(.sendOnly, error: nil)
        screenSource = source
        screenSender = transceiver.sender
    }

    /// Where to feed this side's screen frames (nil if the other side didn't offer video).
    public func makeScreenSink() -> ScreenFrameSink? {
        screenSource.map(ScreenFrameSink.init(source:))
    }

    /// Caps bitrate and fps and prefers dropping fps over losing resolution.
    private func tuneScreenSender() {
        guard let sender = screenSender else { return }
        let tuning = ScreenVideoTuning(media)
        let parameters = sender.parameters
        for encoding in parameters.encodings {
            encoding.maxBitrateBps = NSNumber(value: tuning.maxBitrate)
            encoding.minBitrateBps = NSNumber(value: tuning.minBitrate)
            encoding.maxFramerate = NSNumber(value: tuning.maxFramerate)
        }
        parameters.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        sender.parameters = parameters
        // WebRTC's bandwidth estimate starts around 300 kbps and only climbs while there's traffic:
        // a still screen sends little, so the first scroll arrived blocky. Start it high instead.
        connection?.setBweMinBitrateBps(
            NSNumber(value: tuning.minBitrate), currentBitrateBps: NSNumber(value: tuning.startBitrate),
            maxBitrateBps: NSNumber(value: tuning.maxBitrate)
        )
    }

    /// Offerer only: creates the offer and emits it through `onSignal`.
    public func start() async throws {
        guard role == .offerer, let connection else { return }
        state = .connecting
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let offer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
            connection.offer(for: constraints) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? RemoteError.notConnected)
                }
            }
        }
        try await setLocal(offer)
        onSignal?(.offer(sdp: offer.sdp))
    }

    /// Handles an already-verified negotiation message.
    public func handle(_ message: SignalMessage) async throws {
        guard let connection else { return }
        switch message {
        case .offer(let sdp) where role == .answerer:
            state = .connecting
            try await setRemote(RTCSessionDescription(type: .offer, sdp: sdp))
            if media == .phoneScreen { receivePhoneScreen() } else { attachScreenTrack() }
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let answer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
                connection.answer(for: constraints) { description, error in
                    if let description {
                        continuation.resume(returning: description)
                    } else {
                        continuation.resume(throwing: error ?? RemoteError.notConnected)
                    }
                }
            }
            try await setLocal(answer)
            tuneScreenSender()
            onSignal?(.answer(sdp: answer.sdp))

        case .answer(let sdp) where role == .offerer:
            try await setRemote(RTCSessionDescription(type: .answer, sdp: sdp))
            if media == .phoneScreen { tuneScreenSender() }

        case .ice(let sdp, let sdpMid, let sdpMLineIndex):
            let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: sdpMLineIndex, sdpMid: sdpMid)
            if hasRemoteDescription {
                try? await connection.add(candidate)
            } else {
                pendingCandidates.append(candidate)
            }

        case .bye:
            close()

        default:
            break
        }
    }

    public func send(_ data: Data) throws {
        guard let channel, channel.readyState == .open else { throw RemoteError.notConnected }
        channel.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    /// Safe to call even if already closed (e.g. because the other side closed): releases the connection.
    public func close() {
        guard connection != nil || channel != nil || state != .closed else { return }
        channel?.close()
        audio.close()
        connection?.close()
        channel = nil
        connection = nil
        remoteVideoTrack = nil
        screenSource = nil
        screenSender = nil
        state = .closed
    }

    // MARK: - Helpers

    private func setLocal(_ description: RTCSessionDescription) async throws {
        guard let connection else { throw RemoteError.notConnected }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.setLocalDescription(description) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private func setRemote(_ description: RTCSessionDescription) async throws {
        guard let connection else { throw RemoteError.notConnected }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.setRemoteDescription(description) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        hasRemoteDescription = true
        let pending = pendingCandidates
        pendingCandidates.removeAll()
        for candidate in pending { try? await connection.add(candidate) }
    }

    private func updateState(connectionState: RTCPeerConnectionState) {
        guard state != .closed else { return }
        switch connectionState {
        case .failed: state = .failed
        case .disconnected: state = .disconnected
        case .closed: state = .closed
        case .connecting, .new: if state != .connected { state = .connecting }
        case .connected: if channel?.readyState == .open { state = .connected }
        @unknown default: break
        }
    }

    /// The control channel opened (the session is up) or closed. It only closes if the other side
    /// closed the connection (a network drop leaves the channel open and just marks the connection
    /// as disconnected): the session is over.
    private func updateState(channelOpen: Bool) {
        guard state != .closed else { return }
        state = channelOpen ? .connected : .closed
    }
}

// MARK: - WebRTC delegates (called on an internal thread; we hop to the main actor)

extension PeerLink: RTCPeerConnectionDelegate {
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    public nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let message = SignalMessage.ice(candidate: candidate.sdp, sdpMid: candidate.sdpMid, sdpMLineIndex: candidate.sdpMLineIndex)
        Task { @MainActor in self.onSignal?(message) }
    }

    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor in self.updateState(connectionState: newState) }
    }

    public nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        if dataChannel.label == AudioLane.label {
            dataChannel.delegate = self
            audio.attach(dataChannel)
            return
        }
        Task { @MainActor in
            guard self.role == .answerer, dataChannel.label == "control" else { return }
            dataChannel.delegate = self
            self.channel = dataChannel
            if dataChannel.readyState == .open { self.updateState(channelOpen: true) }
        }
    }
}

extension PeerLink: RTCDataChannelDelegate {
    public nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        // The audio channel doesn't decide whether the session is alive: that's the control channel's job.
        guard dataChannel.label != AudioLane.label else { return }
        let open = dataChannel.readyState == .open
        let closed = dataChannel.readyState == .closed
        Task { @MainActor in
            if open { self.updateState(channelOpen: true) }
            if closed { self.updateState(channelOpen: false) }
        }
    }

    public nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        if dataChannel.label == AudioLane.label {
            audio.receive(buffer.data)
            return
        }
        let data = buffer.data
        Task { @MainActor in self.onMessage?(data) }
    }
}
