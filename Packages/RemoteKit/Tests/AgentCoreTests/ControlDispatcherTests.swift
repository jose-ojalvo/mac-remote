@testable import AgentCore
import Foundation
import RemoteKit
import Testing

@MainActor
@Suite("Control dispatcher")
struct ControlDispatcherTests {
    let agent = AgentFixture()

    /// Starts the screen for `phoneID` and checks it worked.
    private func view(_ phoneID: String) async {
        let response = await agent.perform(.startScreen(), from: phoneID)
        #expect(response == .screen(agent.screen.info))
    }

    // MARK: - Screen and input

    @Test func viewingTheScreen() async {
        await view("ana")
        #expect(agent.dispatcher.phones.activity.screenViewers == ["ana"])
        #expect(agent.power.commands == ["wake"])
        #expect(agent.clipboard.watching)
        #expect(agent.permissions.shown == 0)
        #expect(await agent.perform(.stopScreen, from: "ana") == .ok)
        #expect(agent.dispatcher.phones.activity.screenViewers.isEmpty)
        #expect(agent.input.releases == 1)
        #expect(!agent.clipboard.watching)
    }

    @Test func missingPermissionsOpenTheAssistant() async {
        agent.permissions.current = ScreenPermissions(screenRecording: false, accessibility: true)
        agent.screen.startError = AgentError("Sin permiso")
        #expect(await agent.perform(.startScreen(), from: "ana") == .failure("Sin permiso"))
        #expect(agent.permissions.shown == 1)
        #expect(agent.dispatcher.phones.activity.screenViewers.isEmpty)
        #expect(await agent.perform(.screenPermissions, from: "ana") == .permissions(agent.permissions.current))
        #expect(await agent.perform(.showPermissionsAssistant, from: "ana") == .ok)
        #expect(agent.permissions.shown == 2)
    }

    @Test func anOldAppCantViewTheScreen() async {
        agent.connect("ana").supportsScreen = false
        #expect(await agent.perform(.startScreen(), from: "ana") == .failure("Actualiza la app del iPhone para ver la pantalla."))
        #expect(agent.power.commands.isEmpty)
    }

    @Test func aSessionReplacedWhileStartingDoesntView() async {
        agent.connect("ana")
        agent.screen.whileStarting = { agent.connect("ana") }
        let response = await agent.perform(.startScreen(), from: "ana")
        #expect(response == .failure(RemoteError.notConnected.localizedDescription))
        #expect(agent.screen.stopped == ["ana"])
        #expect(agent.dispatcher.phones.activity.screenViewers.isEmpty)
    }

    @Test func inputOnlyWhileViewingFromTheCurrentSession() async {
        let session = agent.connect("ana")
        agent.dispatcher.screen.input(.text("hola"), from: "ana", session: session)
        #expect(agent.input.events.isEmpty)
        await view("ana")
        agent.dispatcher.screen.input(.text("hola"), from: "ana", session: session)
        #expect(agent.input.events == [.text("hola")])
        // A session that was replaced can't type any more.
        agent.connect("ana")
        agent.dispatcher.screen.input(.text("tarde"), from: "ana", session: session)
        #expect(agent.input.events == [.text("hola")])
    }

    @Test func controlFramesAreAnsweredOnTheSession() async throws {
        let session = agent.connect("ana")
        let request = try ControlFrame.request(id: 7, .setKeepAwake(true)).encoded()
        await agent.dispatcher.receive(request, from: session, phoneID: "ana")
        guard case .response(7, .status(let status)) = session.frames.last else {
            Issue.record("Expected a status response, got \(session.frames)")
            return
        }
        #expect(status.keepAwake)
        await view("ana")
        await agent.dispatcher.receive(try ControlFrame.input(.text("hola")).encoded(), from: session, phoneID: "ana")
        await agent.dispatcher.receive(Data("basura".utf8), from: session, phoneID: "ana")
        #expect(agent.input.events == [.text("hola")])
    }

