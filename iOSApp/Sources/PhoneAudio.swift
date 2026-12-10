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
    private weak var lane: AudioLane?
    private let encodeQueue = DispatchQueue(label: "com.joseojalvo.macremote.mic", qos: .userInteractive)
    private var observers: [NSObjectProtocol] = []

    var isActive: Bool { hearing || talking }

    init() {
        let center = NotificationCenter.default
        // Una llamada de teléfono o Siri cortan el audio: al terminar, se recupera solo.
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .ended
            Task { @MainActor in if ended { self?.rebuild() } }
        })
        // Conectar o quitar los AirPods cambia el formato del micrófono: se rehace el motor.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        })
    }

    /// Engancha el audio a una conexión nueva (tras un corte, por ejemplo).
    func attach(_ lane: AudioLane) {
        self.lane = lane
        rebuild()
    }

    func detach() {
        lane?.onPacket(nil)
        lane = nil
    }

    func set(hearing: Bool, talking: Bool) throws {
        guard hearing != self.hearing || talking != self.talking else { return }
        self.hearing = hearing
        self.talking = talking
        try configure()
    }

    func stopAll() {
        hearing = false
        talking = false
        teardown()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Motor

    private func rebuild() {
        guard isActive else { return }
        do {
            try configure()
        } catch {
            audioLog.error("No se pudo rehacer el audio: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func teardown() {
        engine.inputNode.removeTap(onBus: 0)
        playback?.stop()
        playback = nil
        engine.stop()
        engine = AVAudioEngine()
        lane?.onPacket(nil)
    }

    private func configure() throws {
        teardown()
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
            try engine.inputNode.setVoiceProcessingEnabled(true)
            installMicrophoneTap()
        }
        if hearing {
            guard let playback = AudioPlayback(stream: .macSound, engine: engine) else {
                throw RemoteError.remote("Este iPhone no puede reproducir el sonido del Mac.")
            }
            self.playback = playback
            lane?.onPacket { packet in playback.play(packet) }
        } else {
            // Sin nada que oír, el motor necesita una salida conectada para arrancar.
            _ = engine.mainMixerNode
        }
        engine.prepare()
        try engine.start()
        audioLog.notice("Audio: oír \(self.hearing), hablar \(self.talking), salida \(session.currentRoute.outputs.first?.portName ?? "?", privacy: .public)")
    }

    private func installMicrophoneTap() {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let encoder = OpusEncoder(stream: .phoneMicrophone) else { return }
        let queue = encodeQueue
        let lane = self.lane
        input.installTap(onBus: 0, bufferSize: 960, format: format) { buffer, _ in
            // El tap reutiliza el búfer: se copia antes de pasarlo a otra cola.
            guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
            queue.async {
                for packet in encoder.encode(copy) { lane?.send(packet) }
            }
        }
    }

    /// Por dónde suena ahora (para enseñarlo: «AirPods de Jose», «Altavoz»…).
    var routeName: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "iPhone"
    }
}

extension AVAudioPCMBuffer: @retroactive @unchecked Sendable {}
