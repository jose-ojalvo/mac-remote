import AppKit
import Foundation
import Observation
import RemoteKit
import RemoteKitRTC
import os

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "agent")

/// Cerebro del agente: emparejamiento, sesiones con los iPhones y órdenes de control.
@MainActor
@Observable
final class AgentStore {
    /// Un iPhone ha presentado el token correcto y espera a que alguien lo acepte delante del Mac.
    struct PairingRequest: Equatable {
        let phoneID: String
        let key: Data
        let name: String
        let token: Data
        /// El mismo código que muestra el iPhone: si no coincide, no es tu iPhone.
        let code: String
    }

    enum PairingState: Equatable {
        case idle
        case waiting(PairingInvite, URL)
        case confirming(PairingInvite, PairingRequest)
        case paired(name: String)
        case failed(String)
    }

    /// Lo que tiene alguien delante del Mac para aceptar o rechazar un emparejamiento.
    static var confirmationTimeout: Duration { TestMode.isActive ? .seconds(8) : .seconds(120) }

    private(set) var serverState: SignalingClient.State = .disconnected
    private(set) var trustedDevices: [TrustedDevice] = TrustedDeviceStore.load()
    private(set) var connectedPhones: Set<String> = []
    private(set) var pairing: PairingState = .idle
    private(set) var keepAwake = false
    private(set) var lidClosed: LidClosedMode = .unavailable
    private(set) var startupError: String?
    /// iPhones que están viendo la pantalla ahora mismo (se enseña en el menú).
    private(set) var screenViewers: Set<String> = []
    /// iPhones que están oyendo el sonido del Mac.
    private(set) var soundListeners: Set<String> = []

    /// Quien ve, oye o habla ahora mismo a través de este Mac.
    var sharingPhones: Set<String> { screenViewers.union(soundListeners).union(microphoneUsers) }

    var sharingSummary: String {
        var parts: [String] = []
        if !screenViewers.isEmpty { parts.append("Viendo tu pantalla") }
        if !soundListeners.isEmpty { parts.append(parts.isEmpty ? "Oyendo el sonido" : "oyendo el sonido") }
        if !microphoneUsers.isEmpty { parts.append(parts.isEmpty ? "Hablando por el micrófono" : "hablando por el micrófono") }
        return parts.joined(separator: ", ")
    }

    /// iPhones cuyo micrófono hace de micrófono del Mac.
    private(set) var microphoneUsers: Set<String> = []
    var server: URL = AgentSettings.server

    let identity: DeviceIdentity?
    private let monitor = SystemMonitor()
    private let power = PowerControl()
    private let screen = ScreenStreamer()
    private let sound = SoundStreamer()
    private let microphone = MicrophoneBridge()
    private let clipboard = ClipboardBridge()
    private let input = InputInjector()
    private var signaling: SignalingClient?
    private var verifier: EnvelopeVerifier?
    private var sessions: [String: PeerLink] = [:]
    private var statusTimer: Task<Void, Never>?
    private var confirmationTimer: Task<Void, Never>?
    private var testDecisionWatcher: Task<Void, Never>?
    private var batteryGuard: Task<Void, Never>?
    private var lastAccepted: (invite: PairingInvite, phoneID: String, token: Data)?

