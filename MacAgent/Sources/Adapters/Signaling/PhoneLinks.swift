import AgentCore
import Foundation
import os
import RemoteKit
import RemoteKitRTC
import WebRTC

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "agent")
private let videoLog = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "video")

/// The relay server and the WebRTC sessions with the iPhones: signed messages in and out, one
/// session per iPhone. It doesn't decide anything: who may talk is decided by the core.
@MainActor
final class PhoneLinks: SessionDirectory {
    private(set) var serverState: SignalingClient.State = .disconnected {
        didSet { onChange?() }
    }

    /// iPhones with a live WebRTC connection.
    private(set) var connectedPhones: Set<String> = [] {
        didSet { if connectedPhones != oldValue { onChange?() } }
    }

    /// Server state or connected iPhones changed.
    var onChange: (() -> Void)?
    /// A verified signaling message from an iPhone, with the key that signed it.
    var onSignal: ((SignalBody, Data) -> Void)?
    /// A message on an iPhone's control channel.
    var onControl: ((Data, PeerSession, String) -> Void)?
    /// A session ended: whatever it was sharing must stop. `closedHere` when the agent closed it
    /// (replaced, revoked, gone from the server) rather than the connection failing or closing.
    var onSessionEnded: ((_ phoneID: String, _ closedHere: Bool) -> Void)?

    /// An iPhone's screen broadcast is live (its track) or over (nil), by the iPhone's id.
    var onCast: ((_ owner: String, _ track: RTCVideoTrack?) -> Void)?

    private var signaling: SignalingClient?
    private var verifier: EnvelopeVerifier?
    private var sessions: [String: PeerLink] = [:]
    /// Screen broadcasts from the iPhones, by the broadcast's id, with the iPhone they belong to.
    private(set) var casts: [String: (link: PeerLink, owner: String)] = [:]

    func session(for phoneID: String) -> PeerSession? {
        sessions[phoneID]
    }

    // MARK: - Relay server

    func connect(server: URL, identity: DeviceIdentity, room: RoomAccess) {
        signaling?.stop()
        verifier = EnvelopeVerifier(myID: identity.deviceID)
        let client = SignalingClient(server: server, room: identity.deviceID, identity: identity, role: .mac)
        client.onState = { [weak self] state in self?.serverState = state }
        client.onInbound = { [weak self] inbound in self?.handle(inbound) }
        signaling = client
        configureRoom(room)
        client.start()
    }

    /// Tells the server which iPhones may enter this Mac's room and, if a pairing is
    /// open, with which room password. The client repeats it on reconnect.
    func configureRoom(_ room: RoomAccess) {
        signaling?.configureRoom(SignalingClient.RoomConfig(
            allowed: room.allowed, pairingPass: room.pairingPass, pairingUntil: room.pairingUntil
        ))
    }

