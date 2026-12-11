import AppKit
import Foundation
import Observation
import os
import RemoteKit
import RemoteKitRTC

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "agent")

/// The agent's brain: pairing, sessions with the iPhones and control commands.
@MainActor
@Observable
final class AgentStore {
    /// An iPhone has presented the correct token and is waiting for someone at the Mac to accept it.
    struct PairingRequest: Equatable {
        let phoneID: String
        let key: Data
        let name: String
        let token: Data
        /// The same code the iPhone shows: if it doesn't match, it isn't your iPhone.
        let code: String
    }

    enum PairingState: Equatable {
        case idle
        case waiting(PairingInvite, URL)
        case confirming(PairingInvite, PairingRequest)
        case paired(name: String)
        case failed(String)
    }

    /// What the person at the Mac sees to accept or reject a pairing.
    static var confirmationTimeout: Duration { TestMode.isActive ? .seconds(8) : .seconds(120) }

    private(set) var serverState: SignalingClient.State = .disconnected
    private(set) var trustedDevices: [TrustedDevice] = TrustedDeviceStore.load()
    private(set) var connectedPhones: Set<String> = []
    private(set) var pairing: PairingState = .idle
    private(set) var keepAwake = false
    private(set) var lidClosed: LidClosedMode = .unavailable
    private(set) var startupError: String?
    /// iPhones currently viewing the screen (shown in the menu).
    private(set) var screenViewers: Set<String> = []
    /// iPhones listening to the Mac's sound.
    private(set) var soundListeners: Set<String> = []

    /// Whoever is currently viewing, listening or talking through this Mac.
    var sharingPhones: Set<String> { screenViewers.union(soundListeners).union(microphoneUsers) }

    var sharingSummary: String {
        var parts: [String] = []
        if !screenViewers.isEmpty { parts.append(L("Viendo tu pantalla")) }
        if !soundListeners.isEmpty { parts.append(parts.isEmpty ? L("Oyendo el sonido") : L("oyendo el sonido")) }
        if !microphoneUsers.isEmpty { parts.append(parts.isEmpty ? L("Hablando por el micrófono") : L("hablando por el micrófono")) }
        return parts.joined(separator: ", ")
    }

