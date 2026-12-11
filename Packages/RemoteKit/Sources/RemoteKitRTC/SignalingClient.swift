import Foundation
import Network
import RemoteKit

/// WebSocket connection to the signaling server, with automatic reconnection.
@MainActor
public final class SignalingClient {
    public enum Role: String, Sendable { case mac, phone }

    public enum State: Equatable, Sendable { case disconnected, connecting, connected }

    public enum Inbound: Sendable {
        case signal(SignedEnvelope)
        case presence(peer: String?, online: Bool)
        case error(code: String, peer: String?)
    }

    public private(set) var state: State = .disconnected {
        didSet { if oldValue != state { onState?(state) } }
    }

    /// What the Mac tells the server about its room: which iPhones may enter and, while
    /// a pairing is open, that invite's room password.
    public struct RoomConfig: Equatable, Sendable {
        public var allowed: [String]
        public var pairingPass: String?
        public var pairingUntil: Date?

        public init(allowed: [String], pairingPass: String? = nil, pairingUntil: Date? = nil) {
            self.allowed = allowed
            self.pairingPass = pairingPass
            self.pairingUntil = pairingUntil
        }
    }

    public var onState: ((State) -> Void)?
    public var onInbound: ((Inbound) -> Void)?

    private let server: URL
    private let room: String
    private let identity: DeviceIdentity
    private let role: Role
    private let roomPass: String?
    private let session: URLSession
    /// Local clock (injectable in tests to simulate a skewed clock).
    private let clock: @Sendable () -> Date
    /// Offset from the server's time. Both devices sign and verify using the
    /// server's time, so a skewed clock doesn't stop them from talking.
    public private(set) var clockOffset: TimeInterval?
    private var needsClockSync = true
    private var roomConfig: RoomConfig?

    private var task: URLSessionWebSocketTask?
    private var generation = 0
    private var wantsConnection = false
    private var retryDelay = SignalingWire.firstRetryDelay
    private var pingTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()

    public init(
        server: URL, room: String, identity: DeviceIdentity, role: Role, roomPass: String? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.server = server
        self.room = room
        self.identity = identity
        self.role = role
        self.roomPass = roomPass
        self.clock = clock
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)

        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkBecameAvailable() }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    deinit {
        pathMonitor.cancel()
    }

    public func start() {
        wantsConnection = true
        if state == .disconnected { connect() }
    }

    public func stop() {
        wantsConnection = false
        retryTask?.cancel()
        teardown()
    }

    /// Server time as seen by this device: the one used for signing and verifying.
    public var now: Date { clock().addingTimeInterval(clockOffset ?? 0) }

    /// Mac only. Stored and re-sent on every reconnection.
    public func configureRoom(_ config: RoomConfig) {
        roomConfig = config
        sendRoomConfig()
    }

    private func sendRoomConfig() {
        guard role == .mac, let config = roomConfig, let task, state == .connected,
              let text = SignalingWire.roomMessage(config, now: clock()) else { return }
        task.send(.string(text)) { _ in }
    }

    public func send(_ message: SignalMessage, to recipient: String) throws {
        guard let task, state == .connected else { throw RemoteError.notConnected }
        let envelope = try SignedEnvelope.seal(message, to: recipient, from: identity, now: now)
        let text = try SignalingWire.signalMessage(envelope, to: recipient)
        task.send(.string(text)) { _ in }
    }

    // MARK: - Connection

    private func connect() {
        teardown()
        generation += 1
        let current = generation
        state = .connecting

        guard needsClockSync else {
            openSocket(generation: current)
            return
        }
        let server = server
        let clock = clock
        Task { [weak self] in
            let offset = await Self.measureClockOffset(server: server, clock: clock)
            guard let self, self.generation == current else { return }
            if let offset {
                self.clockOffset = offset
                self.needsClockSync = false
            }
            self.openSocket(generation: current)
        }
    }

    /// Asks the server for the time (GET /time) and computes the offset from the local clock.
    /// nil if it doesn't answer: the local clock is used as is and it retries on the next connection.
    nonisolated static func measureClockOffset(server: URL, clock: @Sendable () -> Date) async -> TimeInterval? {
        guard let url = SignalingWire.endpoint(server, secure: "https", plain: "http", path: "/time")?.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "GET"
        let sent = clock()
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return SignalingWire.clockOffset(timeResponse: data, sent: sent, received: clock())
    }

    private func openSocket(generation current: Int) {
        guard let url = try? webSocketURL() else {
            state = .disconnected
            scheduleRetry()
            return
        }
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 256 * 1024
        self.task = task
        task.resume()

        receive(on: task, generation: current)
        // An initial ping confirms the handshake went through.
        task.sendPing { [weak self] error in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if error == nil {
                    self.markConnected(generation: current)
                } else {
                    self.connectionFailed(generation: current)
                }
            }
        }
    }

    /// Called by the initial pong or the first message received, whichever comes first:
    /// the server sends presence as soon as it accepts the connection.
    private func markConnected(generation current: Int) {
        guard generation == current, state == .connecting else { return }
        state = .connected
        retryDelay = SignalingWire.firstRetryDelay
        startPinging(generation: current)
        sendRoomConfig()
    }

    private func receive(on task: URLSessionWebSocketTask, generation current: Int) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                switch result {
                case .success(let message):
                    self.markConnected(generation: current)
                    if case .string(let text) = message { self.handle(text) }
                    self.receive(on: task, generation: current)
                case .failure:
                    self.connectionFailed(generation: current)
                }
            }
        }
    }

    private func startPinging(generation current: Int) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard let self, self.generation == current, let task = self.task else { return }
                task.send(.string("ping")) { _ in }
            }
        }
    }

    private func connectionFailed(generation current: Int) {
        guard generation == current else { return }
        // The server may have rejected it because of the signed time: measure it again.
        needsClockSync = true
        teardown()
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard wantsConnection else { return }
        retryTask?.cancel()
        let delay = retryDelay
        retryDelay = SignalingWire.nextRetryDelay(after: retryDelay)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.wantsConnection, self.state == .disconnected else { return }
            self.connect()
        }
    }

    private func networkBecameAvailable() {
        // When switching networks (Wi-Fi → 4G) we don't wait for the next retry.
        guard wantsConnection, state == .disconnected else { return }
        retryDelay = SignalingWire.firstRetryDelay
        retryTask?.cancel()
        connect()
    }

    private func teardown() {
        generation += 1
        pingTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        state = .disconnected
    }

    private func handle(_ text: String) {
        guard let inbound = SignalingWire.parse(text) else { return }
        onInbound?(inbound)
    }

    /// Generated on every attempt: it carries the signed time, which the server only accepts for 2 minutes.
    private func webSocketURL() throws -> URL {
        try Self.webSocketURL(server: server, room: room, identity: identity, role: role, roomPass: roomPass, now: now)
    }

    public static func webSocketURL(
        server: URL, room: String, identity: DeviceIdentity, role: Role, roomPass: String? = nil, now: Date = .now
    ) throws -> URL {
        guard var components = SignalingWire.endpoint(server, secure: "wss", plain: "ws", path: "/ws") else {
            throw RemoteError.notConnected
        }
        components.queryItems = try SignalingAuth.queryItems(room: room, role: role.rawValue, identity: identity, now: now)
            + (roomPass.map { [URLQueryItem(name: "pair", value: $0)] } ?? [])
        guard let url = components.url else { throw RemoteError.notConnected }
        return url
    }
}
