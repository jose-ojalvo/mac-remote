import Foundation
import RemoteKit

/// The quick actions defined on the Mac (actions.json).
public struct ActionsUseCase: Sendable {
    private let runner: ActionRunning

    public init(runner: ActionRunning) {
        self.runner = runner
    }

    func list() -> [QuickAction] {
        runner.load().map(\.quickAction)
    }

    func run(id: String) async -> ControlResponse {
        guard let action = runner.load().first(where: { $0.id == id }) else {
            return .failure(L("Esa acción ya no existe en el Mac."))
        }
        return .actionResult(await run(action))
    }

    func run(_ action: ActionDefinition) async -> ActionResult {
        BuiltInTools.localizeOutput(await runner.run(action), command: action.command)
    }
}
