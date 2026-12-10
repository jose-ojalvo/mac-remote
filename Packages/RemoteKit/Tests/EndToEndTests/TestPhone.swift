import AVFoundation
import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC

/// Configuración que deja scripts/test-all.sh: servidor de enlace local y carpeta del agente.
enum E2E {
    static let server = ProcessInfo.processInfo.environment["MACREMOTE_TEST_SIGNALING"].flatMap(URL.init(string:))
    static let home = ProcessInfo.processInfo.environment["MACREMOTE_TEST_HOME"].map { URL(fileURLWithPath: $0) }
    static var isConfigured: Bool { server != nil && home != nil }

    static var pairingLinkFile: URL { home!.appendingPathComponent("pairing-link.txt") }
    static var actionsFile: URL { home!.appendingPathComponent("actions.json") }
    static var trustedFile: URL { home!.appendingPathComponent("trusted-devices.json") }
    static var powerLog: URL { home!.appendingPathComponent("power.log") }
    static var pairingRequestFile: URL { home!.appendingPathComponent("pairing-request.json") }
    static var pairingDecisionFile: URL { home!.appendingPathComponent("pairing-decision") }
    static var lidClosedMarker: URL { home!.appendingPathComponent("lid-closed-available") }
    static var inputLog: URL { home!.appendingPathComponent("input.log") }

    /// Ratón, teclado y pantalla compartida tal como los anotó el agente.
    static func inputLines() -> [String] {
        (try? String(contentsOf: inputLog, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }

    static func clearInputLog() {
        try? FileManager.default.removeItem(at: inputLog)
    }

    /// La solicitud que el agente enseña ahora mismo para confirmar (phone, name, code).
    static func pairingRequest() -> [String: String]? {
        guard let data = try? Data(contentsOf: pairingRequestFile) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: String]
    }

    /// Lo que haría alguien delante del Mac: pulsar Permitir o Rechazar.
    static func decide(_ allow: Bool) throws {
        try Data((allow ? "allow" : "deny").utf8).write(to: pairingDecisionFile, options: .atomic)
    }

    /// La invitación que el agente tiene abierta ahora mismo.
    static func currentInvite() throws -> PairingInvite {
        try PairingInvite(linkString: String(decoding: try Data(contentsOf: pairingLinkFile), as: UTF8.self))
    }

    /// Espera a que el agente publique una invitación distinta de `previous`.
    @MainActor
    static func nextInvite(after previous: PairingInvite?) async throws -> PairingInvite {
        var invite: PairingInvite?
        try await waitUntil(timeout: .seconds(10)) {
            invite = try? currentInvite()
            return invite != nil && invite?.token != previous?.token
        }
        return invite!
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

/// Un iPhone de pruebas: hace lo mismo que la app (PairingService y MacConnection) con el
/// mismo código de RemoteKit, pero sin interfaz.
@MainActor
final class TestPhone {
    let identity = DeviceIdentity()
    let name: String
    /// Cuánto se desvía el reloj de este iPhone (para simular uno mal puesto).
    let clockSkew: TimeInterval
    /// El servidor no le deja entrar en la sala (no emparejado o invitación no válida).
    private(set) var notPaired = false
    /// El código que el Mac enseñó para confirmar este emparejamiento.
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

    // MARK: Emparejar

    /// Conoce al Mac (como si hubiera visto el QR) sin llegar a emparejarse.
    func know(_ invite: PairingInvite) {
        macKey = invite.macKey
        macID = invite.macID
    }

    enum PairOutcome: Equatable { case accepted(String), rejected(String), refusedByServer }

    /// Lo que hará la persona delante del Mac cuando aparezca la solicitud (nil: nada).
    enum Decision { case allow, deny }

    func pair(with invite: PairingInvite, token: Data? = nil, decision: Decision? = .allow) async throws -> PairOutcome {
        macKey = invite.macKey
        macID = invite.macID
        try await joinRoom(server: invite.server, pass: invite.roomPass)
        if notPaired { return .refusedByServer }
        let sentAt = signalsFromMac.count
        try signaling!.send(.pairRequest(token: token ?? invite.token, phoneName: name), to: invite.macID)

        // Delante del Mac: espera a ver la solicitud de este iPhone y decide.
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
        return outcome!
    }

    /// El código que enseña este iPhone mientras espera la confirmación.
    func code(for invite: PairingInvite) -> String {
        PairingCode.make(macKey: invite.macKey, phoneKey: identity.publicKey, token: invite.token)
    }

    // MARK: Conectar

    /// Entra en la sala del Mac. Vuelve también si el servidor no le deja (`notPaired`).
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
            // Como la app: no insiste.
            client.stop()
            signaling = nil
        }
    }

    var clockOffset: TimeInterval? { signaling?.clockOffset }

    /// Abre la conexión WebRTC con el Mac. Devuelve false si el Mac no contesta.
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
            return true
        } catch {
            return false
        }
    }

    func request(_ request: ControlRequest, timeout: Duration = .seconds(15)) async throws -> ControlResponse {
        guard let control else { throw RemoteError.notConnected }
        return try await control.request(request, timeout: timeout)
    }

    /// Empieza a contar los fotogramas de la pantalla del Mac que llegan por la conexión.
    func watchScreen() -> FrameCounter? {
        guard let track = link?.remoteVideoTrack else { return nil }
        let counter = FrameCounter()
        track.add(counter)
        return counter
    }

    /// Escucha el canal de audio: decodifica lo que llega y cuenta lo que se oye.
    func listen() -> AudioMeter? {
        guard let link else { return nil }
        let meter = AudioMeter()
        link.audio.onPacket { packet in meter.receive(packet) }
        return meter
    }

    /// Habla por el micrófono: un tono, en paquetes de 20 ms, durante `seconds`.
    func speak(seconds: Double) async {
        guard let lane = link?.audio, let encoder = OpusEncoder(stream: .phoneMicrophone) else { return }
        let format = AudioFormats.pcm(channels: 1)
        var phase = 0.0
        for _ in 0..<Int(seconds * 50) {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960)!
            buffer.frameLength = 960
            for frame in 0..<960 {
                buffer.floatChannelData![0][frame] = Float(sin(phase) * 0.3)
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
        try signaling?.send(message, to: macID!)
    }

    func closeLink() {
        control?.cancelAll()
        link?.close()
        link = nil
        control = nil
    }

    /// Cierra solo la conexión con el servidor de enlace; la conexión directa sigue abierta.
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

/// Cuenta lo que llega por el canal de audio y cuánto suena.
final class AudioMeter: @unchecked Sendable {
    private let lock = NSLock()
    private let decoder = OpusDecoder(stream: .macSound)
    private var _packets = 0
    private var _loudPackets = 0
    private var _lastSequence: UInt32?

    var packets: Int { lock.withLock { _packets } }
    /// Paquetes que, decodificados, tienen sonido de verdad (no silencio).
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