    func reply(_ message: SignalMessage, to phoneID: String) {
        do {
            try signaling?.send(message, to: phoneID)
        } catch {
            log.error("No se pudo responder: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func handle(_ inbound: SignalingClient.Inbound) {
        switch inbound {
        case .signal(let envelope):
            guard let verifier, let signaling else { return }
            do {
                // Using the server's time: a skewed clock on the Mac doesn't break anything.
                let body = try verifier.open(envelope, now: signaling.now)
                onSignal?(body, envelope.key)
            } catch {
                log.warning("Mensaje descartado: \(error.localizedDescription, privacy: .public)")
            }
        case .presence(let peer, let online):
            // If the iPhone loses the signaling server but the direct connection is still alive
            // (network change, flaky 4G), we don't cut it: WebRTC reports it if it really drops.
            if let peer, !online, !connectedPhones.contains(peer), casts[peer]?.link.state != .connected { closeSession(with: peer) }
        case .error(let code, let peer):
            log.info("Servidor: \(code, privacy: .public) \(peer ?? "", privacy: .public)")
        }
    }

    // MARK: - WebRTC sessions

    /// A new offer: any previous session with that iPhone is replaced.
    func openSession(for phoneID: String) {
        closeSession(with: phoneID)
        sessions[phoneID] = makeSession(for: phoneID)
    }

    /// Negotiation messages for the iPhone's current session (if any).
    func negotiate(_ message: SignalMessage, from phoneID: String) async {
        guard let link = sessions[phoneID] else { return }
        do {
            try await link.handle(message)
        } catch {
            log.error("Error en la negociación: \(error.localizedDescription, privacy: .public)")
            // If another offer arrived in the meantime, that new session is left alone.
            if sessions[phoneID] === link { closeSession(with: phoneID) }
        }
    }

    func closeSession(with phoneID: String) {
        if casts[phoneID] != nil {
            closeCast(phoneID)
            return
        }
        onSessionEnded?(phoneID, true)
        sessions.removeValue(forKey: phoneID)?.close()
        connectedPhones.remove(phoneID)
    }

    private func makeSession(for phoneID: String) -> PeerLink {
        let link = PeerLink(role: .answerer)
        link.onSignal = { [weak self] message in self?.reply(message, to: phoneID) }
        link.onMessage = { [weak self, weak link] data in
            guard let self, let link else { return }
            onControl?(data, link, phoneID)
        }
        link.onState = { [weak self, weak link] state in
            // Events from a session that was replaced or deliberately closed don't count.
            guard let self, let link, sessions[phoneID] === link else { return }
            switch state {
            case .connected:
                connectedPhones.insert(phoneID)
            case .disconnected:
                connectedPhones.remove(phoneID)
            case .failed, .closed:
                onSessionEnded?(phoneID, false)
                connectedPhones.remove(phoneID)
                sessions[phoneID] = nil
                link.close()
            default:
                break
            }
        }
        return link
    }
}

// MARK: - Screen broadcasts (iPhone → Mac)

extension PhoneLinks {
    /// A paired iPhone's broadcast offers its screen: it only carries video to the Mac.
    func openCast(_ casterID: String, owner: String) {
        closeCast(casterID)
        let link = PeerLink(role: .answerer, media: .phoneScreen)
        link.onSignal = { [weak self] message in self?.reply(message, to: casterID) }
        // The broadcast only reports how it's sending, for the log; nothing else is accepted.
        link.onMessage = { data in
            guard data.count <= 600, let text = String(bytes: data, encoding: .utf8),
                  text.hasPrefix(ScreenCaster.statsPrefix) else { return }
            videoLog.info("\(String(text.dropFirst(ScreenCaster.statsPrefix.count)), privacy: .public)")
        }
        link.onState = { [weak self, weak link] state in
            guard let self, let link, casts[casterID]?.link === link else { return }
            switch state {
            case .connected:
                onCast?(owner, link.remoteVideoTrack)
                Self.report(link)
            case .failed, .closed:
                closeCast(casterID)
            default:
                break
            }
        }
        casts[casterID] = (link, owner)
    }

    func negotiateCast(_ message: SignalMessage, from casterID: String) async {
        guard let link = casts[casterID]?.link else { return }
        do {
            try await link.handle(message)
        } catch {
            log.error("Error en la emisión del iPhone: \(error.localizedDescription, privacy: .public)")
            if casts[casterID]?.link === link { closeCast(casterID) }
        }
    }

    /// Every 5 s while it lasts, what really arrives (Console → subsystem
    /// com.joseojalvo.macremote.agent, category «video»): the end-to-end frame rate and smoothness.
    private static func report(_ link: PeerLink) {
        Task { [weak link] in
            while let current = link, current.state == .connected {
                if let video = await current.videoStats()?.inbound, video.framesDecoded > 0 {
                    let fps = Int(video.framesPerSecond.rounded())
                    let jitter = Int(video.averageJitterBufferMs.rounded())
                    let decode = String(format: "%.1f", video.averageDecodeMs)
                    videoLog.info("""
                    Mac receives: \(fps) fps, \(video.width)x\(video.height), decoded \(video.framesDecoded), \
                    dropped \(video.framesDropped), freezes \(video.freezes), lost \(video.packetsLost), \
                    jitter buffer \(jitter) ms, decode \(decode, privacy: .public) ms
                    """)
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func closeCast(_ casterID: String) {
        guard let cast = casts.removeValue(forKey: casterID) else { return }
        cast.link.onState = nil
        cast.link.close()
        onCast?(cast.owner, nil)
    }
}

// MARK: - The core's view of a WebRTC session

extension PeerLink: @retroactive PeerSession {
    public func send(_ frame: ControlFrame) {
        guard let data = try? frame.encoded() else { return }
        try? send(data)
    }

    public func openScreenSink() -> ScreenSink? {
        makeScreenSink()
    }

    public var audioChannel: AudioChannel { audio }
}

extension ScreenFrameSink: @retroactive ScreenSink {}

extension AudioLane: @retroactive AudioChannel {}
