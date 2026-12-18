import AgentCore
import AppKit
import Foundation
import Observation
import os
import RemoteKit
import RemoteKitRTC

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "agent")

/// What the menu, Settings and the pairing window show, and the intents they send. It wires the
/// relay server and the iPhones' sessions to the core (pairing and the control dispatcher).
@MainActor
@Observable
final class AgentStore {
    /// What the composition root hands over.
    struct Parts {
        var identity: DeviceIdentity?
        var startupError: String?
        var links: PhoneLinks
        var dispatcher: ControlDispatcher
        var trustStore: TrustStore
        var power: PowerControl
        var actions: ActionRunning
    }

    /// What the person at the Mac sees to accept or reject a pairing.
    static var confirmationTimeout: Duration { TestMode.isActive ? .seconds(8) : .seconds(120) }

    private(set) var serverState: SignalingClient.State = .disconnected
    private(set) var connectedPhones: Set<String> = []
    private(set) var keepAwake = false
    private(set) var lidClosed: LidClosedMode = .unavailable
    private(set) var startupError: String?
    private(set) var activity = PhoneActivity()
    /// Pairing and the paired iPhones.
    var machine: Pairing
    var server: URL = AgentSettings.server

    var pairing: PairingState { machine.state }
    var trustedDevices: [TrustedDevice] { machine.trusted }
    /// iPhones currently viewing the screen (shown in the menu).
    var screenViewers: Set<String> { activity.screenViewers }
    /// Whoever is currently viewing, listening or talking through this Mac.
    var sharingPhones: Set<String> { activity.sharingPhones }
    var sharingSummary: String { activity.sharingSummary }
    /// iPhones showing their screen on this Mac (shown in the menu).
    private(set) var broadcastingPhones: Set<String> = []

    let identity: DeviceIdentity?
    @ObservationIgnored let links: PhoneLinks
    @ObservationIgnored let dispatcher: ControlDispatcher
    @ObservationIgnored let trustStore: TrustStore
    @ObservationIgnored private let power: PowerControl
    @ObservationIgnored private let actions: ActionRunning
    @ObservationIgnored private var statusTimer: Task<Void, Never>?
    @ObservationIgnored var confirmationTimer: Task<Void, Never>?
    @ObservationIgnored var testDecisionWatcher: Task<Void, Never>?
    @ObservationIgnored private var batteryGuard: Task<Void, Never>?
    @ObservationIgnored private let phoneScreens = PhoneScreenWindows()

    init(_ parts: Parts) {
        identity = parts.identity
        startupError = parts.startupError
        links = parts.links
        dispatcher = parts.dispatcher
        trustStore = parts.trustStore
        power = parts.power
        actions = parts.actions
        var environment = PairingEnvironment(
            macKey: parts.identity?.publicKey, macName: { Host.current().localizedName ?? "Mac" },
            server: AgentSettings.server, now: { Date() }, makeToken: { RandomBytes.make(16) }
        )
        environment.reopensAfterEachAttempt = TestMode.isActive
        machine = Pairing(trusted: parts.trustStore.load(), environment: environment)
        observeCore()
        start()
    }

    private func observeCore() {
        links.onChange = { [weak self] in self?.linksChanged() }
        links.onSignal = { [weak self] body, key in
            Task { await self?.handle(body, key: key) }
        }
        links.onControl = { [weak self] data, session, phoneID in
            guard let self else { return }
            Task { await self.dispatcher.receive(data, from: session, phoneID: phoneID) }
        }
        links.onSessionEnded = { [weak self] phoneID, closedHere in
            guard let self else { return }
            dispatcher.stopMedia(for: phoneID)
            if closedHere { dispatcher.phones.forgetLanguage(of: phoneID) }
        }
        links.onCast = { [weak self] owner, track in
            guard let self else { return }
            if let track {
                log.info("El iPhone \(owner, privacy: .public) emite su pantalla")
                phoneScreens.show(track, from: owner, name: deviceName(owner))
            } else {
                phoneScreens.close(owner)
            }
            broadcastingPhones = phoneScreens.broadcasting
        }
        dispatcher.registerCaster = { [weak self] key, phoneID in
            guard let self, let effects = machine.registerCaster(key, for: phoneID) else { return false }
            apply(effects)
            return true
        }
        dispatcher.phones.onChange = { [weak self] activity in self?.activity = activity }
        dispatcher.status.onChange = { [weak self] in
            guard let self else { return }
            keepAwake = dispatcher.status.keepAwake
            lidClosed = dispatcher.status.lidClosed
        }
    }

