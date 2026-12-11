import Foundation

/// What a reducer asks the store to do after changing the state: nothing, some async work that
/// may send more intents, a synchronous side effect (input that must keep its order), or cancel
/// earlier work. Effects are values: the reducer stays pure and tests can run them with fakes.
public struct Effect<Intent> {
    enum Operation {
        case none
        /// Runs right away, inside `send`, on the main actor (ordered input events).
        case immediate(@MainActor () -> Void)
        /// Async work. With an id, starting it again (or `.cancel(id)`) cancels the previous run.
        case run(id: String?, @MainActor (Send<Intent>) async -> Void)
        case cancel(id: String)
        case merge([Effect<Intent>])
    }

    let operation: Operation

    public static var none: Effect { Effect(operation: .none) }

    public static func immediate(_ work: @escaping @MainActor () -> Void) -> Effect {
        Effect(operation: .immediate(work))
    }

    public static func run(id: String? = nil, _ work: @escaping @MainActor (Send<Intent>) async -> Void) -> Effect {
        Effect(operation: .run(id: id, work))
    }

    public static func cancel(id: String) -> Effect {
        Effect(operation: .cancel(id: id))
    }

    public static func merge(_ effects: Effect...) -> Effect {
        Effect(operation: .merge(effects))
    }
}

/// How an effect sends intents back. `await send(intent)` also waits for the effects that intent
/// starts (so tests and pull-to-refresh can wait for the whole flow); `send.start(intent)` reduces
/// right away, in order, and leaves its effects running (for loops that must keep listening).
@MainActor
public struct Send<Intent> {
    private let perform: @MainActor (Intent) async -> Void
    private let send: @MainActor (Intent) -> Void

    init(perform: @escaping @MainActor (Intent) async -> Void, send: @escaping @MainActor (Intent) -> Void) {
        self.perform = perform
        self.send = send
    }

    public func callAsFunction(_ intent: Intent) async {
        guard !Task.isCancelled else { return }
        await perform(intent)
    }

    public func start(_ intent: Intent) {
        guard !Task.isCancelled else { return }
        send(intent)
    }
}
