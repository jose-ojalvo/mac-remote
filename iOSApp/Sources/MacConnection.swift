import AVFoundation
import Foundation
import Observation
import UIKit
import RemoteKit
import RemoteKitRTC

/// Live connection to a paired Mac: signaling server + WebRTC + control protocol.
@MainActor
@Observable
final class MacConnection {
    enum Phase: Equatable {
        case idle
        case reachingServer
        case macOffline
        case connecting
        case connected
        case failed(String)

        var label: String {
            switch self {
            case .idle: L("Sin conectar")
            case .reachingServer: L("Buscando el servidor…")
            case .macOffline: L("Mac no disponible")
            case .connecting: L("Conectando…")
            case .connected: L("Conectado")
            case .failed(let message): message
            }
        }
    }

    let mac: PairedMac
    private(set) var phase: Phase = .idle
    private(set) var status: MacStatus?
    private(set) var actions: [QuickAction] = []
    /// Changes with every new WebRTC connection: the screen view is rebuilt with it.
    private(set) var linkGeneration = 0
    /// The Mac stopped sharing the screen on its own (and why).
    private(set) var screenStoppedReason: String?
    /// The Mac changed displays (lid closed, monitor…): the one shown now and why.
    private(set) var screenChange: (info: ScreenInfo, note: String?, serial: Int)?
    /// The last thing copied on the Mac (already in the iPhone's clipboard).
    private(set) var copiedFromMac: (text: String, serial: Int)?

    /// Hear the Mac and talk to it with the iPhone's microphone. Keeps going even if the iPhone locks.
    private let audio = PhoneAudio()
    private(set) var hearingMac = false
    private(set) var talkingToMac = false
    /// Why the audio dropped or didn't start.
    private(set) var audioProblem: String?
    var isUsingAudio: Bool { hearingMac || talkingToMac }
    var audioRoute: String { audio.routeName }

    private let identity: DeviceIdentity
    private let verifier: EnvelopeVerifier
    private var signaling: SignalingClient?
    private var link: PeerLink?
    private var control: ControlClient?
    private var macOnline = false
    private var retryTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    /// The Mac said it no longer recognizes this iPhone: we stop retrying.
    private(set) var isRevoked = false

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

    // MARK: - Commands

    func refresh() async {
        guard let control else { return }
        _ = try? await control.request(.setLanguage(Localization.language.resolvedCode))
        if case .status(let status)? = try? await control.request(.status) { self.status = status }
        if case .actions(let actions)? = try? await control.request(.listActions) { self.actions = actions }
    }

