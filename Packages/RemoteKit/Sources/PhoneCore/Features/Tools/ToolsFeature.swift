import Foundation
import RemoteKit

/// A status card's detail sheet: the tool reports and, for the disk, each volume's trash.
public struct ToolsState: Equatable {
    public let kind: ToolSheet
    public var results: [MacTool: ActionResult] = [:]
    /// Why nothing could be loaded (only shown while there are no results).
    public var problem: String?
    public var loading = false
    /// Trash folders by volume title (the same as the disk section).
    public var trashes: [String: Trash] = [:]
    public var confirming: Trash?
    /// The title of the volume whose trash is being emptied.
    public var emptying: String?
    public var emptied: [String: TrashEmptied] = [:]
    public var trashProblems: [String: String] = [:]

    public init(kind: ToolSheet) {
        self.kind = kind
    }
}

public enum ToolsIntent: Equatable {
    case load
    case loaded([MacTool: ActionResult], trashes: [Trash]?)
    case loadFailed(String)
    case askToEmpty(Trash?)
    case empty(Trash)
    case trashEmptied(Trash, TrashEmptied)
    case trashFailed(Trash, String)
    case emptyingFinished
}

public struct ToolsFeature {
    let mac: MacControlling

    public init(mac: MacControlling) {
        self.mac = mac
    }

    public func reduce(_ state: inout ToolsState, _ intent: ToolsIntent) -> Effect<ToolsIntent> {
        switch intent {
        case .load:
            state.loading = true
            return load(state.kind)
        case .loaded(let results, let trashes):
            if let trashes {
                state.trashes = Dictionary(trashes.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
            }
            state.results = results
            state.problem = nil
            state.loading = false
        case .loadFailed(let message):
            if state.results.isEmpty { state.problem = message }
            state.loading = false
        case .askToEmpty(let trash):
            state.confirming = trash
        case .empty(let trash):
            state.confirming = nil
            state.emptying = trash.title
            state.trashProblems[trash.title] = nil
            state.emptied[trash.title] = nil
            return empty(trash)
        case .trashEmptied(let trash, let done):
            state.emptied[trash.title] = done
        case .trashFailed(let trash, let message):
            state.trashProblems[trash.title] = message
        case .emptyingFinished:
            state.emptying = nil
        }
        return .none
    }

    /// Every part in order; for the disk, also the trashes (if they can't be listed, there's no trash row).
    private func load(_ kind: ToolSheet) -> Effect<ToolsIntent> {
        .run { [mac] send in
            do {
                var fresh: [MacTool: ActionResult] = [:]
                for part in kind.parts {
                    fresh[part.tool] = try await mac.run(part.tool)
                }
                let trashes = kind == .disk ? ((try? await mac.trashes()) ?? []) : nil
                await send(.loaded(fresh, trashes: trashes))
            } catch {
                await send(.loadFailed(error.localizedDescription))
            }
        }
    }

    /// Empties it, then reloads the sheet and the dashboard (the free space changed).
    private func empty(_ trash: Trash) -> Effect<ToolsIntent> {
        .run { [mac] send in
            do {
                await send(.trashEmptied(trash, try await mac.emptyTrash(trash)))
                await send(.load)
                await mac.refresh()
            } catch {
                await send(.trashFailed(trash, error.localizedDescription))
            }
            await send(.emptyingFinished)
        }
    }
}
