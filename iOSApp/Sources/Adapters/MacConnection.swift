import Foundation
import PhoneCore
import RemoteKit
import RemoteKitRTC
import UIKit

/// Live connection to a paired Mac: signaling server + WebRTC + control protocol.
/// Implements the `MacControlling`, `ScreenControlling` and `MacAudio` ports (and owns the
/// `PictureInPicture` adapter); the requests are in
/// `MacConnection+Requests.swift`.
@MainActor
final class MacConnection {
    let mac: PairedMac
    private(set) var phase: ConnectionPhase = .idle {
        didSet { if phase != oldValue { broadcast(.phase(phase)) } }
    }

    /// Changes with every new WebRTC connection: the screen view is rebuilt with it.
    private(set) var linkGeneration = 0 {
        didSet { broadcast(.link(generation: linkGeneration)) }
    }

    /// Hear the Mac and talk to it with the iPhone's microphone. Keeps going even if the iPhone locks.
    let audio = PhoneAudio()
    var hearingMac = false
    var talkingToMac = false
    var isUsingAudio: Bool { hearingMac || talkingToMac }
    /// The Mac's screen in iOS's floating window, fed by the current connection's video.
    let pictureInPicture = ScreenPictureInPicture()

    private let identity: DeviceIdentity
    private let verifier: EnvelopeVerifier
    private var signaling: SignalingClient?
    private(set) var link: PeerLink?
    private(set) var control: ControlClient?
    private var macOnline = false
    private var retryTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    /// The Mac said it no longer recognizes this iPhone: we stop retrying.
    private(set) var isRevoked = false
    private var listeners: [UUID: AsyncStream<MacUpdate>.Continuation] = [:]

    init(mac: PairedMac, identity: DeviceIdentity) {
        self.mac = mac
        self.identity = identity
        self.verifier = EnvelopeVerifier(myID: identity.deviceID)
    }

    func start() {
        guard signaling == nil else { return }
        phase = .reachingServer
        let client = SignalingClient(server: mac.server, room: mac.id, identity: identity, role: .phone)
        client.onState = { [weak self] state in
            guard let self else { return }
            if state != .connected, self.phase != .connected { self.phase = .reachingServer }
        }
        client.onInbound = { [weak self] inbound in self?.handle(inbound) }
        signaling = client
        client.start()
    }

    func stop() {
        pictureInPicture.stop()
        audio.stopAll()
        hearingMac = false
        talkingToMac = false
        retryTask?.cancel()
        if link != nil { try? signaling?.send(.bye, to: mac.id) }
        closePeer()
        signaling?.onInbound = nil
        signaling?.stop()
        signaling = nil
        phase = .idle
    }

    // MARK: - Updates

