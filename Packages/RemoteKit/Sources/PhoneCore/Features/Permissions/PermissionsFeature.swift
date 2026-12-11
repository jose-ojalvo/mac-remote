import Foundation
import RemoteKit

/// The guide for granting the Mac the permissions to show its screen and take mouse and keyboard.
/// Items tick themselves off as they're granted in front of the Mac.
public struct PermissionsState: Equatable {
    public var permissions: ScreenPermissions?
    public var assistantOpened = false
    public var error: String?
    public var showManual = false

    public init() {}

    public var allGranted: Bool { permissions?.allGranted ?? false }

    public var title: String { allGranted ? L("El Mac está listo") : L("Prepara el Mac") }

    public var subtitle: String {
        allGranted
            ? L("Ya puedes ver la pantalla y usar ratón y teclado.")
            : L("macOS solo deja dar estos permisos delante del Mac. Es una sola vez; aquí verás cómo se van marcando.")
    }

    public var assistantButton: String { assistantOpened ? L("Abierto en el Mac") : L("Abrir el asistente en el Mac") }

    public var assistantHint: String {
        assistantOpened
            // swiftlint:disable:next line_length
            ? L("Ve al Mac y sigue los pasos de la ventana «Permisos para ver el Mac». Si un permiso ya está activado pero no se marca aquí, usa «Reparar» en esa ventana.")
            : L("Se abrirá en el Mac una ventana que te guía paso a paso.")
    }
}

public enum PermissionsIntent: Equatable {
    /// Polls the Mac every two seconds while the guide is open.
    case watch
    case loaded(ScreenPermissions)
    case failed(String)
    case openAssistant
    case assistantOpened
    case setShowManual(Bool)
}

public struct PermissionsFeature {
    let mac: MacControlling
    let screen: ScreenControlling
    let sleep: Sleep

    public init(mac: MacControlling, screen: ScreenControlling, sleep: @escaping Sleep = Clock.live) {
        self.mac = mac
        self.screen = screen
        self.sleep = sleep
    }

    public func reduce(_ state: inout PermissionsState, _ intent: PermissionsIntent) -> Effect<PermissionsIntent> {
        switch intent {
        case .watch:
            return watch()
        case .loaded(let permissions):
            state.permissions = permissions
            state.error = nil
        case .failed(let message):
            state.error = message
        case .openAssistant:
            return .run { [screen] send in
                do {
                    try await screen.showPermissionsAssistant()
                    await send(.assistantOpened)
                } catch {
                    await send(.failed(error.localizedDescription))
                }
            }
        case .assistantOpened:
            state.assistantOpened = true
        case .setShowManual(let show):
            state.showManual = show
        }
        return .none
    }

    private func watch() -> Effect<PermissionsIntent> {
        .run(id: "watch") { [mac, screen, sleep] send in
            while !Task.isCancelled {
                do {
                    await send(.loaded(try await screen.screenPermissions()))
                } catch {
                    let message = mac.phase == .connected ? error.localizedDescription : L("Esperando a que vuelva la conexión con el Mac…")
                    await send(.failed(message))
                }
                await sleep(.seconds(2))
            }
        }
    }
}