    private func start() {
        setKeepAwake(AgentSettings.keepAwake)
        _ = actions.load() // creates actions.json with samples the first time
        connect()
        if TestMode.isActive { startPairing() }
        Task {
            do {
                try await dispatcher.status.restoreLidClosed()
            } catch {
                log.error("No se pudo recuperar el modo tapa cerrada: \(error.localizedDescription, privacy: .public)")
            }
        }
        startBatteryGuard()
        // Closing the lid, connecting a monitor, changing resolution…
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.dispatcher.screen.displaysChanged() }
        }
        if TestMode.isActive { watchTestDisplays() }
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            PowerControl.turnOffLidClosedBeforeQuitting()
        }
        PermissionsAssistant.showIfReopened()
    }

    func deviceName(_ phoneID: String) -> String {
        machine.deviceName(phoneID)
    }

    // MARK: - Relay server

    func connect() {
        guard let identity else { return }
        links.connect(server: server, identity: identity, room: machine.roomAccess)
    }

    func updateServer(_ url: URL) {
        guard url != server else { return }
        server = url
        machine.environment.server = url
        AgentSettings.server = url
        connect()
    }

    private func linksChanged() {
        serverState = links.serverState
        connectedPhones = links.connectedPhones
        updateStatusTimer()
    }

    private func handle(_ body: SignalBody, key: Data) async {
        let phoneID = body.from
        switch machine.route(body.message, from: phoneID) {
        case .pairRequest(let token, let phoneName):
            apply(machine.receivePairRequest(from: phoneID, key: key, token: token, phoneName: phoneName))
        case .ignore(let reply):
            log.warning("Ignorado: \(phoneID, privacy: .public) no está emparejado")
            if let reply { links.reply(reply, to: phoneID) }
        case .forget:
            log.info("El iPhone \(phoneID, privacy: .public) ha olvidado este Mac")
            apply(machine.revoke(phoneID))
        case .newSession:
            links.openSession(for: phoneID)
            apply(machine.markSeen(phoneID))
            await links.negotiate(body.message, from: phoneID)
        case .session:
            await links.negotiate(body.message, from: phoneID)
        case .newCast(let owner):
            links.openCast(phoneID, owner: owner)
            await links.negotiateCast(body.message, from: phoneID)
        case .cast:
            await links.negotiateCast(body.message, from: phoneID)
        }
    }

    // MARK: - Menu and Settings

    func revoke(_ device: TrustedDevice) {
        apply(machine.revoke(device.id))
    }

    /// From the Mac's menu: brings back the window of an iPhone's screen.
    func showPhoneScreen(_ phoneID: String) {
        phoneScreens.present(phoneID)
    }

    /// From the Mac's menu: stops an iPhone's screen broadcast (the iPhone ends it too).
    func stopPhoneScreen(_ phoneID: String) {
        guard let casterID = machine.trusted.first(where: { $0.id == phoneID })?.casterID else { return }
        links.reply(.bye, to: casterID)
        links.closeCast(casterID)
    }

    /// From the Mac's menu: disconnects everyone viewing the screen, listening or talking.
    func stopSharingScreen() {
        dispatcher.stopSharingFromMac()
    }

    /// Creates actions.json if it isn't there yet (before opening it).
    func prepareActionsFile() {
        _ = actions.load()
    }

    func setKeepAwake(_ enabled: Bool) {
        dispatcher.status.setKeepAwake(enabled)
    }

    func requestAutomationPermission() {
        power.requestAutomationPermission()
    }

    func refreshLidClosed() async {
        await dispatcher.status.refreshLidClosed()
    }

    /// Enables or removes the permission (asks for the administrator password). Only from the Mac.
    func setLidClosedPermission(_ allowed: Bool) async throws {
        if allowed {
            try await power.installLidClosedPermission()
        } else {
            try await power.removeLidClosedPermission()
        }
        await dispatcher.status.lidClosedPermissionChanged(allowed: allowed)
    }

    // MARK: - Timers

    /// Every minute: on battery and with low charge, closed-lid mode turns itself off.
    private func startBatteryGuard() {
        batteryGuard = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let status = self?.dispatcher.status, status.lidClosed == .on else { continue }
                if await status.guardBattery() { log.notice("Batería baja sin cargador: se apaga el modo tapa cerrada") }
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
                let frame = ControlFrame.event(.statusChanged(dispatcher.status.snapshot()))
                for phoneID in links.connectedPhones { links.session(for: phoneID)?.send(frame) }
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
                    self?.dispatcher.screen.displaysChanged()
                }
            }
        }
    }
}
