@preconcurrency import AVFoundation
import Foundation
import os
import RemoteKit
import RemoteKitRTC

private let audioLog = Logger(subsystem: "com.joseojalvo.macremote.ios", category: "audio")

/// iPhone audio with the Mac: hear what's playing on the Mac and lend it the microphone.
///
/// Goes out and comes in wherever the iPhone has its audio: speaker, headphones or AirPods.
/// With the microphone on it uses iOS's call mode (echo cancellation), and the
/// Mac's sound switches to the same engine so the echo gets cancelled.
@MainActor
final class PhoneAudio {
    private(set) var hearing = false
    private(set) var talking = false

    private var engine = AVAudioEngine()
    private var playback: AudioPlayback?
    /// The connection the audio goes through. Read from the microphone thread, hence the box.
    private let lane = LaneBox()
    private let encodeQueue = DispatchQueue(label: "com.joseojalvo.macremote.mic", qos: .userInteractive)
    private var observers: [NSObjectProtocol] = []
    private var engineObserver: NSObjectProtocol?

    // Rebuilding the engine changes it, and every change sends a notification: unchecked, it rebuilds in a loop and the
    // iPhone crawls. Notifications caused by the app itself are ignored, ones arriving together
    // are grouped and, if it still doesn't stop, we give up.
    private var quietUntil = Date.distantPast
    private var pendingRebuild: Task<Void, Never>?
    private var recentRebuilds: [Date] = []
    /// Times the engine has been rebuilt (for tests and logging).
    private(set) var rebuildCount = 0
    private var usesVoiceProcessing = false
    private var testTone: DispatchSourceTimer?

    var isActive: Bool { hearing || talking }