    init() {
        do {
            identity = try IdentityStore.loadOrCreate()
        } catch {
            identity = nil
            startupError = "No se pudo crear la identidad del Mac: \(error.localizedDescription)"
        }
        if TestMode.isActive { AgentSettings.resetForTests() }
        setKeepAwake(AgentSettings.keepAwake)
        _ = ActionRunner.load() // crea actions.json con ejemplos la primera vez
        connect()
        if TestMode.isActive { startPairing() }
        Task { await restoreLidClosed() }
        startBatteryGuard()
        screen.onStopped = { [weak self] reason, viewers in self?.screenStoppedByMac(reason, viewers: viewers) }
        screen.onDisplaysChanged = { [weak self] in self?.displaysChanged() }
        sound.onStopped = { [weak self] reason in self?.soundStoppedByMac(reason) }
        // Cerrar la tapa, conectar un monitor, cambiar de resolución…
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.displaysChanged() }
        }
        if TestMode.isActive { watchTestDisplays() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            PowerControl.turnOffLidClosedBeforeQuitting()
        }
        PermissionsAssistant.showIfReopened()
    }

    var macName: String { Host.current().localizedName ?? "Mac" }

    // MARK: - Servidor de enlace

    func connect() {
        signaling?.stop()
        guard let identity else { return }
        verifier = EnvelopeVerifier(myID: identity.deviceID)
        let client = SignalingClient(server: server, room: identity.deviceID, identity: identity, role: .mac)
        client.onState = { [weak self] state in self?.serverState = state }
        client.onInbound = { [weak self] inbound in self?.handle(inbound) }
        signaling = client
        syncRoom()
        client.start()
    }

    func updateServer(_ url: URL) {
        guard url != server else { return }
        server = url
        AgentSettings.server = url
        connect()
    }

    /// Le dice al servidor qué iPhones pueden entrar en la sala de este Mac y, si hay un
    /// emparejamiento abierto, con qué contraseña de sala. El cliente lo repite al reconectar.
    private func syncRoom() {
        // El servidor admite hasta 64: si hubiera más, los más recientes.
        var config = SignalingClient.RoomConfig(allowed: trustedDevices.suffix(64).map(\.id))
        switch pairing {
        case .waiting(let invite, _), .confirming(let invite, _):
            config.pairingPass = invite.roomPass
            config.pairingUntil = invite.expires
        default:
            break
        }
        signaling?.configureRoom(config)
    }

    private func handle(_ inbound: SignalingClient.Inbound) {
        switch inbound {
        case .signal(let envelope):
            guard let verifier, let signaling else { return }
            do {
                // Con la hora del servidor: un reloj desajustado en el Mac no rompe nada.
                let body = try verifier.open(envelope, now: signaling.now)
                Task { await self.handle(body, key: envelope.key) }
            } catch {
                log.warning("Mensaje descartado: \(error.localizedDescription, privacy: .public)")
            }
        case .presence(let peer, let online):
            // Si el iPhone pierde el servidor de enlace pero la conexión directa sigue viva
            // (cambio de red, 4G inestable), no la cortamos: WebRTC avisa si de verdad cae.
            if let peer, !online, !connectedPhones.contains(peer) { closeSession(with: peer) }
        case .error(let code, let peer):
            log.info("Servidor: \(code, privacy: .public) \(peer ?? "", privacy: .public)")
        }
    }

    private func handle(_ body: SignalBody, key: Data) async {
        let phoneID = body.from

        if case .pairRequest(let token, let phoneName) = body.message {
            receivedPairRequest(phoneID: phoneID, key: key, token: token, phoneName: phoneName)
            return
        }

        // A partir de aquí solo hablan iPhones emparejados.
        guard trustedDevices.contains(where: { $0.id == phoneID }) else {
            log.warning("Ignorado: \(phoneID, privacy: .public) no está emparejado")
            // Solo a las ofertas: así un iPhone revocado sabe que tiene que volver a emparejarse
            // en lugar de quedarse esperando, sin que cualquier mensaje genere una respuesta.
            if case .offer = body.message {
                reply(.pairRejected(reason: "Este Mac ya no reconoce este iPhone. Vuelve a emparejarlo."), to: phoneID)
            }
            return
        }

        if case .unpair = body.message {
            log.info("El iPhone \(phoneID, privacy: .public) ha olvidado este Mac")
            removeTrust(phoneID)
            return
        }

        if case .offer = body.message {
            closeSession(with: phoneID)
            let link = makeSession(for: phoneID)
            sessions[phoneID] = link
            markSeen(phoneID)
        }

        guard let link = sessions[phoneID] else { return }
        do {
            try await link.handle(body.message)
        } catch {
            log.error("Error en la negociación: \(error.localizedDescription, privacy: .public)")
            // Si mientras tanto llegó otra oferta, esa sesión nueva no se toca.
            if sessions[phoneID] === link { closeSession(with: phoneID) }
        }
    }

    // MARK: - Emparejamiento

    func startPairing() {
        guard let identity else { return }
        if case .confirming = pairing { answerPairing(allow: false) }
        let invite = PairingInvite(
            server: server, macKey: identity.publicKey, macName: macName,
            token: RandomBytes.make(16), expires: .now.addingTimeInterval(5 * 60)
        )
        do {
            let link = try invite.link()
            pairing = .waiting(invite, link)
            syncRoom()
            #if DEBUG
            // Solo en desarrollo: permite emparejar el simulador sin cámara ni portapapeles.
            FileHandle.standardError.write(Data("PAIRING_LINK \(link.absoluteString)\n".utf8))
            if TestMode.isActive { try? Data(link.absoluteString.utf8).write(to: AgentPaths.pairingLink, options: .atomic) }
            #endif
        } catch {
            pairing = .failed(error.localizedDescription)
            syncRoom()
        }
    }

    func cancelPairing() {
        if case .confirming = pairing {
            answerPairing(allow: false)
            return
        }
        pairing = .idle
        syncRoom()
    }

    private func receivedPairRequest(phoneID: String, key: Data, token: Data, phoneName: String) {
        // Si la respuesta se perdió (4G, app suspendida) y el mismo iPhone repite el mismo
        // token antes de que caduque, le confirmamos otra vez en lugar de rechazarlo.
        if let accepted = lastAccepted, accepted.phoneID == phoneID, accepted.token == token,
           !accepted.invite.isExpired(), trustedDevices.contains(where: { $0.id == phoneID }) {
            reply(.pairAccepted(macName: macName), to: phoneID)
            return
        }
        if case .confirming(_, let request) = pairing {
            if request.phoneID == phoneID, request.token == token {
                reply(.pairPending, to: phoneID)
            } else {
                reply(.pairRejected(reason: "El Mac ya está confirmando otro emparejamiento. Si no es el tuyo, recházalo en el Mac y genera un código nuevo."), to: phoneID)
            }
            return
        }
        guard case .waiting(let invite, _) = pairing else {
            reply(.pairRejected(reason: "El Mac no está esperando un emparejamiento."), to: phoneID)
            return
        }
        guard !invite.isExpired() else {
            pairing = .failed("La invitación caducó.")
            // Primero la respuesta: al cerrar la sala, el servidor echa al iPhone sin emparejar.
            reply(.pairRejected(reason: "La invitación ha caducado."), to: phoneID)
            syncRoom()
            if TestMode.isActive { startPairing() }
            return
        }
        guard token == invite.token, let identity else {
            reply(.pairRejected(reason: "Código de emparejamiento incorrecto."), to: phoneID)
            return
        }

        // El token solo demuestra que quien pide tiene el QR. Quien está delante del Mac decide:
        // así no basta con haber copiado el enlace.
        let request = PairingRequest(
            phoneID: phoneID, key: key, name: String(phoneName.prefix(60)), token: token,
            code: PairingCode.make(macKey: identity.publicKey, phoneKey: key, token: token)
        )
        pairing = .confirming(invite, request)
        reply(.pairPending, to: phoneID)
        askForConfirmation(request)
    }

    private func askForConfirmation(_ request: PairingRequest) {
        confirmationTimer?.cancel()
        confirmationTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.confirmationTimeout)
            guard !Task.isCancelled, let self, case .confirming(_, let pending) = self.pairing, pending == request else { return }
            self.answerPairing(allow: false, reason: "No se confirmó en el Mac a tiempo.")
        }
        if TestMode.isActive {
            watchTestDecision(for: request)
        } else {
            NSApp.activate()
            NSApp.requestUserAttention(.criticalRequest)
        }
    }

    /// Lo llama la ventana de emparejamiento (o, en pruebas, el fichero pairing-decision).
    func answerPairing(allow: Bool, reason: String = "Se rechazó en el Mac.") {
        guard case .confirming(let invite, let request) = pairing else { return }
        confirmationTimer?.cancel()
        testDecisionWatcher?.cancel()
        if TestMode.isActive { try? FileManager.default.removeItem(at: AgentPaths.pairingRequest) }

        if allow, !invite.isExpired() {
            trustedDevices.removeAll { $0.id == request.phoneID }
            trustedDevices.append(TrustedDevice(publicKey: request.key, name: request.name, pairedAt: .now, lastSeen: .now))
            TrustedDeviceStore.save(trustedDevices)
            pairing = .paired(name: request.name)
            lastAccepted = (invite, request.phoneID, request.token)
            // Primero la sala (el iPhone ya puede entrar como emparejado) y después la respuesta.
            syncRoom()
            reply(.pairAccepted(macName: macName), to: request.phoneID)
            log.info("Emparejado \(request.name, privacy: .public)")
        } else {
            // La invitación se descarta: si alguien tenía el enlace, ya no le sirve.
            let message = allow ? "La invitación ha caducado." : reason
            pairing = .failed(allow ? "La invitación caducó." : "Emparejamiento rechazado. Genera un código nuevo si quieres volver a intentarlo.")
            // Al revés que al aceptar: primero la respuesta y después se cierra la sala
            // (el servidor echa al iPhone sin emparejar y ya no le llegaría el motivo).
            reply(.pairRejected(reason: message), to: request.phoneID)
            syncRoom()
        }
        // En pruebas dejamos otra invitación lista para el siguiente emparejamiento.
        if TestMode.isActive { startPairing() }
    }

    /// Modo de pruebas: publica la solicitud en pairing-request.json y espera la decisión
    /// ("allow" o "deny") en el fichero pairing-decision.
    private func watchTestDecision(for request: PairingRequest) {
        let summary: [String: String] = ["phone": request.phoneID, "name": request.name, "code": request.code]
        try? JSONSerialization.data(withJSONObject: summary).write(to: AgentPaths.pairingRequest, options: .atomic)
        testDecisionWatcher?.cancel()
        testDecisionWatcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let text = try? String(contentsOf: AgentPaths.pairingDecision, encoding: .utf8) else { continue }
                try? FileManager.default.removeItem(at: AgentPaths.pairingDecision)
                self?.answerPairing(allow: text.trimmingCharacters(in: .whitespacesAndNewlines) == "allow")
                return
            }
        }
    }

    func revoke(_ device: TrustedDevice) {
        removeTrust(device.id)
    }

    private func removeTrust(_ phoneID: String) {
        trustedDevices.removeAll { $0.id == phoneID }
        TrustedDeviceStore.save(trustedDevices)
        syncRoom() // el servidor le echa de la sala en ese momento
        closeSession(with: phoneID)
    }

    private func markSeen(_ phoneID: String) {
        guard let index = trustedDevices.firstIndex(where: { $0.id == phoneID }) else { return }
        trustedDevices[index].lastSeen = .now
        TrustedDeviceStore.save(trustedDevices)
    }

    private func reply(_ message: SignalMessage, to phoneID: String) {
        do {
            try signaling?.send(message, to: phoneID)
        } catch {
            log.error("No se pudo responder: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Sesiones WebRTC

    private func makeSession(for phoneID: String) -> PeerLink {
        let link = PeerLink(role: .answerer)
        link.onSignal = { [weak self] message in self?.reply(message, to: phoneID) }
        link.onMessage = { [weak self, weak link] data in
            guard let self, let link else { return }
            Task { await self.handleControl(data, from: link, phoneID: phoneID) }
        }
        link.onState = { [weak self, weak link] state in
            // Los avisos de una sesión ya sustituida o cerrada a propósito no cuentan.
            guard let self, let link, self.sessions[phoneID] === link else { return }
            switch state {
            case .connected:
                self.connectedPhones.insert(phoneID)
            case .disconnected:
                self.connectedPhones.remove(phoneID)
            case .failed, .closed:
                self.stopMedia(for: phoneID)
                self.connectedPhones.remove(phoneID)
                self.sessions[phoneID] = nil
                link.close()
            default:
                break
            }
            self.updateStatusTimer()
        }
        return link
    }

    private func closeSession(with phoneID: String) {
        stopMedia(for: phoneID)
        sessions.removeValue(forKey: phoneID)?.close()
        connectedPhones.remove(phoneID)
        updateStatusTimer()
    }

    // MARK: - Control

    private func handleControl(_ data: Data, from link: PeerLink, phoneID: String) async {
        switch try? ControlFrame(data: data) {
        case .request(let id, let request)?:
            let response = await perform(request, from: phoneID, link: link)
            try? link.send(ControlFrame.response(id: id, response).encoded())
        case .input(let event)?:
            // Solo quien está viendo la pantalla puede mover el ratón o escribir.
            guard screenViewers.contains(phoneID), sessions[phoneID] === link,
                  let frame = screen.displayFrame(for: phoneID) else { return }
            input.handle(event.sanitized, on: frame)
        default:
            break
        }
    }

    // MARK: - Pantalla

    private func startScreen(for phoneID: String, link: PeerLink, displayID: UInt32?) async throws -> ScreenInfo {
        // Si falta algún permiso, el asistente espera delante del Mac a quien vaya a darlo.
        if !PermissionsAssistant.current.allGranted { PermissionsAssistant.show() }
        guard let sink = link.makeScreenSink() else {
            throw NSError(domain: "AgentStore", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Actualiza la app del iPhone para ver la pantalla.",
            ])
        }
        power.wakeDisplay()
        let info = try await screen.start(for: phoneID, sink: sink, displayID: displayID)
        // La sesión pudo cerrarse mientras arrancaba la captura.
        guard sessions[phoneID] === link else {
            screen.stop(for: phoneID)
            throw RemoteError.notConnected
        }
        screenViewers.insert(phoneID)
        startClipboard()
        return info
    }

    /// La sesión terminó: nada de lo que compartía con ese iPhone sigue en marcha.
    private func stopMedia(for phoneID: String) {
        stopScreen(for: phoneID)
        stopSound(for: phoneID)
        stopMicrophone(for: phoneID)
    }

    private func stopMicrophone(for phoneID: String) {
        guard microphoneUsers.remove(phoneID) != nil else { return }
        microphone.stop(for: phoneID)
    }

    private func stopSound(for phoneID: String) {
        guard soundListeners.remove(phoneID) != nil else { return }
        sound.stop(for: phoneID)
    }

    private func soundStoppedByMac(_ reason: String) {
        let listeners = soundListeners
        soundListeners.removeAll()
        sound.stopAll()
        for phoneID in listeners {
            if let frame = try? ControlFrame.event(.macSoundStopped(reason: reason)).encoded() {
                try? sessions[phoneID]?.send(frame)
            }
        }
    }

    private func stopScreen(for phoneID: String) {
        guard screenViewers.remove(phoneID) != nil else { return }
        screen.stop(for: phoneID)
        if screenViewers.isEmpty {
            input.releaseAll()
            clipboard.stop()
        }
    }

    /// Mientras alguien ve la pantalla, lo que se copia en el Mac le llega al iPhone.
    private func startClipboard() {
        clipboard.onCopy = { [weak self] text in
            guard let self, let frame = try? ControlFrame.event(.clipboardChanged(text)).encoded() else { return }
            for phoneID in self.screenViewers { try? self.sessions[phoneID]?.send(frame) }
            InputInjector.recordForTests("clipboard to phone")
        }
        clipboard.start()
    }

    /// Desde el menú del Mac: corta a todos los que estén viendo la pantalla.
    func stopSharingScreen() {
        screenStoppedByMac("Se dejó de compartir la pantalla desde el Mac.", viewers: screenViewers)
        screen.stopAll()
        soundStoppedByMac("Se dejó de compartir el sonido desde el Mac.")
        for phoneID in microphoneUsers { stopMicrophone(for: phoneID) }
    }

    private func screenStoppedByMac(_ reason: String, viewers: Set<String>) {
        for phoneID in viewers {
            stopScreen(for: phoneID)
            if let frame = try? ControlFrame.event(.screenStopped(reason: reason)).encoded() {
                try? sessions[phoneID]?.send(frame)
            }
        }
    }

    /// Recoloca a quien estuviera viendo una pantalla que ya no está y manda a todos la lista nueva.
    private func displaysChanged() {
        guard !screenViewers.isEmpty else { return }
        Task {
            for (phoneID, change) in await screen.displaysChanged() {
                let event: ControlEvent
                switch change {
                case .listChanged(let info):
                    event = .screenChanged(info, note: nil)
                case .moved(let info, let from):
                    let lidNote = lidClosed == .on ? " (con la tapa cerrada, macOS la apaga)" : ""
                    event = .screenChanged(info, note: "\(from) se ha apagado\(lidNote). Ahora ves «\(info.display?.name ?? "otra pantalla")».")
                case .stopped(let reason):
                    screenViewers.remove(phoneID)
                    event = .screenStopped(reason: reason)
                }
                if let frame = try? ControlFrame.event(event).encoded() { try? sessions[phoneID]?.send(frame) }
            }
            if screenViewers.isEmpty {
                input.releaseAll()
                clipboard.stop()
            }
        }
    }

    /// En pruebas: cambiar el fichero test-displays equivale a cerrar la tapa o conectar un monitor.
    private func watchTestDisplays() {
        let file = AgentPaths.directory.appendingPathComponent("test-displays")
        Task { [weak self] in
            var last: String?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                let current = try? String(contentsOf: file, encoding: .utf8)
                if current != last {
                    last = current
                    self?.displaysChanged()
                }
            }
        }
    }

    func deviceName(_ phoneID: String) -> String {
        trustedDevices.first { $0.id == phoneID }?.name ?? "iPhone"
    }

    private func snapshot() -> MacStatus {
        monitor.snapshot(keepAwake: keepAwake, lidClosed: lidClosed)
    }

    private func perform(_ request: ControlRequest, from phoneID: String, link: PeerLink) async -> ControlResponse {
        do {
            switch request {
            case .status:
                // El permiso o pmset pueden haber cambiado por fuera (Ajustes, Terminal).
                await refreshLidClosed()
                return .status(snapshot())
            case .listActions:
                return .actions(ActionRunner.load().map(\.quickAction))
            case .runAction(let id):
                guard let action = ActionRunner.load().first(where: { $0.id == id }) else {
                    return .failure("Esa acción ya no existe en el Mac.")
                }
                return .actionResult(await ActionRunner.run(action))
            case .setClipboard(let text, let paste):
                guard screenViewers.contains(phoneID), let frame = screen.displayFrame(for: phoneID) else {
                    return .failure("Abre la pantalla del Mac para pegar en él.")
                }
                guard text.utf8.count <= Clipboard.maxBytes else {
                    return .failure("Es demasiado texto para pegarlo de una vez (máximo 64 KB).")
                }
                clipboard.set(text)
                InputInjector.recordForTests("clipboard from phone")
                if paste {
                    // Un instante para que la app de delante vea el portapapeles nuevo.
                    try? await Task.sleep(for: .milliseconds(80))
                    input.handle(.key(.character("v"), modifiers: [.command]), on: frame)
                }
                return .ok
            case .trashes:
                return .trashes(await Task.detached { TrashBin.list() }.value)
            case .emptyTrash(let volume):
                return .trashEmptied(try await Task.detached { try TrashBin.empty(volume: volume) }.value)
            case .macTool(let tool):
                if let definition = ActionRunner.tool(tool) {
                    return .actionResult(await ActionRunner.run(definition))
                }
                return .actionResult(await MacReports.run(tool))
            case .lockScreen:
                try await power.lockScreen()
                return .ok
            case .sleepDisplay:
                try await power.sleepDisplay()
                return .ok
            case .setKeepAwake(let enabled):
                setKeepAwake(enabled)
                return .status(snapshot())
            case .setLidClosedMode(let enabled):
                try await setLidClosed(enabled)
                return .status(snapshot())
            case .restart:
                // Esperamos a que macOS acepte la orden: si falta el permiso de Automatización
                // o una app con cambios sin guardar lo impide, el iPhone se entera.
                try await power.restart()
                return .ok
            case .startScreen(let displayID):
                return .screen(try await startScreen(for: phoneID, link: link, displayID: displayID))
            case .stopScreen:
                stopScreen(for: phoneID)
                return .ok
            case .screenPermissions:
                return .permissions(PermissionsAssistant.current)
            case .showPermissionsAssistant:
                PermissionsAssistant.show()
                return .ok
            case .setMacSound(true):
                if !ScreenStreamer.hasCapturePermission { PermissionsAssistant.show() }
                try await sound.start(for: phoneID, lane: link.audio)
                guard sessions[phoneID] === link else {
                    sound.stop(for: phoneID)
                    throw RemoteError.notConnected
                }
                soundListeners.insert(phoneID)
                return .ok
            case .setMacSound(false):
                stopSound(for: phoneID)
                return .ok
            case .setPhoneMicrophone(true):
                try microphone.start(for: phoneID, lane: link.audio)
                // Solo uno a la vez: si otro iPhone lo tenía, deja de tenerlo.
                microphoneUsers = [phoneID]
                return .ok
            case .setPhoneMicrophone(false):
                stopMicrophone(for: phoneID)
                return .ok
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func setKeepAwake(_ enabled: Bool) {
        power.setKeepAwake(enabled)
        keepAwake = power.keepAwake
        AgentSettings.keepAwake = keepAwake
    }

    func requestAutomationPermission() {
        power.requestAutomationPermission()
    }

    // MARK: - Modo tapa cerrada (experimental)

    func refreshLidClosed() async {
        lidClosed = await power.lidClosedState()
    }

    /// Al salir, el agente lo apaga (sin agente no sirve y el Mac podría calentarse). Si estaba
    /// encendido, al volver a arrancar (por ejemplo, tras reiniciar desde el iPhone) lo recupera:
    /// si no, con la tapa cerrada el Mac se dormiría y no podrías volver a entrar.
    private func restoreLidClosed() async {
        await refreshLidClosed()
        guard AgentSettings.lidClosedWanted, lidClosed == .off else { return }
        do {
            try await setLidClosed(true)
        } catch {
            log.error("No se pudo recuperar el modo tapa cerrada: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setLidClosed(_ enabled: Bool) async throws {
        if enabled, LidClosedPolicy.shouldTurnOff(battery: monitor.battery()) {
            throw NSError(domain: "AgentStore", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Con menos del \(LidClosedPolicy.minimumBattery) % de batería y sin cargador no se puede activar. Enchufa el Mac.",
            ])
        }
        defer { Task { await refreshLidClosed() } }
        try await power.setLidClosed(enabled)
        AgentSettings.lidClosedWanted = enabled
        lidClosed = await power.lidClosedState()
    }

    /// Activa o quita el permiso (pide la contraseña de administrador). Solo desde el Mac.
    func setLidClosedPermission(_ allowed: Bool) async throws {
        if allowed {
            try await power.installLidClosedPermission()
        } else {
            try await power.removeLidClosedPermission()
            AgentSettings.lidClosedWanted = false
        }
        await refreshLidClosed()
    }

    /// Cada minuto: sin cargador y con poca batería, el modo tapa cerrada se apaga solo.
    private func startBatteryGuard() {
        batteryGuard = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, self.lidClosed == .on, LidClosedPolicy.shouldTurnOff(battery: self.monitor.battery()) else { continue }
                log.notice("Batería baja sin cargador: se apaga el modo tapa cerrada")
                try? await self.setLidClosed(false)
            }
        }
    }

    /// Mientras haya un iPhone conectado le mandamos el estado cada 5 segundos.
    private func updateStatusTimer() {
        if connectedPhones.isEmpty {
            statusTimer?.cancel()
            statusTimer = nil
            return
        }
        guard statusTimer == nil else { return }
        statusTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let status = self.snapshot()
                guard let frame = try? ControlFrame.event(.statusChanged(status)).encoded() else { continue }
                for phoneID in self.connectedPhones { try? self.sessions[phoneID]?.send(frame) }
            }
        }
    }
}
