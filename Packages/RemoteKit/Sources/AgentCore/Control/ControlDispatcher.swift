import Foundation
import RemoteKit

/// Routes each control request from an iPhone to the one use case that handles it.
@MainActor
public final class ControlDispatcher {
    public let phones: ConnectedPhones
    public let status: StatusUseCase
    public let screen: ScreenUseCase
    public let audio: AudioUseCase
    private let clipboard: ClipboardUseCase
    private let tools: ToolsUseCase
    private let trash: TrashUseCase
    private let actions: ActionsUseCase
    /// Registers an iPhone's screen-broadcast key (the pairing lives outside the dispatcher).
    /// Returns whether it was accepted.
    public var registerCaster: ((_ key: Data, _ phoneID: String) -> Bool)?

    public struct UseCases {
        public var status: StatusUseCase
        public var screen: ScreenUseCase
        public var clipboard: ClipboardUseCase
        public var audio: AudioUseCase
        public var tools: ToolsUseCase
        public var trash: TrashUseCase
        public var actions: ActionsUseCase

        public init(
            status: StatusUseCase, screen: ScreenUseCase, clipboard: ClipboardUseCase, audio: AudioUseCase,
            tools: ToolsUseCase, trash: TrashUseCase, actions: ActionsUseCase
        ) {
            self.status = status
            self.screen = screen
            self.clipboard = clipboard
            self.audio = audio
            self.tools = tools
            self.trash = trash
            self.actions = actions
        }
    }

    public init(phones: ConnectedPhones, useCases: UseCases) {
        self.phones = phones
        status = useCases.status
        screen = useCases.screen
        clipboard = useCases.clipboard
        audio = useCases.audio
        tools = useCases.tools
        trash = useCases.trash
        actions = useCases.actions
    }

    /// A message on an iPhone's control channel: a request (answered in that iPhone's language) or input.
    public func receive(_ data: Data, from session: PeerSession, phoneID: String) async {
        switch try? ControlFrame(data: data) {
        case .request(let id, let request)?:
            let response = await Localization.$requestLanguage.withValue(phones.activity.languages[phoneID]) {
                await perform(request, from: phoneID, session: session)
            }
            session.send(.response(id: id, response))
        case .input(let event)?:
            screen.input(event, from: phoneID, session: session)
        default:
            break
        }
    }

    public func perform(_ request: ControlRequest, from phoneID: String, session: PeerSession) async -> ControlResponse {
        do {
            if let response = try await performMedia(request, from: phoneID, session: session) { return response }
            return try await performMac(request)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Screen, sound, microphone and clipboard: they need the iPhone's session.
    private func performMedia(_ request: ControlRequest, from phoneID: String, session: PeerSession) async throws -> ControlResponse? {
        switch request {
        case .startScreen(let displayID):
            return .screen(try await screen.start(for: phoneID, session: session, displayID: displayID))
        case .stopScreen:
            screen.stop(for: phoneID)
        case .screenPermissions:
            return .permissions(screen.permissionsState())
        case .showPermissionsAssistant:
            screen.showPermissionsAssistant()
        case .setMacSound(let enabled):
            try await audio.setMacSound(enabled, for: phoneID, session: session)
        case .setPhoneMicrophone(let enabled):
            try audio.setPhoneMicrophone(enabled, for: phoneID, session: session)
        case .setClipboard(let text, let paste):
            return await clipboard.set(text, paste: paste, from: phoneID)
        case .setLanguage(let code):
            phones.setLanguage(code, for: phoneID)
        case .registerScreenCaster(let key):
            guard registerCaster?(key, phoneID) == true else {
                return .failure(L("El Mac no aceptó la emisión de pantalla de este iPhone."))
            }
        default:
            return nil
        }
        return .ok
    }

    /// Status, power, tools, trash and quick actions.
    private func performMac(_ request: ControlRequest) async throws -> ControlResponse {
        switch request {
        case .status: return .status(await status.freshSnapshot())
        case .lockScreen: try await status.lockScreen()
        case .sleepDisplay: try await status.sleepDisplay()
        case .restart: try await status.restart()
        case .setKeepAwake(let enabled):
            status.setKeepAwake(enabled)
            return .status(status.snapshot())
        case .setLidClosedMode(let enabled):
            try await status.setLidClosed(enabled)
            return .status(status.snapshot())
        case .listActions: return .actions(actions.list())
        case .runAction(let id): return await actions.run(id: id)
        case .macTool(let tool): return .actionResult(await tools.run(tool))
        case .trashes: return .trashes(await trash.list())
        case .emptyTrash(let volume): return .trashEmptied(try await trash.empty(volume: volume))
        default: return .failure(L("Herramienta no disponible."))
        }
        return .ok
    }

    /// The session ended: nothing it was sharing with that iPhone keeps running.
    public func stopMedia(for phoneID: String) {
        screen.stop(for: phoneID)
        audio.stopSound(for: phoneID)
        audio.stopMicrophone(for: phoneID)
    }

    /// From the Mac's menu: disconnects everyone viewing, listening or talking.
    public func stopSharingFromMac() {
        screen.stopAllFromMac()
        audio.stopAllFromMac()
    }
}