    @Test func displaysChangingMovesOrStopsViewers() async throws {
        let ana = agent.connect("ana"), bea = agent.connect("bea")
        await view("ana")
        await view("bea")
        agent.power.lidState = .on
        await agent.dispatcher.status.refreshLidClosed()
        agent.screen.changes = ["ana": .moved(agent.screen.info, from: "Monitor externo"), "bea": .stopped("Sin pantallas")]
        agent.screen.onDisplaysChanged?()
        try await waitUntil { !ana.events.isEmpty && !bea.events.isEmpty }
        #expect(ana.events == [.screenChanged(
            agent.screen.info,
            note: "Monitor externo se ha apagado (con la tapa cerrada, macOS la apaga). Ahora ves «Pantalla integrada»."
        )])
        #expect(bea.events == [.screenStopped(reason: "Sin pantallas")])
        #expect(agent.dispatcher.phones.activity.screenViewers == ["ana"])
    }

    @Test func aCaptureStoppedByTheMacTellsItsViewers() async {
        let ana = agent.connect("ana")
        await view("ana")
        agent.screen.onStopped?("Se paró", ["ana"])
        #expect(ana.events == [.screenStopped(reason: "Se paró")])
        #expect(agent.dispatcher.phones.activity.screenViewers.isEmpty)
    }

    // MARK: - Clipboard

    @Test func pastingNeedsTheScreenOpen() async {
        let closed = await agent.perform(.setClipboard("hola", paste: true), from: "ana")
        #expect(closed == .failure("Abre la pantalla del Mac para pegar en él."))
        #expect(agent.clipboard.texts.isEmpty)
        await view("ana")
        let tooLong = String(repeating: "x", count: Clipboard.maxBytes + 1)
        #expect(await agent.perform(.setClipboard(tooLong, paste: false), from: "ana")
            == .failure("Es demasiado texto para pegarlo de una vez (máximo 64 KB)."))
        #expect(await agent.perform(.setClipboard("hola", paste: true), from: "ana") == .ok)
        #expect(agent.clipboard.texts == ["hola"])
        #expect(agent.input.events == [.key(.character("v"), modifiers: [.command])])
    }

    @Test func whatTheMacCopiesReachesOnlyViewers() async {
        let ana = agent.connect("ana"), bea = agent.connect("bea")
        await view("ana")
        agent.clipboard.onCopy?("copiado")
        #expect(ana.events == [.clipboardChanged("copiado")])
        #expect(bea.events.isEmpty)
    }

    // MARK: - Sound and microphone

    @Test func soundAndMicrophone() async {
        #expect(await agent.perform(.setMacSound(true), from: "ana") == .ok)
        #expect(await agent.perform(.setPhoneMicrophone(true), from: "ana") == .ok)
        #expect(await agent.perform(.setPhoneMicrophone(true), from: "bea") == .ok)
        let activity = agent.dispatcher.phones.activity
        #expect(activity.soundListeners == ["ana"])
        // Only one microphone at a time: the last one to ask.
        #expect(activity.microphoneUsers == ["bea"])
        #expect(activity.sharingPhones == ["ana", "bea"])
        #expect(activity.sharingSummary == "Oyendo el sonido, hablando por el micrófono")
        #expect(await agent.perform(.setMacSound(false), from: "ana") == .ok)
        #expect(await agent.perform(.setPhoneMicrophone(false), from: "bea") == .ok)
        #expect(agent.dispatcher.phones.activity.sharingPhones.isEmpty)
        #expect(agent.sound.listeners.isEmpty)
        #expect(agent.microphone.user == nil)
    }

    @Test func soundWithoutPermissionShowsTheAssistant() async {
        agent.permissions.current = ScreenPermissions(screenRecording: false, accessibility: false)
        agent.sound.startError = AgentError("Falta el permiso")
        #expect(await agent.perform(.setMacSound(true), from: "ana") == .failure("Falta el permiso"))
        #expect(agent.permissions.shown == 1)
        agent.microphone.startError = AgentError("Sin micrófono")
        #expect(await agent.perform(.setPhoneMicrophone(true), from: "ana") == .failure("Sin micrófono"))
    }

    @Test func soundForAReplacedSessionStops() async {
        agent.connect("ana")
        let old = FakeSession()
        let response = await agent.dispatcher.perform(.setMacSound(true), from: "ana", session: old)
        #expect(response == .failure(RemoteError.notConnected.localizedDescription))
        #expect(agent.sound.listeners.isEmpty)
    }

    @Test func theMacStopsSharingEverything() async {
        let ana = agent.connect("ana")
        await view("ana")
        _ = await agent.perform(.setMacSound(true), from: "ana")
        _ = await agent.perform(.setPhoneMicrophone(true), from: "ana")
        #expect(agent.dispatcher.phones.activity.sharingSummary == "Viendo tu pantalla, oyendo el sonido, hablando por el micrófono")
        agent.dispatcher.stopSharingFromMac()
        #expect(ana.events == [
            .screenStopped(reason: "Se dejó de compartir la pantalla desde el Mac."),
            .macSoundStopped(reason: "Se dejó de compartir el sonido desde el Mac.")
        ])
        #expect(agent.screen.stoppedAll && agent.sound.stoppedAll)
        #expect(agent.dispatcher.phones.activity.sharingPhones.isEmpty)
        #expect(agent.microphone.user == nil)
    }

    @Test func aSessionEndingStopsItsMedia() async {
        await view("ana")
        _ = await agent.perform(.setMacSound(true), from: "ana")
        agent.sound.onStopped?("Se paró el sonido")
        #expect(agent.dispatcher.phones.activity.soundListeners.isEmpty)
        _ = await agent.perform(.setMacSound(true), from: "ana")
        agent.dispatcher.stopMedia(for: "ana")
        #expect(agent.dispatcher.phones.activity.sharingPhones.isEmpty)
        #expect(agent.screen.stopped == ["ana"])
    }

    // MARK: - Language

    @Test func eachPhoneIsAnsweredInItsLanguage() async {
        #expect(await agent.perform(.setLanguage("en"), from: "ana") == .ok)
        #expect(await agent.perform(.setLanguage("klingon"), from: "bea") == .ok)
        #expect(agent.dispatcher.phones.activity.languages == ["ana": .en])
        agent.dispatcher.phones.forgetLanguage(of: "ana")
        #expect(agent.dispatcher.phones.activity.languages.isEmpty)
    }

    @Test func screenCasterRegistrationGoesToPairing() async {
        let key = DeviceIdentity().publicKey
        var registered: [String] = []
        #expect(await agent.perform(.registerScreenCaster(publicKey: key), from: "ana")
            == .failure("El Mac no aceptó la emisión de pantalla de este iPhone."))
        agent.dispatcher.registerCaster = { candidate, phoneID in
            registered.append(phoneID)
            return candidate == key
        }
        #expect(await agent.perform(.registerScreenCaster(publicKey: key), from: "ana") == .ok)
        #expect(await agent.perform(.registerScreenCaster(publicKey: Data([1])), from: "bea") != .ok)
        #expect(registered == ["ana", "bea"])
    }

    // MARK: - Status and power

    @Test func statusAndPower() async {
        var changes = 0
        agent.dispatcher.status.onChange = { changes += 1 }
        agent.power.lidState = .on
        guard case .status(let status) = await agent.perform(.status, from: "ana") else {
            Issue.record("Expected a status")
            return
        }
        #expect(status.lidClosed == .on)
        #expect(changes == 1)
        for request in [ControlRequest.lockScreen, .sleepDisplay, .restart] {
            #expect(await agent.perform(request, from: "ana") == .ok)
        }
        #expect(agent.power.commands == ["lock", "sleep", "restart"])
        agent.power.failure = AgentError("El Mac no pudo")
        #expect(await agent.perform(.restart, from: "ana") == .failure("El Mac no pudo"))
    }

    @Test func keepAwakeIsSaved() async {
        guard case .status(let status) = await agent.perform(.setKeepAwake(true), from: "ana") else {
            Issue.record("Expected a status")
            return
        }
        #expect(status.keepAwake)
        #expect(agent.preferences.keepAwake)
    }

    @Test func closedLidModeNeedsBatteryOrCharger() async {
        agent.statusReader.batteryState = MacStatus.Battery(level: 10, isCharging: false, onACPower: false, minutesRemaining: nil)
        let response = await agent.perform(.setLidClosedMode(true), from: "ana")
        #expect(response == .failure("Con menos del 20 % de batería y sin cargador no se puede activar. Enchufa el Mac."))
        agent.statusReader.batteryState?.onACPower = true
        guard case .status(let status) = await agent.perform(.setLidClosedMode(true), from: "ana") else {
            Issue.record("Expected a status")
            return
        }
        #expect(status.lidClosed == .on)
        #expect(agent.preferences.lidClosedWanted)
    }

    @Test func lowBatteryTurnsClosedLidOff() async {
        let status = agent.dispatcher.status
        #expect(await !status.guardBattery())
        agent.power.lidState = .on
        await status.refreshLidClosed()
        agent.statusReader.batteryState = MacStatus.Battery(level: 15, isCharging: false, onACPower: false, minutesRemaining: 30)
        #expect(await status.guardBattery())
        #expect(agent.power.commands == ["lid off"])
        #expect(status.lidClosed == .off)
    }

    @Test func closedLidModeIsRestoredAtLaunch() async throws {
        agent.preferences.lidClosedWanted = true
        try await agent.dispatcher.status.restoreLidClosed()
        #expect(agent.power.commands == ["lid on"])
        await agent.dispatcher.status.lidClosedPermissionChanged(allowed: false)
        #expect(!agent.preferences.lidClosedWanted)
        agent.power.lidState = .unavailable
        try await agent.dispatcher.status.restoreLidClosed()
        #expect(agent.power.commands == ["lid on"])
    }

    // MARK: - Actions and tools

    @Test func quickActions() async {
        agent.actions.actions = [ActionDefinition(id: "hola", title: "Hola", symbol: "hand.wave", command: "echo hola", confirm: true)]
        let listed = await agent.perform(.listActions, from: "ana")
        #expect(listed == .actions([QuickAction(id: "hola", title: "Hola", symbol: "hand.wave", confirm: true)]))
        guard case .actionResult(let result) = await agent.perform(.runAction(id: "hola"), from: "ana") else {
            Issue.record("Expected a result")
            return
        }
        #expect(result.output == "hecho")
        #expect(await agent.perform(.runAction(id: "rm -rf /"), from: "ana") == .failure("Esa acción ya no existe en el Mac."))
        #expect(agent.actions.ran == ["hola"])
    }

    @Test func toolsAreCommandsOrReports() async {
        agent.actions.output = "Memoria Proceso\n1,5GB Safari"
        let response = await Localization.$requestLanguage.withValue(.en) {
            await agent.perform(.macTool(.memoryProcesses), from: "ana")
        }
        guard case .actionResult(let result) = response else {
            Issue.record("Expected a result")
            return
        }
        #expect(result.actionID == "tool.memory-processes")
        #expect(result.output == "Memoria Proceso\n1.5GB Safari")
        agent.reader.memory = MemoryFacts(memory: nil)
        guard case .actionResult(let memory) = await agent.perform(.macTool(.memory), from: "ana") else {
            Issue.record("Expected a result")
            return
        }
        #expect(memory.actionID == "tool.memory")
        #expect(memory.output == "No se pudo leer la memoria del Mac.")
    }

    // MARK: - Trash

    @Test func trashes() async {
        let boot = MountedVolume(url: URL(fileURLWithPath: "/"), name: "Macintosh HD", isBoot: true)
        agent.trash.mounted = [boot]
        agent.trash.sizes = ["/": 2_000]
        let listed = await agent.perform(.trashes, from: "ana")
        #expect(listed == .trashes([Trash(volume: "/", title: "Macintosh HD (arranque)", bytes: 2_000)]))
        #expect(await agent.perform(.emptyTrash(volume: "/"), from: "ana") == .trashEmptied(TrashEmptied(freed: 2_000, remainingItems: 0)))
        #expect(await agent.perform(.emptyTrash(volume: "/etc"), from: "ana") == .failure("Ese disco ya no está conectado al Mac."))
    }
}

/// Polls (on the main actor) until `condition` holds, for work the core started in a task.
@MainActor
func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
}
