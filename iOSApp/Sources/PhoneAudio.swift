@preconcurrency import AVFoundation
import Foundation
import RemoteKit
import RemoteKitRTC
import os

private let audioLog = Logger(subsystem: "com.joseojalvo.macremote.ios", category: "audio")

/// El audio del iPhone con el Mac: oír lo que suena en el Mac y prestarle el micrófono.
///
/// Sale y entra por donde el iPhone tenga el audio: altavoz, auriculares o AirPods.
/// Con el micrófono encendido usa el modo de llamada de iOS (cancelación de eco), y el
/// sonido del Mac pasa a ir por el mismo motor para que el eco se cancele.
@MainActor
final class PhoneAudio {
    private(set) var hearing = false
    private(set) var talking = false

    private var engine = AVAudioEngine()
    private var playback: AudioPlayback?
    /// La conexión por la que va el audio. Se lee desde el hilo del micrófono, por eso va en una caja.
    private let lane = LaneBox()
    private let encodeQueue = DispatchQueue(label: "com.joseojalvo.macremote.mic", qos: .userInteractive)
    private var observers: [NSObjectProtocol] = []
    private var engineObserver: NSObjectProtocol?

    // Rehacer el motor lo cambia, y cada cambio avisa: sin freno, se rehace en bucle y el
    // iPhone se arrastra. Se ignoran los avisos que provoca la propia app, se agrupan los
    // que llegan juntos y, si aun así no para, se deja de insistir.
    private var quietUntil = Date.distantPast
    private var pendingRebuild: Task<Void, Never>?
    private var recentRebuilds: [Date] = []
    /// Veces que se ha rehecho el motor (para las pruebas y el registro).
    private(set) var rebuildCount = 0
    private var usesVoiceProcessing = false
    private var testTone: DispatchSourceTimer?

    var isActive: Bool { hearing || talking }

    init() {
        let center = NotificationCenter.default
        // Una llamada de teléfono o Siri cortan el audio: al terminar, se recupera solo.
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .ended
            Task { @MainActor in if ended { self?.rebuild() } }
        })
    }

    /// Engancha el audio a una conexión nueva (tras un corte, por ejemplo). No rehace el motor:
    /// solo cambia por dónde salen y entran los paquetes.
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

    // MARK: - Motor

    /// Conectar o quitar los AirPods cambia el formato del micrófono y para el motor: hay que rehacerlo.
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
            // Un motor tirado con la cancelación de eco puesta deja la sesión de audio a medias
            // y el siguiente no arranca (-10851).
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

    private func configure() throws {
        teardown()
        rebuildCount += 1
        // Lo que cambie mientras se configura (y justo después) lo ha provocado la app.
        quietUntil = .distantFuture
        defer { quietUntil = Date().addingTimeInterval(1) }
        guard isActive else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        let session = AVAudioSession.sharedInstance()
        if talking {
            // Modo llamada: micrófono de los AirPods (manos libres) y cancelación de eco.
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .defaultToSpeaker])
        } else {
            // Solo oír: calidad de música por los AirPods.
            try session.setCategory(.playback, mode: .default, options: [])
        }
        try session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)

        if talking {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            if format.sampleRate == 0, ProcessInfo.processInfo.arguments.contains("-uiTestReset") {
                // Simulador sin micrófono: un motor nuevo que no lo toque, y un tono hace de voz.
                engine = AVAudioEngine()
                startTestTone()
            } else {
                do {
                    try input.setVoiceProcessingEnabled(true)
                    usesVoiceProcessing = true
                } catch {
                    // Sin cancelación de eco se oye algo de eco en la llamada, pero se puede hablar.
                    audioLog.error("Sin cancelación de eco: \(error.localizedDescription, privacy: .public)")
                }
                try installMicrophoneTap()
                // En las pruebas, el simulador no oye nada por el micrófono: un tono hace de voz.
                if ProcessInfo.processInfo.arguments.contains("-uiTestReset") { startTestTone() }
            }
        }
        if hearing {
            guard let playback = AudioPlayback(stream: .macSound, engine: engine) else {
                throw RemoteError.remote("Este iPhone no puede reproducir el sonido del Mac.")
            }
            self.playback = playback
            lane.value?.onPacket { packet in playback.play(packet) }
        } else {
            // Sin nada que oír, el motor necesita una salida conectada para arrancar.
            _ = engine.mainMixerNode
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            audioLog.error("No arranca el audio (oír \(self.hearing), hablar \(self.talking)): \(error.localizedDescription, privacy: .public)")
            throw error
        }
        // Solo los avisos de este motor; los de otros (o de motores ya tirados) no cuentan.
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.engineConfigurationChanged() }
        }
        audioLog.notice("Audio: oír \(self.hearing), hablar \(self.talking), salida \(session.currentRoute.outputs.first?.portName ?? "?", privacy: .public)")
    }

    private func installMicrophoneTap() throws {
        let input = engine.inputNode
        // El formato del micrófono tal como queda tras activar la cancelación de eco.
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RemoteError.remote("El iPhone no tiene micrófono disponible ahora mismo.")
        }
        guard let encoder = OpusEncoder(stream: .phoneMicrophone) else {
            throw RemoteError.remote("Este iPhone no puede codificar el micrófono.")
        }
        let queue = encodeQueue
        let lane = self.lane
        input.installTap(onBus: 0, bufferSize: 960, format: nil) { buffer, _ in
            // El tap reutiliza el búfer: se copia antes de pasarlo a otra cola.
            guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
            queue.async {
                guard let target = lane.value else { return }
                for packet in encoder.encode(copy) { target.send(packet) }
            }
        }
    }

    /// Solo para las pruebas sin micrófono: 20 ms de tono cada 20 ms, como si alguien hablara.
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
            for frame in 0..<960 {
                buffer.floatChannelData![0][frame] = Float(sin(phase) * 0.3)
                phase += 2 * .pi * 300 / 48_000
            }
            guard let target = lane.value else { return }
            for packet in encoder.encode(buffer) { target.send(packet) }
        }
        timer.resume()
        testTone = timer
    }

    /// Por dónde suena ahora (para enseñarlo: «AirPods de Jose», «Altavoz»…).
    var routeName: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "iPhone"
    }
}

extension AVAudioPCMBuffer: @retroactive @unchecked Sendable {}

/// Referencia a la conexión que se puede leer desde cualquier hilo.
private final class LaneBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var _value: AudioLane?
    var value: AudioLane? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
