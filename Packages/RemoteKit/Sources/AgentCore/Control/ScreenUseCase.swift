import Foundation
import RemoteKit

/// Viewing and controlling the screen.
@MainActor
public final class ScreenUseCase {
    private let phones: ConnectedPhones
    private let screen: ScreenSharing
    private let input: InputControlling
    private let clipboard: ClipboardUseCase
    private let permissions: PermissionsGuiding
    private let power: PowerControlling
    private let status: StatusUseCase

    public init(
        phones: ConnectedPhones, screen: ScreenSharing, input: InputControlling, clipboard: ClipboardUseCase,
        permissions: PermissionsGuiding, power: PowerControlling, status: StatusUseCase
    ) {
        self.phones = phones
        self.screen = screen
        self.input = input
        self.clipboard = clipboard
        self.permissions = permissions
        self.power = power
        self.status = status
        screen.onStopped = { [weak self] reason, viewers in self?.stoppedByMac(viewers: viewers) { reason } }
        screen.onDisplaysChanged = { [weak self] in self?.displaysChanged() }
    }

    func start(for phoneID: String, session: PeerSession, displayID: UInt32?) async throws -> ScreenInfo {
        // If a permission is missing, the assistant waits at the Mac for whoever will grant it.
        if !permissions.current.allGranted { permissions.show() }
        guard let sink = session.openScreenSink() else {
            throw AgentError(L("Actualiza la app del iPhone para ver la pantalla."))
        }
        power.wakeDisplay()
        let info = try await screen.start(for: phoneID, sink: sink, displayID: displayID)
        // The session may have closed while the capture was starting.
        guard phones.isCurrent(session, for: phoneID) else {
            screen.stop(for: phoneID)
            throw RemoteError.notConnected
        }
        phones.update { $0.screenViewers.insert(phoneID) }
        clipboard.start()
        return info
    }

    public func stop(for phoneID: String) {
        guard phones.activity.screenViewers.contains(phoneID) else { return }
        phones.update { $0.screenViewers.remove(phoneID) }
        screen.stop(for: phoneID)
        releaseIfNobodyViews()
    }

    func permissionsState() -> ScreenPermissions {
        permissions.current
    }

    func showPermissionsAssistant() {
        permissions.show()
    }

    /// Mouse and keyboard: only someone viewing the screen, on its current session, can move the mouse or type.
    func input(_ event: InputEvent, from phoneID: String, session: PeerSession) {
        guard phones.activity.screenViewers.contains(phoneID), phones.isCurrent(session, for: phoneID),
              let frame = screen.displayFrame(for: phoneID) else { return }
        input.handle(event.sanitized, on: frame)
    }

    /// The Mac stopped sharing with these iPhones. `reason` is worked out once per iPhone, in that iPhone's language.
    func stoppedByMac(viewers: Set<String>, reason: () -> String) {
        for phoneID in viewers {
            stop(for: phoneID)
            phones.send(.screenStopped(reason: phones.inLanguage(of: phoneID, reason)), to: phoneID)
        }
    }

    /// From the Mac's menu: disconnects everyone viewing the screen.
    func stopAllFromMac() {
        stoppedByMac(viewers: phones.activity.screenViewers) { L("Se dejó de compartir la pantalla desde el Mac.") }
        screen.stopAll()
    }

    /// Moves anyone viewing a screen that's gone and sends everyone the new list.
    public func displaysChanged() {
        guard !phones.activity.screenViewers.isEmpty else { return }
        Task {
            for (phoneID, change) in await screen.displaysChanged() {
                phones.send(event(for: change, phoneID: phoneID), to: phoneID)
            }
            releaseIfNobodyViews()
        }
    }

    private func event(for change: DisplayChange, phoneID: String) -> ControlEvent {
        switch change {
        case .listChanged(let info):
            return .screenChanged(info, note: nil)
        case .moved(let info, let from):
            // Written in the language of the iPhone it's for.
            return .screenChanged(info, note: phones.inLanguage(of: phoneID) {
                let current = info.display?.name ?? L("otra pantalla")
                return status.lidClosed == .on
                    ? L("\(from) se ha apagado (con la tapa cerrada, macOS la apaga). Ahora ves «\(current)».")
                    : L("\(from) se ha apagado. Ahora ves «\(current)».")
            })
        case .stopped(let reason):
            phones.update { $0.screenViewers.remove(phoneID) }
            return .screenStopped(reason: reason)
        }
    }

    private func releaseIfNobodyViews() {
        guard phones.activity.screenViewers.isEmpty else { return }
        input.releaseAll()
        clipboard.stop()
    }
}
