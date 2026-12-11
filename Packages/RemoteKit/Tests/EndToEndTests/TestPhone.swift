import AVFoundation
import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

/// Configuration left by scripts/test-all.sh: local signaling server and agent folder.
enum E2E {
    static let server = ProcessInfo.processInfo.environment["MACREMOTE_TEST_SIGNALING"].flatMap(URL.init(string:))
    static let home = ProcessInfo.processInfo.environment["MACREMOTE_TEST_HOME"].map { URL(fileURLWithPath: $0) }
    static var isConfigured: Bool { server != nil && home != nil }
    /// The agent's folder (only read when `isConfigured`: the suites are disabled otherwise).
    static var folder: URL { home ?? FileManager.default.temporaryDirectory }

    static var pairingLinkFile: URL { folder.appendingPathComponent("pairing-link.txt") }
    static var actionsFile: URL { folder.appendingPathComponent("actions.json") }
    static var trustedFile: URL { folder.appendingPathComponent("trusted-devices.json") }
    static var powerLog: URL { folder.appendingPathComponent("power.log") }
    static var pairingRequestFile: URL { folder.appendingPathComponent("pairing-request.json") }
    static var pairingDecisionFile: URL { folder.appendingPathComponent("pairing-decision") }
    static var lidClosedMarker: URL { folder.appendingPathComponent("lid-closed-available") }
    static var inputLog: URL { folder.appendingPathComponent("input.log") }