    func updates() -> AsyncStream<MacUpdate> {
        let id = UUID()
        return AsyncStream { continuation in
            continuation.yield(.phase(phase))
            continuation.yield(.link(generation: linkGeneration))
            listeners[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.listeners[id] = nil }
            }
        }
    }

    func broadcast(_ update: MacUpdate) {
        listeners.values.forEach { $0.yield(update) }
    }

    /// A new view that draws the screen over the current connection.
    func makeScreenView() -> RemoteScreenView? {
        link?.makeRemoteScreenView()
    }

    /// Tells the Mac this iPhone is forgetting it, so it revokes its access.
    /// Only arrives if the Mac is connected to the signaling server at that moment.
    func unpair() {
        try? signaling?.send(.unpair, to: mac.id)
        forgetScreenBroadcast()
    }

    // MARK: - Signaling

    private func handle(_ inbound: SignalingClient.Inbound) {
        switch inbound {
        case .presence(let peer, let online):
            guard peer == nil || peer == mac.id else { return }
            presence(online)

        case .signal(let envelope):
            // We only accept messages signed by the Mac we paired with.
            guard envelope.key == mac.publicKey, let signaling,
                  let body = try? verifier.open(envelope, now: signaling.now) else { return }
            if case .pairRejected(let reason) = body.message {
                revoked(reason)
                return
            }
            Task {
                do {
                    try await link?.handle(body.message)
                } catch {
                    self.peerFailed()
                }
            }

        case .error(let code, _):
            if code == "not-paired" {
                // The server only lets in iPhones the Mac has paired.
                revoked(L("Este Mac ya no reconoce este iPhone. Vuelve a emparejarlo."))
            } else if code == "peer-offline", phase != .connected {
                closePeer()
                phase = .macOffline
            }
        }
    }

    private func presence(_ online: Bool) {
        let wasOnline = macOnline
        macOnline = online
        if online, !isRevoked {
            if link == nil {
                connectPeer()
            } else if !wasOnline, phase == .connected {
                // The Mac has come back to the signaling server with the direct connection still open:
                // it may be a network drop on its side (the connection is still valid) or the agent
                // may have restarted (no longer valid). We check instead of waiting for WebRTC.
                Task { await self.checkLinkStillAlive() }
            }
        } else if phase != .connected {
            // With the direct connection open, losing the signaling server doesn't matter.
            closePeer()
            phase = .macOffline
        }
    }

    /// The Mac no longer trusts this iPhone: we stop retrying until it's paired again.
    private func revoked(_ reason: String) {
        isRevoked = true
        retryTask?.cancel()
        closePeer()
        signaling?.onInbound = nil
        signaling?.stop()
        signaling = nil
        phase = .failed(reason)
    }

    private func checkLinkStillAlive() async {
        guard let control else { return }
        do {
            if case .status(let status) = try await control.request(.status, timeout: .seconds(4)) { broadcast(.status(status)) }
        } catch {
            peerFailed()
        }
    }

    // MARK: - WebRTC

    private func connectPeer() {
        closePeer()
        phase = .connecting

        let link = PeerLink(role: .offerer)
        let control = ControlClient { [weak link] data in
            guard let link else { throw RemoteError.notConnected }
            try link.send(data)
        }
        control.onEvent = { [weak self] event in self?.received(event) }

        link.onSignal = { [weak self] message in
            guard let self else { return }
            try? self.signaling?.send(message, to: self.mac.id)
        }
        link.onMessage = { [weak control] data in control?.receive(data) }
        link.onState = { [weak self] state in self?.linkChanged(state) }

        self.link = link
        self.control = control
        pictureInPicture.attach(link)
        linkGeneration += 1
        // If the Mac doesn't reply (lost response, clock skew, Mac asleep with the
        // socket still open) we don't stay on «Conectando…» (Connecting…) forever.
        startWatchdog(seconds: 15)

        Task {
            do {
                try await link.start()
            } catch {
                self.peerFailed()
            }
        }
    }

    private func received(_ event: ControlEvent) {
        switch event {
        case .statusChanged(let status):
            broadcast(.status(status))
        case .screenStopped(let reason):
            broadcast(.screenStopped(reason: reason))
        case .macSoundStopped(let reason):
            hearingMac = false
            try? audio.set(hearing: false, talking: talkingToMac)
            broadcast(.macSoundStopped(reason: reason))
        case .clipboardChanged(let text):
            UIPasteboard.general.string = text
            broadcast(.copiedFromMac(text))
        case .screenChanged(let info, let note):
            broadcast(.screenChanged(info, note: note))
        }
    }

    private func linkChanged(_ state: PeerLink.State) {
        switch state {
        case .connected:
            watchdog?.cancel()
            phase = .connected
            Task {
                await refresh()
                await resumeAudio()
                await prepareScreenBroadcast()
            }
        case .failed, .closed:
            // closed only arrives if the Mac closed it (when we close it we remove onState).
            peerFailed()
        case .disconnected:
            // On 4G it's usually a drop of a few seconds: we allow some slack before cutting
            // (and losing the response to an action still running on the Mac).
            startWatchdog(seconds: 5)
        default:
            break
        }
    }

    private func startWatchdog(seconds: Int) {
        watchdog?.cancel()
        let current = link
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.link === current, current?.state != .connected else { return }
            self.peerFailed()
        }
    }

    private func peerFailed() {
        closePeer()
        guard signaling != nil else { return }
        phase = macOnline ? .connecting : .macOffline
        guard macOnline else { return }
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.macOnline, self.link == nil else { return }
            self.connectPeer()
        }
    }

    private func closePeer() {
        watchdog?.cancel()
        control?.cancelAll()
        control = nil
        pictureInPicture.attach(nil)
        link?.onState = nil
        link?.close()
        link = nil
    }
}
