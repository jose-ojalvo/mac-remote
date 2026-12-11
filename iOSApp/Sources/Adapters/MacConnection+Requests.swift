import AVFoundation
import Foundation
import PhoneCore
import RemoteKit
import RemoteKitRTC

// The control requests: what the features may ask the Mac, through their ports.

extension MacConnection: MacControlling {
    func refresh() async {
        guard let control else { return }
        _ = try? await control.request(.setLanguage(Localization.language.resolvedCode))
        if case .status(let status)? = try? await control.request(.status) { broadcast(.status(status)) }
        if case .actions(let actions)? = try? await control.request(.listActions) { broadcast(.actions(actions)) }
    }

    func run(_ action: QuickAction) async throws -> ActionResult {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.runAction(id: action.id), timeout: .seconds(90))
        guard case .actionResult(let result) = response else { throw RemoteError.remote(L("Respuesta inesperada del Mac.")) }
        return result
    }

    func run(_ tool: MacTool) async throws -> ActionResult {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.macTool(tool), timeout: .seconds(90))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .actionResult(let result) = response else { throw RemoteError.remote(L("Actualiza Mac Remote en el Mac.")) }
        return result
    }

    func perform(_ command: PowerCommand) async throws -> MacStatus? {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(command.request)
        guard case .status(let status) = response else { return nil }
        broadcast(.status(status))
        return status
    }

    func trashes() async throws -> [Trash] {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.trashes, timeout: .seconds(60))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .trashes(let trashes) = response else { throw RemoteError.remote(L("Actualiza Mac Remote en el Mac.")) }
        return trashes
    }

    func emptyTrash(_ trash: Trash) async throws -> TrashEmptied {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.emptyTrash(volume: trash.volume), timeout: .seconds(120))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        guard case .trashEmptied(let result) = response else { throw RemoteError.remote(L("Actualiza Mac Remote en el Mac.")) }
        return result
    }
}

extension MacConnection: ScreenControlling {
    func startScreen(displayID: UInt32?) async throws -> ScreenInfo {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(.startScreen(displayID: displayID), timeout: .seconds(20))
        guard case .screen(let info) = response else { throw RemoteError.remote(L("Respuesta inesperada del Mac.")) }
        return info
    }

    func stopScreen() {
        guard let control else { return }
        Task { _ = try? await control.request(.stopScreen, timeout: .seconds(5)) }
    }

    func send(_ event: InputEvent) {
        try? control?.send(event)
    }

    func pasteOnMac(_ text: String) async throws {
        guard text.utf8.count <= Clipboard.maxBytes else {
            throw RemoteError.remote(L("Es demasiado texto para pegarlo de una vez (máximo 64 KB)."))
        }
        try await requestOK(.setClipboard(text, paste: true))
    }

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
}

extension MacConnection: MacAudio {
    var routeName: String { audio.routeName }

    func setHearing(_ on: Bool) async throws {
        do {
            if on, let link { audio.attach(link.audio) }
            try await requestOK(.setMacSound(on))
            hearingMac = on
            try audio.set(hearing: hearingMac, talking: talkingToMac)
        } catch {
            hearingMac = false
            try? audio.set(hearing: false, talking: talkingToMac)
            throw error
        }
    }

    func setTalking(_ on: Bool) async throws {
        if on {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw RemoteError.remote(L("Mac Remote no tiene permiso para usar el micrófono. Actívalo en Ajustes → Mac Remote."))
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
            throw error
        }
    }

    /// After reconnecting, the Mac doesn't remember what was being heard: ask it again.
    func resumeAudio() async {
        guard isUsingAudio, let link else { return }
        audio.attach(link.audio)
        if hearingMac { try? await requestOK(.setMacSound(true)) }
        if talkingToMac { try? await requestOK(.setPhoneMicrophone(true)) }
    }

    private func requestOK(_ request: ControlRequest) async throws {
        guard let control else { throw RemoteError.notConnected }
        let response = try await control.request(request, timeout: .seconds(10))
        if case .failure(let message) = response { throw RemoteError.remote(message) }
    }
}