    /// Mouse, keyboard and screen sharing as logged by the agent.
    static func inputLines() -> [String] {
        (try? String(contentsOf: inputLog, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }

    static func clearInputLog() {
        try? FileManager.default.removeItem(at: inputLog)
    }

    /// The request the agent is currently showing for confirmation (phone, name, code).
    static func pairingRequest() -> [String: String]? {
        guard let data = try? Data(contentsOf: pairingRequestFile) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: String]
    }

    /// What someone sitting at the Mac would do: press Allow or Deny.
    static func decide(_ allow: Bool) throws {
        try Data((allow ? "allow" : "deny").utf8).write(to: pairingDecisionFile, options: .atomic)
    }

    /// The invite the agent currently has open.
    static func currentInvite() throws -> PairingInvite {
        try PairingInvite(linkString: try String(contentsOf: pairingLinkFile, encoding: .utf8))
    }

    /// Waits for the agent to publish an invite different from `previous`.
    @MainActor
    static func nextInvite(after previous: PairingInvite?) async throws -> PairingInvite {
        var invite: PairingInvite?
        try await waitUntil(timeout: .seconds(10)) {
            invite = try? currentInvite()
            return invite != nil && invite?.token != previous?.token
        }
        return try #require(invite)
    }

    static func trustedIDs() -> [String] {
        guard let data = try? Data(contentsOf: trustedFile),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { ($0["publicKey"] as? String).flatMap { Data(base64Encoded: $0) } }
            .map(DeviceIdentity.deviceID(for:))
    }

    static func writeActions(_ actions: [[String: Any]]) throws {
        try JSONSerialization.data(withJSONObject: actions).write(to: actionsFile, options: .atomic)
    }

    static func powerCommands() -> [String] {
        (try? String(contentsOf: powerLog, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }
}

/// A test iPhone: does the same as the app (PairingService and MacConnection) with the
/// same RemoteKit code, but without a UI.
@MainActor
final class TestPhone {
    let identity = DeviceIdentity()
    let name: String
    /// How far this iPhone's clock is off (to simulate a misconfigured one).
    let clockSkew: TimeInterval
    /// The server won't let it into the room (not paired or invalid invite).
    private(set) var notPaired = false
    /// The code the Mac showed to confirm this pairing.
    private(set) var codeShownOnMac: String?
    private(set) var macKey: Data?
    private(set) var macID: String?
    private var signaling: SignalingClient?
    private var link: PeerLink?
    private(set) var control: ControlClient?
    private var verifier: EnvelopeVerifier
    private(set) var signalsFromMac: [SignalMessage] = []
    private(set) var events: [ControlEvent] = []
    private(set) var macOnline = false

    init(name: String = "iPhone de pruebas", clockSkew: TimeInterval = 0) {
        self.name = name
        self.clockSkew = clockSkew
        verifier = EnvelopeVerifier(myID: identity.deviceID)
    }

    var linkState: PeerLink.State? { link?.state }

    // MARK: Pairing

    /// Learns about the Mac (as if it had scanned the QR) without actually pairing.
    func know(_ invite: PairingInvite) {
        macKey = invite.macKey
        macID = invite.macID
    }

    enum PairOutcome: Equatable { case accepted(String), rejected(String), refusedByServer }

    /// What the person at the Mac will do when the request appears (nil: nothing).
    enum Decision { case allow, deny }

    func pair(with invite: PairingInvite, token: Data? = nil, decision: Decision? = .allow) async throws -> PairOutcome {
        macKey = invite.macKey
        macID = invite.macID
        try await joinRoom(server: invite.server, pass: invite.roomPass)
        if notPaired { return .refusedByServer }
        let sentAt = signalsFromMac.count
        try #require(signaling).send(.pairRequest(token: token ?? invite.token, phoneName: name), to: invite.macID)

        // At the Mac: wait for this iPhone's request to show up, then decide.
        let myID = identity.deviceID
        let decider = Task { [weak self] in
            while !Task.isCancelled {
                if let request = E2E.pairingRequest(), request["phone"] == myID {
                    self?.codeShownOnMac = request["code"]
                    if let decision { try? E2E.decide(decision == .allow) }
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { decider.cancel() }

        var outcome: PairOutcome?
        try await waitUntil(timeout: .seconds(20)) {
            for message in signalsFromMac.dropFirst(sentAt) {
                if case .pairAccepted(let macName) = message { outcome = .accepted(macName) }
                if case .pairRejected(let reason) = message { outcome = .rejected(reason) }
            }
            if notPaired, outcome == nil { outcome = .refusedByServer }
            return outcome != nil
        }
        return try #require(outcome)
    }

    /// The code this iPhone shows while waiting for confirmation.
    func code(for invite: PairingInvite) -> String {
        PairingCode.make(macKey: invite.macKey, phoneKey: identity.publicKey, token: invite.token)
    }

    // MARK: Connecting

    /// Joins the Mac's room. Also returns if the server refuses it (`notPaired`).
    func joinRoom(server: URL, pass: String? = nil) async throws {
        guard signaling == nil, let macID else { return }
        notPaired = false
        let skew = clockSkew
        let client = SignalingClient(
            server: server, room: macID, identity: identity, role: .phone, roomPass: pass,
            clock: { Date().addingTimeInterval(skew) }
        )
        client.onInbound = { [weak self] inbound in self?.handle(inbound) }
        signaling = client
        client.start()
        try await waitUntil(timeout: .seconds(10)) { (client.state == .connected && self.macOnline) || self.notPaired }
        if notPaired {
            // Like the app: don't keep retrying.
            client.stop()
            signaling = nil
        }
    }

    var clockOffset: TimeInterval? { signaling?.clockOffset }

    /// Opens the WebRTC connection to the Mac. Returns false if the Mac doesn't answer.
    /// Language the Mac answers this phone in.
    var language = "es"

    @discardableResult
    func connect(timeout: Duration = .seconds(15)) async throws -> Bool {
        closeLink()
        let link = PeerLink(role: .offerer, iceServers: [])
        let control = ControlClient { [weak link] data in
            guard let link else { throw RemoteError.notConnected }
            try link.send(data)
        }
        control.onEvent = { [weak self] in self?.events.append($0) }
        link.onSignal = { [weak self] message in
            guard let self, let macID = self.macID else { return }
            try? self.signaling?.send(message, to: macID)
        }
        link.onMessage = { [weak control] in control?.receive($0) }
        self.link = link
        self.control = control
        try await link.start()
        do {
            try await waitUntil(timeout: timeout) { link.state == .connected }
            // Like the app: tell the Mac which language to answer in (the tests read Spanish).
            _ = try? await control.request(.setLanguage(language))
            return true
        } catch {
            return false
        }
    }

    func request(_ request: ControlRequest, timeout: Duration = .seconds(15)) async throws -> ControlResponse {
        guard let control else { throw RemoteError.notConnected }
        return try await control.request(request, timeout: timeout)
    }

    /// Starts counting the Mac screen frames arriving over the connection.
    func watchScreen() -> FrameCounter? {
        guard let track = link?.remoteVideoTrack else { return nil }
        let counter = FrameCounter()
        track.add(counter)
        return counter
    }

    /// Listens on the audio channel: decodes what arrives and counts what's audible.
    func listen() -> AudioMeter? {
        guard let link else { return nil }
        let meter = AudioMeter()
        link.audio.onPacket { packet in meter.receive(packet) }
        return meter
    }

    /// Speaks into the microphone: a tone, in 20 ms packets, for `seconds`.
    func speak(seconds: Double) async {
        guard let lane = link?.audio, let encoder = OpusEncoder(stream: .phoneMicrophone),
              let format = AudioFormats.pcm(channels: 1) else { return }
        var phase = 0.0
        for _ in 0..<Int(seconds * 50) {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960),
                  let samples = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = 960
            for frame in 0..<960 {
                samples[frame] = Float(sin(phase) * 0.3)
                phase += 2 * .pi * 300 / 48_000
            }
            for packet in encoder.encode(buffer) { lane.send(packet) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func send(_ input: InputEvent) throws {
        guard let control else { throw RemoteError.notConnected }
        try control.send(input)
    }

    func sendRaw(_ data: Data) throws {
        try link?.send(data)
    }

    func sendSignal(_ message: SignalMessage) throws {
        try signaling?.send(message, to: try #require(macID))
    }

    func closeLink() {
        control?.cancelAll()
        link?.close()
        link = nil
        control = nil
    }

    /// Closes only the signaling server connection; the direct connection stays open.
    func leaveSignalingOnly() {
        signaling?.stop()
        signaling = nil
        macOnline = false
    }

    func leave() {
        closeLink()
        signaling?.stop()
        signaling = nil
        macOnline = false
    }

    private func handle(_ inbound: SignalingClient.Inbound) {
        switch inbound {
        case .presence(let peer, let online):
            if peer == nil || peer == macID { macOnline = online }
        case .signal(let envelope):
            guard envelope.key == macKey, let now = signaling?.now, let body = try? verifier.open(envelope, now: now) else { return }
            signalsFromMac.append(body.message)
            Task { try? await self.link?.handle(body.message) }
        case .error(let code, _):
            if code == "not-paired" { notPaired = true }
        }
    }
}

@MainActor
func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now > deadline { throw RemoteError.timeout }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Counts what arrives on the audio channel and how loud it is.
final class AudioMeter: @unchecked Sendable {
    private let lock = NSLock()
    private let decoder = OpusDecoder(stream: .macSound)
    private var _packets = 0
    private var _loudPackets = 0
    private var _lastSequence: UInt32?

    var packets: Int { lock.withLock { _packets } }
    /// Packets that, once decoded, contain actual sound (not silence).
    var loudPackets: Int { lock.withLock { _loudPackets } }

    func receive(_ packet: AudioPacket) {
        var loud = false
        if let pcm = decoder?.decode(packet), let data = pcm.floatChannelData {
            var peak: Float = 0
            for i in 0..<Int(pcm.frameLength) { peak = max(peak, abs(data[0][i])) }
            loud = peak > 0.1
        }
        lock.withLock {
            _packets += 1
            if loud { _loudPackets += 1 }
            _lastSequence = packet.sequence
        }
    }
}
