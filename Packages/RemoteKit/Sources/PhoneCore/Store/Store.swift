import Foundation
import Observation

/// The MVI loop of one feature: a single state value, changed only by `reduce(&state, intent)`,
/// plus the effects that reducer returns. Views read `state` and call `send`; they never mutate it.
///
///     let store = Store(DashboardState(), reduce: DashboardFeature(mac: mac).reduce)
///     store.send(.refresh)            // from a button
///     await store.perform(.refresh)   // from .refreshable / .task: waits, and cancels with the view
@MainActor
@Observable
public final class Store<FeatureState, Intent> {
    public private(set) var state: FeatureState

    @ObservationIgnored private let reducer: (inout FeatureState, Intent) -> Effect<Intent>
    /// Effects started with an id, so they can be replaced or cancelled.
    @ObservationIgnored private var identified: [String: Task<Void, Never>] = [:]
    /// Every effect still running (for `cancelAll` and `settle`).
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]

    public init(_ state: FeatureState, reduce: @escaping (inout FeatureState, Intent) -> Effect<Intent>) {
        self.state = state
        self.reducer = reduce
    }

    /// Reduces now (the view updates in the same frame) and starts the effects in the background.
    @discardableResult
    public func send(_ intent: Intent) -> Task<Void, Never> {
        start(reducer(&state, intent))
    }

    /// Reduces and waits for the effects, including the intents they send. Cancelling the caller
    /// (a view's `.task` going away) cancels them.
    public func perform(_ intent: Intent) async {
        let task = send(intent)
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Stops every effect (the feature is going away).
    public func cancelAll() {
        running.values.forEach { $0.cancel() }
        running = [:]
        identified = [:]
    }

    // periphery:ignore
    /// Waits until no effect is running (tests).
    public func settle() async {
        while let task = running.values.first {
            await task.value
        }
    }

    private func start(_ effect: Effect<Intent>) -> Task<Void, Never> {
        switch effect.operation {
        case .none:
            return Task {}
        case .immediate(let work):
            work()
            return Task {}
        case .cancel(let id):
            identified.removeValue(forKey: id)?.cancel()
            return Task {}
        case .merge(let effects):
            let tasks = effects.map(start)
            return Task {
                await withTaskCancellationHandler {
                    for task in tasks { await task.value }
                } onCancel: {
                    tasks.forEach { $0.cancel() }
                }
            }
        case .run(let id, let work):
            if let id { identified.removeValue(forKey: id)?.cancel() }
            let key = UUID()
            let send = Send<Intent>(
                perform: { [weak self] intent in await self?.perform(intent) },
                send: { [weak self] intent in self?.send(intent) }
            )
            let task = Task { [weak self] in
                await work(send)
                self?.finished(key, id: id)
            }
            running[key] = task
            if let id { identified[id] = task }
            return task
        }
    }

    private func finished(_ key: UUID, id: String?) {
        guard let task = running.removeValue(forKey: key) else { return }
        if let id, identified[id] == task { identified[id] = nil }
    }
}
