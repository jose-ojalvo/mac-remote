import Foundation
import RemoteKit

/// Everything the dashboard shows: connection, the Mac's status, quick actions and the system section.
public struct DashboardState: Equatable {
    public var mac: PairedMac
    public var phase: ConnectionPhase = .idle
    public var status: MacStatus?
    public var actions: [QuickAction] = []
    /// A short confirmation at the top («Pantalla bloqueada»…), cleared after a few seconds.
    public var notice: String?
    public var runningAction: String?
    public var result: ActionResult?
    /// A dialog anchored to the control that asked for it.
    public var confirmation: Confirmation?
    public var errorMessage: String?
    public var confirmingForget = false
    public var showingScreen = false
    public var toolSheet: ToolSheet?

    public init(mac: PairedMac) {
        self.mac = mac
    }

    public var isConnected: Bool { phase == .connected }
    public var title: String { status?.hostName ?? mac.name }
    /// The title of the action whose result is shown.
    public var resultTitle: String? {
        guard let result else { return nil }
        return actions.first { $0.id == result.actionID }?.title
    }
}

/// A destructive or experimental step that asks first.
public struct Confirmation: Equatable {
    /// The control that asked for it: the dialog appears next to it (on iOS 26 it's anchored to its source).
    public var source: String
    public var title: String
    public var message: String
    public var buttonTitle: String
    public var action: ConfirmedAction
}

public enum ConfirmedAction: Equatable {
    case run(QuickAction)
    case restart
    case enableLidClosedMode
}

public enum DashboardIntent: Equatable {
    /// Starts listening to the connection (once, for the life of the session).
    case start
    case update(MacUpdate)
    case refresh
    case actionTapped(QuickAction)
    case run(QuickAction)
    case actionFinished(ActionResult)
    case actionFailed(String)
    case confirmed(Confirmation)
    case dismissConfirmation
    case setKeepAwake(Bool)
    case setLidClosedMode(Bool)
    case lockScreen
    case sleepDisplay
    case restartTapped
    case performed(MacStatus?, done: String?)
    case failed(String)
    case noticeExpired(String)
    case openTool(ToolSheet?)
    case showScreen(Bool)
    case dismissResult
    case dismissError
    case askToForget(Bool)
}

/// The dashboard's rules. `reduce` is pure; anything that talks to the Mac is an effect.
public struct DashboardFeature {
    let mac: MacControlling
    let sleep: Sleep

    public init(mac: MacControlling, sleep: @escaping Sleep = Clock.live) {
        self.mac = mac
        self.sleep = sleep
    }

    public func reduce(_ state: inout DashboardState, _ intent: DashboardIntent) -> Effect<DashboardIntent> {
        switch intent {
        case .start:
            return listen()
        case .update(let update):
            apply(update, to: &state)
            return .none
        case .refresh:
            return .run { _ in await mac.refresh() }
        case .actionTapped(let action):
            guard action.confirm else { return run(action, in: &state) }
            state.confirmation = Confirmation(
                source: "action.\(action.id)", title: action.title,
                message: L("Se ejecutará en el Mac."), buttonTitle: L("Ejecutar"), action: .run(action)
            )
            return .none
        case .run(let action):
            return run(action, in: &state)
        case .actionFinished(let result):
            state.runningAction = nil
            state.result = result
            return .none
        case .actionFailed(let message):
            state.runningAction = nil
            state.errorMessage = message
            return .none
        case .confirmed(let confirmation):
            state.confirmation = nil
            return confirmed(confirmation.action, in: &state)
        case .dismissConfirmation:
            state.confirmation = nil
            return .none
        default:
            return reduceSystem(&state, intent)
        }
    }