    init() {
        let center = NotificationCenter.default
        // A phone call or Siri cuts the audio: when it ends, it recovers on its own.
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let ended = type == .ended
            Task { @MainActor in if ended { self?.rebuild() } }
        })
    }

    /// Hooks the audio to a new connection (after a drop, for example). Doesn't rebuild the engine:
    /// it only changes where packets go out and come in.
    func attach(_ newLane: AudioLane) {
        guard newLane !== lane.value else { return }
        lane.value?.onPacket(nil)
        lane.value = newLane
        if let playback { newLane.onPacket { packet in playback.play(packet) } }
    }

    func detach() {
        lane.value?.onPacket(nil)
        lane.value = nil
    }

    func set(hearing: Bool, talking: Bool) throws {
        guard hearing != self.hearing || talking != self.talking else { return }
        self.hearing = hearing
        self.talking = talking
        recentRebuilds = []
        try configure()
    }

    func stopAll() {
        hearing = false
        talking = false
        teardown()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Engine

    /// Connecting or removing AirPods changes the microphone format and stops the engine: it has to be rebuilt.
    private func engineConfigurationChanged() {
        guard isActive, Date() >= quietUntil else { return }
        pendingRebuild?.cancel()
        pendingRebuild = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.rebuild()
        }
    }

    private func rebuild() {
        guard isActive else { return }
        let now = Date()
        recentRebuilds = recentRebuilds.filter { now.timeIntervalSince($0) < 10 } + [now]
        guard recentRebuilds.count <= 4 else {
            audioLog.error("El audio cambia sin parar: dejo de rehacerlo hasta que se vuelva a encender")
            return
        }
        do {
            try configure()
        } catch {
            audioLog.error("No se pudo rehacer el audio: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func teardown() {
        testTone?.cancel()
        testTone = nil
        pendingRebuild?.cancel()
        pendingRebuild = nil
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        if usesVoiceProcessing {
            engine.inputNode.removeTap(onBus: 0)
            // An engine discarded with echo cancellation on leaves the audio session half set up
            // and the next one won't start (-10851).
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            usesVoiceProcessing = false
        } else if talking || engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
        }
        playback?.stop()
        playback = nil
        engine.stop()
        engine = AVAudioEngine()
        lane.value?.onPacket(nil)
    }

    /// The microphone with echo cancellation (or, in UI tests, a tone standing in for voice).
    private func configureMicrophone() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        if format.sampleRate == 0, ProcessInfo.processInfo.arguments.contains("-uiTestReset") {
            // Simulator without a microphone: a new engine that doesn't touch it, and a tone stands in for voice.
            engine = AVAudioEngine()
            startTestTone()
            return
        }
        do {
            try input.setVoiceProcessingEnabled(true)
            usesVoiceProcessing = true
        } catch {
            // Without echo cancellation there's some echo on the call, but you can talk.
            audioLog.error("Sin cancelación de eco: \(error.localizedDescription, privacy: .public)")
        }
        try installMicrophoneTap()
        // In tests the simulator hears nothing through the microphone: a tone stands in for voice.
        if ProcessInfo.processInfo.arguments.contains("-uiTestReset") { startTestTone() }
    }

    private func configure() throws {
        teardown()
        rebuildCount += 1
        // Whatever changes while configuring (and right after) was caused by the app.
        quietUntil = .distantFuture
        defer { quietUntil = Date().addingTimeInterval(1) }
        guard isActive else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        let session = AVAudioSession.sharedInstance()
        if talking {
            // Call mode: AirPods microphone (hands-free) and echo cancellation.
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .defaultToSpeaker])
        } else {
            // Listen only: music quality over AirPods.
            try session.setCategory(.playback, mode: .default, options: [])
        }
        try session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)

        if talking { try configureMicrophone() }
        if hearing {
            guard let playback = AudioPlayback(stream: .macSound, engine: engine) else {
                throw RemoteError.remote(L("Este iPhone no puede reproducir el sonido del Mac."))
            }
            self.playback = playback
            lane.value?.onPacket { packet in playback.play(packet) }
        } else {
            // With nothing to hear, the engine needs a connected output to start.
            _ = engine.mainMixerNode
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            let reason = error.localizedDescription
            audioLog.error("No arranca el audio (oír \(self.hearing), hablar \(self.talking)): \(reason, privacy: .public)")
            throw error
        }
        // Only this engine's notifications; those from others (or from discarded engines) don't count.
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.engineConfigurationChanged() }
        }
        let output = session.currentRoute.outputs.first?.portName ?? "?"
        audioLog.notice("Audio: oír \(self.hearing), hablar \(self.talking), salida \(output, privacy: .public)")
    }

    private func installMicrophoneTap() throws {
        let input = engine.inputNode
        // The microphone format as it ends up after enabling echo cancellation.
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RemoteError.remote(L("El iPhone no tiene micrófono disponible ahora mismo."))
        }
        guard let encoder = OpusEncoder(stream: .phoneMicrophone) else {
            throw RemoteError.remote(L("Este iPhone no puede codificar el micrófono."))
        }
        let queue = encodeQueue
        let lane = self.lane
        input.installTap(onBus: 0, bufferSize: 960, format: nil) { buffer, _ in
            // The tap reuses the buffer: copy it before handing it to another queue.
            guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
            queue.async {
                guard let target = lane.value else { return }
                for packet in encoder.encode(copy) { target.send(packet) }
            }
        }
    }

    /// Only for tests without a microphone: 20 ms of tone every 20 ms, as if someone were speaking.
    private func startTestTone() {
        guard let encoder = OpusEncoder(stream: .phoneMicrophone) else { return }
        let lane = self.lane
        let format = AudioFormats.pcm(channels: 1)
        var phase = 0.0
        let timer = DispatchSource.makeTimerSource(queue: encodeQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960) else { return }
            buffer.frameLength = 960
            guard let channel = buffer.floatChannelData?[0] else { return }
            for frame in 0..<960 {
                channel[frame] = Float(sin(phase) * 0.3)
                phase += 2 * .pi * 300 / 48_000
            }
            guard let target = lane.value else { return }
            for packet in encoder.encode(buffer) { target.send(packet) }
        }
        timer.resume()
        testTone = timer
    }

    /// Where it's playing now (to show it: «AirPods de Ana» (Ana's AirPods), «Altavoz» (Speaker)…).
    var routeName: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "iPhone"
    }
}

extension AVAudioPCMBuffer: @retroactive @unchecked Sendable {}

/// Reference to the connection that can be read from any thread.
private final class LaneBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var _value: AudioLane?
    var value: AudioLane? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
