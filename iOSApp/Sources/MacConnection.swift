import AVFoundation
import Foundation
import Observation
import UIKit
import RemoteKit
import RemoteKitRTC

/// Conexión en vivo con un Mac emparejado: servidor de enlace + WebRTC + protocolo de control.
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
            case .idle: "Sin conectar"
            case .reachingServer: "Buscando el servidor…"
            case .macOffline: "Mac no disponible"
            case .connecting: "Conectando…"
            case .connected: "Conectado"
            case .failed(let message): message
            }
        }
    }

    let mac: PairedMac
    private(set) var phase: Phase = .idle
    private(set) var status: MacStatus?
    private(set) var actions: [QuickAction] = []
    /// Cambia con cada conexión WebRTC nueva: la vista de la pantalla se rehace con ella.
    private(set) var linkGeneration = 0
    /// El Mac dejó de compartir la pantalla por su cuenta (y por qué).
    private(set) var screenStoppedReason: String?
    /// El Mac cambió las pantallas (tapa cerrada, monitor…): la que se ve ahora y por qué.
    private(set) var screenChange: (info: ScreenInfo, note: String?, serial: Int)?
    /// Lo último que se copió en el Mac (ya está en el portapapeles del iPhone).
    private(set) var copiedFromMac: (text: String, serial: Int)?

    /// Oír el Mac y hablarle con el micrófono del iPhone. Sigue aunque se bloquee el iPhone.
    private let audio = PhoneAudio()
    private(set) var hearingMac = false
    private(set) var talkingToMac = false
    /// Por qué se cortó o no arrancó el audio.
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
    /// El Mac ha dicho que ya no reconoce este iPhone: no seguimos insistiendo.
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

    // MARK: - Órdenes

    func refresh() async {
        guard let control else { return }
        if case .status(let status)? = try? await control.request(.status) { self.status = status }
        if case .actions(let actions)? = try? await control.request(.listActions) { self.actions = actions }
    }

    func run(_ action: QuickAction) async throws -> ActionResult {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.runAction(id: action.id), timeout: .seconds(90))
        guard case .actionResult(let result) = response else { throw RemoteError.remote("Respuesta inesperada del Mac.") }
        return result
    }

    /// Pone el texto en el portapapeles del Mac y lo pega donde esté el cursor.
    func pasteOnMac(_ text: String) async throws {
        guard text.utf8.count <= Clipboard.maxBytes else {
            throw RemoteError.remote("Es demasiado texto para pegarlo de una vez (máximo 64 KB).")
        }
        try await requestOK(.setClipboard(text, paste: true))
    }

    /// Detalle del disco, CPU, memoria o batería.
    func run(_ tool: MacTool) async throws -> ActionResult {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.macTool(tool), timeout: .seconds(90))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .actionResult(let result) = response else { throw RemoteError.remote("Actualiza Mac Remote en el Mac.") }
        return result
    }

    /// Las papeleras del Mac, una por volumen.
    func trashes() async throws -> [Trash] {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.trashes, timeout: .seconds(60))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .trashes(let trashes) = response else { throw RemoteError.remote("Actualiza Mac Remote en el Mac.") }
        return trashes
    }

    /// Vacía la papelera de un volumen y dice cuánto se ha liberado.
    func emptyTrash(_ trash: Trash) async throws -> TrashEmptied {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.emptyTrash(volume: trash.volume), timeout: .seconds(120))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .trashEmptied(let result) = response else { throw RemoteError.remote("Actualiza Mac Remote en el Mac.") }
        return result
    }

    // MARK: - Pantalla

    func screenPermissions() async throws -> ScreenPermissions {
        guard let control else { throw RemoteError.notConnected }
        guard case .permissions(let permissions) = try await control.request(.screenPermissions) else {
            throw RemoteError.remote("Actualiza Mac Remote en el Mac.")
        }
        return permissions
    }

    func showPermissionsAssistant() async throws {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.showPermissionsAssistant)
        if case .failure(let message) = response { throw RemoteError.remote(message) }
    }

    /// nil: la que ya se veía, o la principal.
    func startScreen(displayID: UInt32? = nil) async throws -> ScreenInfo {
        guard let control else { throw RemoteError.notConnected }
        screenStoppedReason = nil
        let response = try await control.request(.startScreen(displayID: displayID), timeout: .seconds(20))
        guard case .screen(let info) = response else { throw RemoteError.remote("Respuesta inesperada del Mac.") }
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
                audioProblem = "Mac Remote no tiene permiso para usar el micrófono. Actívalo en Ajustes → Mac Remote."
                return
            }
        }
        do {
            if on, let link { audio.attach(link.audio) }
            try await requestOK(.setPhoneMicrophone(on))
            talkingToMac = on
            try audio.set(hearing: hearingMac, talking: talkingToMac)
        } catch {
            // Si el iPhone no pudo encender su audio, el Mac no debe quedarse esperando voz.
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

    /// Tras reconectar, el Mac no recuerda qué se estaba oyendo: se le vuelve a pedir.
    private func resumeAudio() async {
        guard isUsingAudio, let link else { return }
        audio.attach(link.audio)
        if hearingMac { try? await requestOK(.setMacSound(true)) }
        if talkingToMac { try? await requestOK(.setPhoneMicrophone(true)) }
    }

    /// Una vista nueva que dibuja la pantalla por la conexión actual.
    func makeScreenView() -> RemoteScreenView? {
        link?.makeRemoteScreenView()
    }

    /// Ratón y teclado. Si no hay conexión se pierden, como en cualquier escritorio remoto.
    func send(_ event: InputEvent) {
        try? control?.send(event)
    }

    func perform(_ request: ControlRequest) async throws {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(request)
        if case .status(let status) = response { self.status = status }
    }

    // MARK: - Señalización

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
                    // El Mac ha vuelto al servidor de enlace con la conexión directa aún abierta:
                    // puede ser un corte suyo de red (la conexión sigue valiendo) o que el agente
                    // se haya reiniciado (ya no vale). Lo comprobamos en lugar de esperar a WebRTC.
                    Task { await self.checkLinkStillAlive() }
                }
            } else if phase != .connected {
                // Con la conexión directa abierta, perder el servidor de enlace no importa.
                closePeer()
                phase = .macOffline
            }

        case .signal(let envelope):
            // Solo aceptamos mensajes firmados por el Mac con el que nos emparejamos.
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
                // El servidor solo deja entrar a los iPhones que el Mac tiene emparejados.
                revoked("Este Mac ya no reconoce este iPhone. Vuelve a emparejarlo.")
            } else if code == "peer-offline", phase != .connected {
                closePeer()
                phase = .macOffline
            }
        }
    }

    /// El Mac ya no confía en este iPhone: dejamos de insistir hasta que se vuelva a emparejar.
    private func revoked(_ reason: String) {
        isRevoked = true
        retryTask?.cancel()
        closePeer()
        signaling?.onInbound = nil
        signaling?.stop()
        signaling = nil
        phase = .failed(reason)
    }

    /// Avisa al Mac de que este iPhone lo olvida, para que le retire el acceso.
    /// Solo llega si el Mac está conectado al servidor de enlace en ese momento.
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
                // closed solo llega si lo cerró el Mac (al cerrarlo nosotros quitamos onState).
                self.peerFailed()
            case .disconnected:
                // En 4G suele ser un corte de segundos: damos margen antes de cortar
                // (y perder la respuesta de una acción que siga en marcha en el Mac).
                self.startWatchdog(seconds: 5)
            default:
                break
            }
        }

        self.link = link
        self.control = control
        linkGeneration += 1
        // Si el Mac no contesta (respuesta perdida, reloj desajustado, Mac dormido con el
        // socket aún abierto) no nos quedamos en «Conectando…» para siempre.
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