    func run(_ action: QuickAction) async throws -> ActionResult {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.runAction(id: action.id), timeout: .seconds(90))
        guard case .actionResult(let result) = response else { throw RemoteError.remote(L("Respuesta inesperada del Mac.")) }
        return result
    }

    /// Puts the text on the Mac's clipboard and pastes it wherever the cursor is.
    func pasteOnMac(_ text: String) async throws {
        guard text.utf8.count <= Clipboard.maxBytes else {
            throw RemoteError.remote(L("Es demasiado texto para pegarlo de una vez (máximo 64 KB)."))
        }
        try await requestOK(.setClipboard(text, paste: true))
    }

    /// Details for disk, CPU, memory or battery.
    func run(_ tool: MacTool) async throws -> ActionResult {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.macTool(tool), timeout: .seconds(90))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .actionResult(let result) = response else { throw RemoteError.remote(L("Actualiza Mac Remote en el Mac.")) }
        return result
    }

    /// The Mac's trash folders, one per volume.
    func trashes() async throws -> [Trash] {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.trashes, timeout: .seconds(60))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .trashes(let trashes) = response else { throw RemoteError.remote(L("Actualiza Mac Remote en el Mac.")) }
        return trashes
    }

    /// Empties a volume's trash and reports how much was freed.
    func emptyTrash(_ trash: Trash) async throws -> TrashEmptied {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.emptyTrash(volume: trash.volume), timeout: .seconds(120))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .trashEmptied(let result) = response else { throw RemoteError.remote(L("Actualiza Mac Remote en el Mac.")) }
        return result
    }

    // MARK: - Screen

    func screenPermissions() async throws -> ScreenPermissions {
        guard let control else { throw RemoteError.notConnected }
        guard case .permissions(let permissions) = try await control.request(.screenPermissions) else {
            throw RemoteError.remote(L("Actualiza Mac Remote en el Mac."))
        }
        return permissions
    }

    func showPermissionsAssistant() async throws {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.showPermissionsAssistant)
        if case .failure(let message) = response { throw RemoteError.remote(message) }
    }

    /// nil: the one already shown, or the main one.
    func startScreen(displayID: UInt32? = nil) async throws -> ScreenInfo {
        guard let control else { throw RemoteError.notConnected }
        screenStoppedReason = nil
        let response = try await control.request(.startScreen(displayID: displayID), timeout: .seconds(20))
        guard case .screen(let info) = response else { throw RemoteError.remote(L("Respuesta inesperada del Mac.")) }
        return info
    }

    func stopScreen() {
        guard let control else { return }
        Task { _ = try? await control.request(.stopScreen, timeout: .seconds(5)) }
    }

    // MARK: - Audio

    func setHearing(_ on: Bool) async {
        audioProblem = nil
        do {
            if on, let link { audio.attach(link.audio) }
            try await requestOK(.setMacSound(on))
            hearingMac = on
            try audio.set(hearing: hearingMac, talking: talkingToMac)
        } catch {
            hearingMac = false
            try? audio.set(hearing: false, talking: talkingToMac)
            if on { audioProblem = error.localizedDescription }
        }
    }

    func setTalking(_ on: Bool) async {
        audioProblem = nil
        if on {
            guard await AVAudioApplication.requestRecordPermission() else {
                audioProblem = L("Mac Remote no tiene permiso para usar el micrófono. Actívalo en Ajustes → Mac Remote.")
                return
            }
        }
        do {
            if on, let link { audio.attach(link.audio) }
            try await requestOK(.setPhoneMicrophone(on))
            talkingToMac = on
            try audio.set(hearing: hearingMac, talking: talkingToMac)
        } catch {
            // If the iPhone couldn't turn on its audio, the Mac shouldn't sit waiting for voice.
            if on { try? await requestOK(.setPhoneMicrophone(false)) }
            talkingToMac = false
            try? audio.set(hearing: hearingMac, talking: false)
            if on { audioProblem = error.localizedDescription }
        }
    }

    private func requestOK(_ request: ControlRequest) async throws {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(request, timeout: .seconds(10))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
    }

    /// After reconnecting, the Mac doesn't remember what was being heard: ask it again.
    private func resumeAudio() async {
        guard isUsingAudio, let link else { return }
        audio.attach(link.audio)
        if hearingMac { try? await requestOK(.setMacSound(true)) }
        if talkingToMac { try? await requestOK(.setPhoneMicrophone(true)) }
    }

    /// A new view that draws the screen over the current connection.
    func makeScreenView() -> RemoteScreenView? {
        link?.makeRemoteScreenView()
    }

    /// Mouse and keyboard. With no connection they're lost, as in any remote desktop.
    func send(_ event: InputEvent) {
        try? control?.send(event)
    }

    func perform(_ request: ControlRequest) async throws {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(request)
        if case .status(let status) = response { self.status = status }
    }

    // MARK: - Signaling

    private func handle(_ inbound: SignalingClient.Inbound) {
        switch inbound {
        case .presence(let peer, let online):
            guard peer == nil || peer == mac.id else { return }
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

    /// Tells the Mac this iPhone is forgetting it, so it revokes its access.
    /// Only arrives if the Mac is connected to the signaling server at that moment.
    func unpair() {
        try? signaling?.send(.unpair, to: mac.id)
    }

    private func checkLinkStillAlive() async {
        guard let control else { return }
        do {
            if case .status(let status) = try await control.request(.status, timeout: .seconds(4)) { self.status = status }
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
        control.onEvent = { [weak self] event in
            switch event {
            case .statusChanged(let status): self?.status = status
            case .screenStopped(let reason): self?.screenStoppedReason = reason
            case .macSoundStopped(let reason):
                guard let self else { return }
                self.hearingMac = false
                self.audioProblem = reason
                try? self.audio.set(hearing: false, talking: self.talkingToMac)
            case .clipboardChanged(let text):
                guard let self else { return }
                UIPasteboard.general.string = text
                self.copiedFromMac = (text, (self.copiedFromMac?.serial ?? 0) + 1)
            case .screenChanged(let info, let note):
                guard let self else { return }
                self.screenChange = (info, note, (self.screenChange?.serial ?? 0) + 1)
            }
        }

        link.onSignal = { [weak self] message in
            guard let self else { return }
            try? self.signaling?.send(message, to: self.mac.id)
        }
        link.onMessage = { [weak control] data in control?.receive(data) }
        link.onState = { [weak self] state in
            guard let self else { return }
            switch state {
            case .connected:
                self.watchdog?.cancel()
                self.phase = .connected
                Task {
                    await self.refresh()
                    await self.resumeAudio()
                }
            case .failed, .closed:
                // closed only arrives if the Mac closed it (when we close it we remove onState).
                self.peerFailed()
            case .disconnected:
                // On 4G it's usually a drop of a few seconds: we allow some slack before cutting
                // (and losing the response to an action still running on the Mac).
                self.startWatchdog(seconds: 5)
            default:
                break
            }
        }

        self.link = link
        self.control = control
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
        link?.onState = nil
        link?.close()
        link = nil
    }
}
