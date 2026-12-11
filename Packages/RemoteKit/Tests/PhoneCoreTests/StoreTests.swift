@testable import PhoneCore
import Testing

/// Waits (a bounded number of turns) until `condition` holds: for effects that listen to a stream.
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

private enum CounterIntent: Equatable {
    case add(Int)
    case addLater(Int)
    case addTwiceInOrder
    case slow
    case cancelSlow
    case log(String)
    case both
}

private struct Counter: Equatable {
    var total = 0
    var log: [String] = []
}

@MainActor
private func counterReduce(_ state: inout Counter, _ intent: CounterIntent) -> Effect<CounterIntent> {
    switch intent {
    case .add(let value):
        state.total += value
        return .none
    case .addLater(let value):
        return .run { send in await send(.add(value)) }
    case .addTwiceInOrder:
        return .immediate { counterLog.append("immediate") }
    case .slow:
        return .run(id: "slow") { send in
            await forever(.seconds(1))
            await send(.log("slow finished"))
        }
    case .cancelSlow:
        return .cancel(id: "slow")
    case .log(let text):
        state.log.append(text)
        return .none
    case .both:
        return .merge(.run { send in await send(.add(1)) }, .run { send in await send(.add(2)) })
    }
}

@MainActor private var counterLog: [String] = []

@MainActor
@Suite("MVI store")
struct StoreTests {
    @Test func reducesRightAwayAndWaitsForEffects() async {
        let store = Store(Counter(), reduce: counterReduce)
        store.send(.add(2))
        #expect(store.state.total == 2)
        await store.perform(.addLater(3))
        #expect(store.state.total == 5)
        await store.perform(.both)
        #expect(store.state.total == 8)
    }

    @Test func immediateEffectsRunInsideSend() {
        counterLog = []
        let store = Store(Counter(), reduce: counterReduce)
        store.send(.addTwiceInOrder)
        #expect(counterLog == ["immediate"])
    }

    @Test func effectsWithAnIdCanBeCancelled() async {
        let store = Store(Counter(), reduce: counterReduce)
        store.send(.slow)
        store.send(.cancelSlow)
        await store.settle()
        #expect(store.state.log.isEmpty)

        // Starting it again replaces the earlier run.
        store.send(.slow)
        store.send(.slow)
        store.cancelAll()
        await store.settle()
        #expect(store.state.log.isEmpty)
    }

    @Test func cancellingTheCallerCancelsTheEffect() async {
        let store = Store(Counter(), reduce: counterReduce)
        let task = Task { await store.perform(.slow) }
        await Task.yield()
        task.cancel()
        await task.value
        #expect(store.state.log.isEmpty)
    }
}

@Suite struct LiveClockTests {
    @Test func sleepsForRealAndReturnsWhenCancelled() async {
        let started = ContinuousClock.now
        await Clock.live(.milliseconds(20))
        #expect(ContinuousClock.now - started >= .milliseconds(20))
        let cancelled = Task { await Clock.live(.seconds(30)) }
        cancelled.cancel()
        await cancelled.value
    }
}
