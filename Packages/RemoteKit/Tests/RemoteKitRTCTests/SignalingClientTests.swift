import Foundation
import Network
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

/// A local WebSocket server standing in for the signaling server: it records what clients send,
/// can push messages to them and can drop them. It only speaks WebSocket, so the client's
/// clock check (GET /time) times out after 5 s and the client falls back to its own clock.
final class FakeSignalingServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-signaling")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var texts: [String] = []
    private var accepted = 0

    /// Text messages received, in order (the client's «ping» keep-alives included).
    var received: [String] { lock.withLock { texts } }
    /// WebSocket connections opened so far.
    var connectionCount: Int { lock.withLock { accepted } }

    init() throws {
        let parameters = NWParameters.tcp
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        listener = try NWListener(using: parameters, on: .any)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
    }

    /// The server's URL once it's listening.
    @MainActor
    func url() async throws -> URL {
        try await waitUntil { (self.listener.port?.rawValue ?? 0) != 0 }
        let port = try #require(listener.port?.rawValue)
        return try #require(URL(string: "http://127.0.0.1:\(port)"))
    }

    func send(_ text: String) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        for connection in lock.withLock({ connections }) {
            connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
        }
    }

    /// Cuts every open connection, as a server restart or a network drop would.
    func dropAll() {
        let open = lock.withLock {
            let open = connections
            connections = []
            return open
        }
        for connection in open { connection.cancel() }
    }

    func stop() {
        dropAll()
        listener.cancel()
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        // Counted once the WebSocket handshake is done (the clock check's plain GET never gets there).
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, case .ready = state else { return }
            lock.withLock { self.accepted += 1 }
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if metadata?.opcode == .text, let data, let text = String(bytes: data, encoding: .utf8) {
                lock.withLock { self.texts.append(text) }
            }
            receive(on: connection)
        }
    }
}

/// The real client against the fake server: connecting, the room, signals, presence and reconnection.
@MainActor
@Suite(.serialized) struct SignalingClientTests {
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()

    private func client(_ server: URL, role: SignalingClient.Role = .mac) -> SignalingClient {
        SignalingClient(server: server, room: mac.deviceID, identity: role == .mac ? mac : phone, role: role)
    }

    @Test func connectsSendsTheRoomAndSignalsAndHearsPresence() async throws {
        let server = try FakeSignalingServer()
        defer { server.stop() }
        let client = client(try await server.url())
        var states: [SignalingClient.State] = []
        var inbound: [SignalingClient.Inbound] = []
        client.onState = { states.append($0) }
        client.onInbound = { inbound.append($0) }
        #expect(throws: RemoteError.notConnected) { try client.send(.bye, to: phone.deviceID) }

        client.configureRoom(.init(allowed: [phone.deviceID], pairingPass: "pase", pairingUntil: .now.addingTimeInterval(60)))
        client.start()
        try await waitUntil(timeout: .seconds(10)) { client.state == .connected }
        #expect(states == [.connecting, .connected])
        // Without the server's time, it signs with its own clock.
        #expect(client.clockOffset == nil)
        #expect(abs(client.now.timeIntervalSinceNow) < 1)

        try await waitUntil { server.received.contains { $0.contains(#""type":"room""#) } }
        #expect(server.received.first { $0.contains(#""type":"room""#) }?.contains(#""pass":"pase""#) == true)
        // A new configuration goes out at once.
        client.configureRoom(.init(allowed: []))
        try await waitUntil { server.received.contains { $0.contains(#""pairing":null"#) } }

        try client.send(.bye, to: phone.deviceID)
        try await waitUntil { server.received.contains { $0.contains(#""type":"signal""#) } }

        server.send(#"{"type":"presence","peer":"\#(phone.deviceID)","online":true}"#)
        server.send("pong")
        server.send(#"{"type":"error","code":"rate-limited"}"#)
        try await waitUntil { inbound.count == 2 }
        #expect(inbound == [.presence(peer: phone.deviceID, online: true), .error(code: "rate-limited", peer: nil)])

        client.stop()
        #expect(client.state == .disconnected)
        #expect(throws: RemoteError.notConnected) { try client.send(.bye, to: phone.deviceID) }
    }

    @Test func reconnectsAfterTheServerDropsIt() async throws {
        let server = try FakeSignalingServer()
        defer { server.stop() }
        let client = client(try await server.url(), role: .phone)
        client.start()
        try await waitUntil(timeout: .seconds(10)) { client.state == .connected }
        client.start()  // already connected: nothing changes
        #expect(server.connectionCount == 1)

        server.dropAll()
        try await waitUntil(timeout: .seconds(10)) { client.state != .connected }
        // The first retry comes after a second.
        try await waitUntil(timeout: .seconds(15)) { client.state == .connected && server.connectionCount == 2 }
        // Only the Mac configures a room.
        client.configureRoom(.init(allowed: ["x"]))
        #expect(!server.received.contains { $0.contains(#""type":"room""#) })
        client.stop()
    }

    @Test func aServerThatIsNotThereKeepsItDisconnectedUntilStopped() async throws {
        let client = client(try #require(URL(string: "http://127.0.0.1:9")))
        client.start()
        try await waitUntil(timeout: .seconds(10)) { client.state == .disconnected }
        client.stop()
        #expect(client.state == .disconnected)
    }
}