    /// iPhones whose microphone acts as the Mac's microphone.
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
    /// The language each connected iPhone shows: the Mac answers it in that language.
    private var phoneLanguages: [String: AppLanguage] = [:]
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
            startupError = L("No se pudo crear la identidad del Mac: \(error.localizedDescription)")
        }
        if TestMode.isActive { AgentSettings.resetForTests() }
        setKeepAwake(AgentSettings.keepAwake)
        _ = ActionRunner.load() // creates actions.json with samples the first time
        connect()
        if TestMode.isActive { startPairing() }
        Task { await restoreLidClosed() }
        startBatteryGuard()
        screen.onStopped = { [weak self] reason, viewers in self?.screenStoppedByMac(reason, viewers: viewers) }
        screen.onDisplaysChanged = { [weak self] in self?.displaysChanged() }
        sound.onStopped = { [weak self] reason in self?.soundStoppedByMac(reason) }
        // Closing the lid, connecting a monitor, changing resolution…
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

    // MARK: - Relay server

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

    /// Tells the server which iPhones may enter this Mac's room and, if a pairing is
    /// open, with which room password. The client repeats it on reconnect.
    private func syncRoom() {
        // The server accepts up to 64: if there were more, the most recent ones.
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
                // Using the server's time: a skewed clock on the Mac doesn't break anything.
                let body = try verifier.open(envelope, now: signaling.now)
                Task { await self.handle(body, key: envelope.key) }
            } catch {
                log.warning("Mensaje descartado: \(error.localizedDescription, privacy: .public)")
            }
        case .presence(let peer, let online):
            // If the iPhone loses the signaling server but the direct connection is still alive
            // (network change, flaky 4G), we don't cut it: WebRTC reports it if it really drops.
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

        // From here on only paired iPhones talk.
        guard trustedDevices.contains(where: { $0.id == phoneID }) else {
            log.warning("Ignorado: \(phoneID, privacy: .public) no está emparejado")
            // Only to offers: that way a revoked iPhone knows it has to pair again
            // instead of waiting forever, without every message triggering a reply.
            if case .offer = body.message {
                reply(.pairRejected(reason: L("Este Mac ya no reconoce este iPhone. Vuelve a emparejarlo.")), to: phoneID)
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
            // If another offer arrived in the meantime, that new session is left alone.
            if sessions[phoneID] === link { closeSession(with: phoneID) }
        }
    }

    // MARK: - Pairing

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
                // Development only: lets the simulator pair without a camera or clipboard.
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
        // If the reply got lost (4G, app suspended) and the same iPhone repeats the same
        // token before it expires, we confirm again instead of rejecting it.
        if let accepted = lastAccepted, accepted.phoneID == phoneID, accepted.token == token,
           !accepted.invite.isExpired(), trustedDevices.contains(where: { $0.id == phoneID }) {
            reply(.pairAccepted(macName: macName), to: phoneID)
            return
        }
        if case .confirming(_, let request) = pairing {
            if request.phoneID == phoneID, request.token == token {
                reply(.pairPending, to: phoneID)
            } else {
                reply(.pairRejected(reason: L("El Mac ya está confirmando otro emparejamiento. Si no es el tuyo, recházalo en el Mac y genera un código nuevo.")), to: phoneID)
            }
            return
        }
        guard case .waiting(let invite, _) = pairing else {
            reply(.pairRejected(reason: L("El Mac no está esperando un emparejamiento.")), to: phoneID)
            return
        }
        guard !invite.isExpired() else {
            pairing = .failed(L("La invitación caducó."))
            // Reply first: when the room closes, the server kicks out the unpaired iPhone.
            reply(.pairRejected(reason: L("La invitación ha caducado.")), to: phoneID)
            syncRoom()
            if TestMode.isActive { startPairing() }
            return
        }
        guard token == invite.token, let identity else {
            reply(.pairRejected(reason: L("Código de emparejamiento incorrecto.")), to: phoneID)
            return
        }

        // The token only proves the requester has the QR. The person at the Mac decides:
        // so having copied the link isn't enough.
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
            self.answerPairing(allow: false, reason: L("No se confirmó en el Mac a tiempo."))
        }
        if TestMode.isActive {
            watchTestDecision(for: request)
        } else {
            NSApp.activate()
            NSApp.requestUserAttention(.criticalRequest)
        }
    }

    /// Called by the pairing window (or, in tests, by the pairing-decision file).
    func answerPairing(allow: Bool, reason: String = L("Se rechazó en el Mac.")) {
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
            // Room first (the iPhone can now enter as paired) and then the reply.
            syncRoom()
            reply(.pairAccepted(macName: macName), to: request.phoneID)
            log.info("Emparejado \(request.name, privacy: .public)")
        } else {
            // The invitation is discarded: if someone had the link, it's no longer any use.
            let message = allow ? L("La invitación ha caducado.") : reason
            pairing = .failed(allow ? L("La invitación caducó.") : L("Emparejamiento rechazado. Genera un código nuevo si quieres volver a intentarlo."))
            // The opposite of accepting: reply first and then close the room
            // (the server kicks out the unpaired iPhone and the reason would never reach it).
            reply(.pairRejected(reason: message), to: request.phoneID)
            syncRoom()
        }
        // In tests we leave another invitation ready for the next pairing.
        if TestMode.isActive { startPairing() }
    }

    /// Test mode: publishes the request in pairing-request.json and waits for the decision
    /// ("allow" or "deny") in the pairing-decision file.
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
        syncRoom() // the server kicks it out of the room right then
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

    // MARK: - WebRTC sessions

    private func makeSession(for phoneID: String) -> PeerLink {
        let link = PeerLink(role: .answerer)
        link.onSignal = { [weak self] message in self?.reply(message, to: phoneID) }
        link.onMessage = { [weak self, weak link] data in
            guard let self, let link else { return }
            Task { await self.handleControl(data, from: link, phoneID: phoneID) }
        }
        link.onState = { [weak self, weak link] state in
            // Events from a session that was replaced or deliberately closed don't count.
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
        phoneLanguages.removeValue(forKey: phoneID)
        connectedPhones.remove(phoneID)
        updateStatusTimer()
    }

    // MARK: - Control

    private func handleControl(_ data: Data, from link: PeerLink, phoneID: String) async {
        switch try? ControlFrame(data: data) {
        case .request(let id, let request)?:
            let response = await Localization.$requestLanguage.withValue(phoneLanguages[phoneID]) {
                await perform(request, from: phoneID, link: link)
            }
            try? link.send(ControlFrame.response(id: id, response).encoded())
        case .input(let event)?:
            // Only someone viewing the screen can move the mouse or type.
            guard screenViewers.contains(phoneID), sessions[phoneID] === link,
                  let frame = screen.displayFrame(for: phoneID) else { return }
            input.handle(event.sanitized, on: frame)
        default:
            break
        }
    }

    // MARK: - Screen

    private func startScreen(for phoneID: String, link: PeerLink, displayID: UInt32?) async throws -> ScreenInfo {
        // If a permission is missing, the assistant waits at the Mac for whoever will grant it.
        if !PermissionsAssistant.current.allGranted { PermissionsAssistant.show() }
        guard let sink = link.makeScreenSink() else {
            throw NSError(domain: "AgentStore", code: 2, userInfo: [
                NSLocalizedDescriptionKey: L("Actualiza la app del iPhone para ver la pantalla."),
            ])
        }
        power.wakeDisplay()
        let info = try await screen.start(for: phoneID, sink: sink, displayID: displayID)
        // The session may have closed while the capture was starting.
        guard sessions[phoneID] === link else {
            screen.stop(for: phoneID)
            throw RemoteError.notConnected
        }
        screenViewers.insert(phoneID)
        startClipboard()
        return info
    }

    /// The session ended: nothing it was sharing with that iPhone keeps running.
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
        soundStoppedByMac { reason }
    }

    /// `reason` is worked out once per iPhone, in that iPhone's language.
    private func soundStoppedByMac(_ reason: () -> String) {
        let listeners = soundListeners
        soundListeners.removeAll()
        sound.stopAll()
        for phoneID in listeners {
            let reason = inLanguage(of: phoneID, reason)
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

    /// While someone is viewing the screen, whatever is copied on the Mac reaches the iPhone.
    private func startClipboard() {
        clipboard.onCopy = { [weak self] text in
            guard let self, let frame = try? ControlFrame.event(.clipboardChanged(text)).encoded() else { return }
            for phoneID in self.screenViewers { try? self.sessions[phoneID]?.send(frame) }
            InputInjector.recordForTests("clipboard to phone")
        }
        clipboard.start()
    }

    /// From the Mac's menu: disconnects everyone viewing the screen.
    func stopSharingScreen() {
        screenStoppedByMac(viewers: screenViewers) { L("Se dejó de compartir la pantalla desde el Mac.") }
        screen.stopAll()
        soundStoppedByMac { L("Se dejó de compartir el sonido desde el Mac.") }
        for phoneID in microphoneUsers { stopMicrophone(for: phoneID) }
    }

    private func screenStoppedByMac(_ reason: String, viewers: Set<String>) {
        screenStoppedByMac(viewers: viewers) { reason }
    }

    /// `reason` is worked out once per iPhone, in that iPhone's language.
    private func screenStoppedByMac(viewers: Set<String>, reason: () -> String) {
        for phoneID in viewers {
            stopScreen(for: phoneID)
            let reason = inLanguage(of: phoneID, reason)
            if let frame = try? ControlFrame.event(.screenStopped(reason: reason)).encoded() {
                try? sessions[phoneID]?.send(frame)
            }
        }
    }

    /// Moves anyone viewing a screen that's gone and sends everyone the new list.
    private func displaysChanged() {
        guard !screenViewers.isEmpty else { return }
        Task {
            for (phoneID, change) in await screen.displaysChanged() {
                let event: ControlEvent
                switch change {
                case .listChanged(let info):
                    event = .screenChanged(info, note: nil)
                case .moved(let info, let from):
                    // Written in the language of the iPhone it's for.
                    event = .screenChanged(info, note: inLanguage(of: phoneID) {
                        let current = info.display?.name ?? L("otra pantalla")
                        return lidClosed == .on
                            ? L("\(from) se ha apagado (con la tapa cerrada, macOS la apaga). Ahora ves «\(current)».")
                            : L("\(from) se ha apagado. Ahora ves «\(current)».")
                    })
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

    /// In tests: changing the test-displays file is like closing the lid or connecting a monitor.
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

    /// Text for one iPhone in particular (events not tied to a request), in that iPhone's language.
    private func inLanguage(of phoneID: String, _ text: () -> String) -> String {
        Localization.$requestLanguage.withValue(phoneLanguages[phoneID], operation: text)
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
                // The permission or pmset may have been changed externally (Settings, Terminal).
                await refreshLidClosed()
                return .status(snapshot())
            case .listActions:
                return .actions(ActionRunner.load().map(\.quickAction))
            case .runAction(let id):
                guard let action = ActionRunner.load().first(where: { $0.id == id }) else {
                    return .failure(L("Esa acción ya no existe en el Mac."))
                }
                return .actionResult(await ActionRunner.run(action))
            case .setClipboard(let text, let paste):
                guard screenViewers.contains(phoneID), let frame = screen.displayFrame(for: phoneID) else {
                    return .failure(L("Abre la pantalla del Mac para pegar en él."))
                }
                guard text.utf8.count <= Clipboard.maxBytes else {
                    return .failure(L("Es demasiado texto para pegarlo de una vez (máximo 64 KB)."))
                }
                clipboard.set(text)
                InputInjector.recordForTests("clipboard from phone")
                if paste {
                    // A moment for the frontmost app to see the new clipboard.
                    try? await Task.sleep(for: .milliseconds(80))
                    input.handle(.key(.character("v"), modifiers: [.command]), on: frame)
                }
                return .ok
            case .trashes:
                let language = Localization.requestLanguage
                return .trashes(await Task.detached {
                    Localization.$requestLanguage.withValue(language) { TrashBin.list() }
                }.value)
            case .emptyTrash(let volume):
                let language = Localization.requestLanguage
                return .trashEmptied(try await Task.detached {
                    try Localization.$requestLanguage.withValue(language) { try TrashBin.empty(volume: volume) }
                }.value)
            case .setLanguage(let code):
                phoneLanguages[phoneID] = AppLanguage.peerLanguage(code)
                return .ok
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
                // We wait for macOS to accept the command: if the Automation permission is missing
                // or an app with unsaved changes blocks it, the iPhone finds out.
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
                // Only one at a time: if another iPhone had it, it loses it.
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

    // MARK: - Closed-lid mode (experimental)

    func refreshLidClosed() async {
        lidClosed = await power.lidClosedState()
    }

    /// On exit, the agent turns it off (it's useless without the agent and the Mac could overheat). If it was
    /// on, it's restored at the next launch (for example, after a restart from the iPhone):
    /// otherwise, with the lid closed the Mac would go to sleep and you couldn't get back in.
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
                NSLocalizedDescriptionKey: L("Con menos del \(LidClosedPolicy.minimumBattery) % de batería y sin cargador no se puede activar. Enchufa el Mac."),
            ])
        }
        defer { Task { await refreshLidClosed() } }
        try await power.setLidClosed(enabled)
        AgentSettings.lidClosedWanted = enabled
        lidClosed = await power.lidClosedState()
    }

    /// Enables or removes the permission (asks for the administrator password). Only from the Mac.
    func setLidClosedPermission(_ allowed: Bool) async throws {
        if allowed {
            try await power.installLidClosedPermission()
        } else {
            try await power.removeLidClosedPermission()
            AgentSettings.lidClosedWanted = false
        }
        await refreshLidClosed()
    }

    /// Every minute: on battery and with low charge, closed-lid mode turns itself off.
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

    /// While an iPhone is connected we send it the status every 5 seconds.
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
