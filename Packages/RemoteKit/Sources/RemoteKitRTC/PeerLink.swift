import Foundation
import RemoteKit
import WebRTC

/// Una conexión WebRTC directa entre el iPhone y el Mac.
///
/// El iPhone hace de "offerer" y abre el canal de datos `control`; el Mac responde.
/// La oferta lleva ya una pista de vídeo de solo recepción: cuando el iPhone pide ver la
/// pantalla, el Mac empieza a mandar fotogramas por ella sin renegociar.
/// Los mensajes de negociación (SDP, candidatos ICE) salen por `onSignal` para que
/// quien la use los mande firmados por el servidor de enlace.
@MainActor
public final class PeerLink: NSObject {
    public enum Role: Sendable { case offerer, answerer }

    public enum State: Equatable, Sendable { case new, connecting, connected, disconnected, failed, closed }

    public var onSignal: ((SignalMessage) -> Void)?
    public var onState: ((State) -> Void)?
    public var onMessage: ((Data) -> Void)?

    public private(set) var state: State = .new {
        didSet { if oldValue != state { onState?(state) } }
    }

    nonisolated public static var defaultICEServers: [RTCIceServer] {
        [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478", "stun:stun.l.google.com:19302"])]
    }

    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
    }()

    private let role: Role
    private var connection: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var pendingCandidates: [RTCIceCandidate] = []
    private var hasRemoteDescription = false
    /// Offerer: la pista por la que llega la pantalla del Mac.
    public private(set) var remoteVideoTrack: RTCVideoTrack?
    /// Answerer: la fuente donde el Mac mete los fotogramas de su pantalla (nil si el
    /// iPhone es de una versión sin vídeo).
    public private(set) var screenSource: RTCVideoSource?
    private var screenSender: RTCRtpSender?
    /// Sonido del Mac y micrófono del iPhone. Se puede usar desde cualquier hilo.
    nonisolated public let audio = AudioLane()

    public init(role: Role, iceServers: [RTCIceServer] = PeerLink.defaultICEServers) {
        self.role = role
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

    /// Vídeo de la pantalla: nitidez antes que fluidez (el texto tiene que leerse).
    public static let screenMaxBitrate = 6_000_000
    public static let screenMaxFramerate = 30

    /// Answerer: engancha una pista de vídeo propia a la que ofreció el iPhone.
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

    /// Answerer: dónde meter los fotogramas de la pantalla (nil si el iPhone no ofreció vídeo).
    public func makeScreenSink() -> ScreenFrameSink? {
        screenSource.map(ScreenFrameSink.init(source:))
    }

    /// Answerer: limita bitrate y fps y prefiere bajar fps a perder resolución.
    private func tuneScreenSender() {
        guard let sender = screenSender else { return }
        let parameters = sender.parameters
        for encoding in parameters.encodings {
            encoding.maxBitrateBps = NSNumber(value: Self.screenMaxBitrate)
            encoding.maxFramerate = NSNumber(value: Self.screenMaxFramerate)
        }
        parameters.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        sender.parameters = parameters
    }

    /// Solo para el offerer: genera la oferta y la emite por `onSignal`.
    public func start() async throws {
        guard role == .offerer, let connection else { return }
        state = .connecting
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let offer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
            connection.offer(for: constraints) { description, error in
                if let description { continuation.resume(returning: description) }
                else { continuation.resume(throwing: error ?? RemoteError.notConnected) }
            }
        }
        try await setLocal(offer)
        onSignal?(.offer(sdp: offer.sdp))
    }

    /// Procesa un mensaje de negociación ya verificado.
    public func handle(_ message: SignalMessage) async throws {
        guard let connection else { return }
        switch message {
        case .offer(let sdp) where role == .answerer:
            state = .connecting
            try await setRemote(RTCSessionDescription(type: .offer, sdp: sdp))
            attachScreenTrack()
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let answer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
                connection.answer(for: constraints) { description, error in
                    if let description { continuation.resume(returning: description) }
                    else { continuation.resume(throwing: error ?? RemoteError.notConnected) }
                }
            }
            try await setLocal(answer)
            tuneScreenSender()
            onSignal?(.answer(sdp: answer.sdp))

        case .answer(let sdp) where role == .offerer:
            try await setRemote(RTCSessionDescription(type: .answer, sdp: sdp))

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

    /// Se puede llamar aunque ya esté cerrada (p. ej. porque cerró el otro lado): libera la conexión.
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

    // MARK: - Ayudas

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

    private func updateState(channelOpen: Bool? = nil, connectionState: RTCPeerConnectionState? = nil) {
        guard state != .closed else { return }
        if let connectionState {
            switch connectionState {
            case .failed: state = .failed
            case .disconnected: state = .disconnected
            case .closed: state = .closed
            case .connecting, .new: if state != .connected { state = .connecting }
            case .connected: if channel?.readyState == .open { state = .connected }
            @unknown default: break
            }
        }
        if channelOpen == true { state = .connected }
        // El canal solo se cierra si el otro lado cerró la conexión (un corte de red deja el
        // canal abierto y solo marca la conexión como desconectada): la sesión ha terminado.
        if channelOpen == false { state = .closed }
    }
}

// MARK: - Delegados de WebRTC (llegan en un hilo interno; saltamos al main actor)

extension PeerLink: RTCPeerConnectionDelegate {
    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated public func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let message = SignalMessage.ice(candidate: candidate.sdp, sdpMid: candidate.sdpMid, sdpMLineIndex: candidate.sdpMLineIndex)
        Task { @MainActor in self.onSignal?(message) }
    }

    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor in self.updateState(connectionState: newState) }
    }

    nonisolated public func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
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
    nonisolated public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        // El canal de audio no decide si la sesión sigue viva: eso es cosa del de control.
        guard dataChannel.label != AudioLane.label else { return }
        let open = dataChannel.readyState == .open
        let closed = dataChannel.readyState == .closed
        Task { @MainActor in
            if open { self.updateState(channelOpen: true) }
            if closed { self.updateState(channelOpen: false) }
        }
    }

    nonisolated public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        if dataChannel.label == AudioLane.label {
            audio.receive(buffer.data)
            return
        }
        let data = buffer.data
        Task { @MainActor in self.onMessage?(data) }
    }
}