    private func reduceSystem(_ state: inout DashboardState, _ intent: DashboardIntent) -> Effect<DashboardIntent> {
        switch intent {
        case .setKeepAwake(let enabled):
            return perform(.keepAwake(enabled), done: nil)
        case .setLidClosedMode(true):
            state.confirmation = Confirmation(
                source: "lidClosed",
                title: L("¿Activar el modo tapa cerrada?"),
                // swiftlint:disable:next line_length
                message: L("Experimental. El Mac no se dormirá nunca, ni con la tapa cerrada: no lo dejes en una funda o mochila, puede calentarse. Se apaga solo si la batería baja del \(LidClosedPolicy.minimumBattery) % sin cargador. Con la tapa cerrada macOS apaga la pantalla integrada: para verla en remoto hace falta un monitor o un adaptador HDMI de pantalla virtual."),
                buttonTitle: L("Activar"), action: .enableLidClosedMode
            )
            return .none
        case .setLidClosedMode(false):
            return perform(.lidClosedMode(false), done: L("Modo tapa cerrada desactivado"))
        case .lockScreen:
            return perform(.lockScreen, done: L("Pantalla bloqueada"))
        case .sleepDisplay:
            return perform(.sleepDisplay, done: L("Pantalla apagada"))
        case .restartTapped:
            state.confirmation = Confirmation(
                source: "system.restart", title: L("¿Reiniciar el Mac?"),
                message: DashboardText.restartWarning(fileVault: state.status?.fileVault),
                buttonTitle: L("Reiniciar"), action: .restart
            )
            return .none
        case .performed(let status, let done):
            if let status { state.status = status }
            guard let done else { return .none }
            return show(done, in: &state)
        default:
            return reduceNavigation(&state, intent)
        }
    }

    private func reduceNavigation(_ state: inout DashboardState, _ intent: DashboardIntent) -> Effect<DashboardIntent> {
        switch intent {
        case .failed(let message):
            state.errorMessage = message
        case .noticeExpired(let text):
            if state.notice == text { state.notice = nil }
        case .openTool(let sheet):
            state.toolSheet = sheet
        case .showScreen(let showing):
            state.showingScreen = showing
        case .dismissResult:
            state.result = nil
        case .dismissError:
            state.errorMessage = nil
        case .askToForget(let asking):
            state.confirmingForget = asking
        default:
            break
        }
        return .none
    }

    private func confirmed(_ action: ConfirmedAction, in state: inout DashboardState) -> Effect<DashboardIntent> {
        switch action {
        case .run(let quickAction): run(quickAction, in: &state)
        case .restart: perform(.restart, done: L("Reiniciando el Mac…"))
        case .enableLidClosedMode: perform(.lidClosedMode(true), done: L("Modo tapa cerrada activado"))
        }
    }

    private func run(_ action: QuickAction, in state: inout DashboardState) -> Effect<DashboardIntent> {
        state.runningAction = action.id
        return .run { [mac] send in
            do {
                await send(.actionFinished(try await mac.run(action)))
            } catch {
                await send(.actionFailed(error.localizedDescription))
            }
        }
    }

    private func perform(_ command: PowerCommand, done: String?) -> Effect<DashboardIntent> {
        .run { [mac] send in
            do {
                await send(.performed(try await mac.perform(command), done: done))
            } catch {
                await send(.failed(error.localizedDescription))
            }
        }
    }

    private func apply(_ update: MacUpdate, to state: inout DashboardState) {
        switch update {
        case .phase(let phase): state.phase = phase
        case .status(let status): state.status = status
        case .actions(let actions): state.actions = actions
        default: break
        }
    }

    private func show(_ text: String, in state: inout DashboardState) -> Effect<DashboardIntent> {
        state.notice = text
        let sleep = sleep
        return .run(id: "notice") { send in
            await sleep(.seconds(3))
            await send(.noticeExpired(text))
        }
    }

    private func listen() -> Effect<DashboardIntent> {
        .run(id: "updates") { [mac] send in
            for await update in mac.updates() {
                send.start(.update(update))
            }
        }
    }
}
