import Foundation
@testable import RemoteKit
import Testing

// The control client against a fake channel: request matching, timeouts and events.

@MainActor
private final class FakeChannel {
    var sent: [ControlFrame] = []
    var failSends = false
    weak var client: ControlClient?

    func send(_ data: Data) throws {
        if failSends { throw RemoteError.notConnected }
        sent.append(try ControlFrame(data: data))
    }

    func respond(to index: Int, with response: ControlResponse) throws {
        guard case .request(let id, _) = sent[index] else { return }
        client?.receive(try ControlFrame.response(id: id, response).encoded())
    }
}

@MainActor
@Suite struct ControlClientTests {
    private func make() -> (ControlClient, FakeChannel) {
        let channel = FakeChannel()
        let client = ControlClient { data in try channel.send(data) }
        channel.client = client
        return (client, channel)
    }

    @Test func matchesResponsesByIDEvenOutOfOrder() async throws {
        let (client, channel) = make()
        async let first = client.request(.status)
        async let second = client.request(.listActions)
        try await waitUntil { channel.sent.count == 2 }
        // Answer the second one first.
        let requests = channel.sent.map { frame -> ControlRequest? in
            if case .request(_, let request) = frame { return request } else { return nil }
        }
        let actionsIndex = try #require(requests.firstIndex(of: .listActions))
        let statusIndex = try #require(requests.firstIndex(of: .status))
        try channel.respond(to: actionsIndex, with: .actions([]))
        try channel.respond(to: statusIndex, with: .ok)
        #expect(try await first == .ok)
        #expect(try await second == .actions([]))
    }

    @Test func remoteFailureBecomesAnError() async throws {
        let (client, channel) = make()
        let response = Task { try await client.request(.lockScreen) }
        try await waitUntil { channel.sent.count == 1 }
        try channel.respond(to: 0, with: .failure("No hay permiso"))
        await #expect(throws: RemoteError.remote("No hay permiso")) { try await response.value }
    }

    @Test func timesOutWhenTheMacNeverAnswers() async throws {
        let (client, _) = make()
        await #expect(throws: RemoteError.timeout) { try await client.request(.status, timeout: .milliseconds(100)) }
    }

    @Test func lateResponseAfterTimeoutIsIgnored() async throws {
        let (client, channel) = make()
        await #expect(throws: RemoteError.timeout) { try await client.request(.status, timeout: .milliseconds(50)) }
        try channel.respond(to: 0, with: .ok) // must not blow up
        async let again = client.request(.status)
        try await waitUntil { channel.sent.count == 2 }
        try channel.respond(to: 1, with: .ok)
        #expect(try await again == .ok)
    }

    @Test func sendFailureFailsTheRequestAtOnce() async throws {
        let (client, channel) = make()
        channel.failSends = true
        await #expect(throws: RemoteError.notConnected) { try await client.request(.status) }
    }

    @Test func cancelAllFailsEveryPendingRequest() async throws {
        let (client, channel) = make()
        let first = Task { try await client.request(.status) }
        let second = Task { try await client.request(.restart) }
        try await waitUntil { channel.sent.count == 2 }
        client.cancelAll()
        await #expect(throws: RemoteError.notConnected) { try await first.value }
        await #expect(throws: RemoteError.notConnected) { try await second.value }
    }

    @Test func deliversEventsAndIgnoresJunk() throws {
        let (client, _) = make()
        var received: [ControlEvent] = []
        client.onEvent = { received.append($0) }
        client.receive(Data("basura".utf8))
        client.receive(try ControlFrame.response(id: 999, .ok).encoded()) // unknown id
        client.receive(try ControlFrame.request(id: 1, .restart).encoded()) // the iPhone doesn't serve requests
        client.receive(try ControlFrame.event(.statusChanged(ControlProtocolCoverageTests.status)).encoded())
        #expect(received == [.statusChanged(ControlProtocolCoverageTests.status)])
    }

    @Test func requestIDsAreUnique() async throws {
        let (client, channel) = make()
        for round in 1...5 {
            async let response = client.request(.status)
            try await waitUntil { channel.sent.count == round }
            try channel.respond(to: channel.sent.count - 1, with: .ok)
            _ = try await response
        }
        let ids = channel.sent.compactMap { frame -> Int? in
            if case .request(let id, _) = frame { return id } else { return nil }
        }
        #expect(Set(ids).count == ids.count)
    }
}

@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now > deadline { throw RemoteError.timeout }
        try await Task.sleep(for: .milliseconds(10))
    }
}
