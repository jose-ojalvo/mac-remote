import AgentCore
import Foundation
import RemoteKit

/// Builds the adapters and injects them into the core: the only place that knows every concrete type.
@MainActor
enum CompositionRoot {
    static func makeStore() -> AgentStore {
        var identity: DeviceIdentity?
        var startupError: String?
        do {
            identity = try IdentityStore.loadOrCreate()
        } catch {
            startupError = L("No se pudo crear la identidad del Mac: \(error.localizedDescription)")
        }
        if TestMode.isActive { AgentSettings.resetForTests() }

        let links = PhoneLinks()
        let power = PowerControl()
        let actions = ActionRunner()
        let dispatcher = makeDispatcher(sessions: links, power: power, actions: actions)
        return AgentStore(AgentStore.Parts(
            identity: identity, startupError: startupError, links: links, dispatcher: dispatcher,
            trustStore: TrustedDeviceStore(), power: power, actions: actions
        ))
    }

    private static func makeDispatcher(sessions: SessionDirectory, power: PowerControl, actions: ActionRunner) -> ControlDispatcher {
        let phones = ConnectedPhones(sessions: sessions)
        let screen = ScreenStreamer()
        let input = InputInjector()
        let permissions = PermissionsAssistantGuide()
        let status = StatusUseCase(power: power, reader: SystemMonitor(), preferences: SettingsPreferences())
        let clipboard = ClipboardUseCase(phones: phones, clipboard: ClipboardBridge(), screen: screen, input: input)
        let actionsUseCase = ActionsUseCase(runner: actions)
        let trash = TrashBin()
        return ControlDispatcher(phones: phones, useCases: ControlDispatcher.UseCases(
            status: status,
            screen: ScreenUseCase(
                phones: phones, screen: screen, input: input, clipboard: clipboard,
                permissions: permissions, power: power, status: status
            ),
            clipboard: clipboard,
            audio: AudioUseCase(phones: phones, sound: SoundStreamer(), microphone: MicrophoneBridge(), permissions: permissions),
            tools: ToolsUseCase(reader: SystemReader(trash: trash), actions: actionsUseCase, clock: SystemClock()),
            trash: TrashUseCase(store: trash),
            actions: actionsUseCase
        ))
    }
}
