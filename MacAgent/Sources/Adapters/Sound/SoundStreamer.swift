import AgentCore
import AVFoundation
import Foundation
import os
import RemoteKit
import RemoteKitRTC
@preconcurrency import ScreenCaptureKit

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "sound")

/// Whatever plays on the Mac (all apps except Mac Remote), compressed and distributed to the
/// iPhones listening. One capture even if several are listening.
///
/// Uses ScreenCaptureKit, so it needs the same permission as viewing the screen.
@MainActor
final class SoundStreamer: SoundSharing {
    var onStopped: ((String) -> Void)?

    private let fanout = SoundFanout()
    private var stream: SCStream?
    private var delegate: StreamDelegate?
    private var testTone: Task<Void, Never>?
    private var starting: Task<Void, Error>?

    var listeners: Set<String> { fanout.listenerIDs }

    func start(for listener: String, channel: AudioChannel) async throws {
        guard ScreenStreamer.hasCapturePermission else { throw Self.error(ScreenStreamer.missingPermission) }
        fanout.add(listener, lane: channel)
        do {
            try await ensureRunning()
        } catch {
            fanout.remove(listener)
            throw error
        }
    }

    func stop(for listener: String) {
        fanout.remove(listener)
        if fanout.isEmpty { stopCapture() }
    }

    func stopAll() {
        fanout.removeAll()
        stopCapture()
    }

    private func ensureRunning() async throws {
        if stream != nil || testTone != nil { return }
        if let starting { return try await starting.value }
        let task = Task { try await TestMode.isActive ? startTestTone() : startCapture() }
        starting = task
        defer { starting = nil }
        try await task.value
        InputInjector.recordForTests("sound start")
    }

    private func startCapture() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Self.error(ScreenStreamer.missingPermission)
        }
        guard let display = content.displays.first else { throw Self.error(ScreenStreamer.noDisplay) }

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = Int(AudioFormats.sampleRate)
        configuration.channelCount = 2
        // We only want the sound: the video, as little as possible.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 3

        let delegate = StreamDelegate { [weak self] message in
            Task { @MainActor in self?.captureStopped(message) }
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: delegate)
        try stream.addStreamOutput(fanout, type: .audio, sampleHandlerQueue: fanout.queue)
        do {
            try await stream.startCapture()
        } catch {
            throw Self.error(L("No se pudo capturar el sonido del Mac: \(error.localizedDescription)"))
        }
        self.stream = stream
        self.delegate = delegate
        log.info("Mandando el sonido del Mac")
    }

    /// Test mode: a 440 Hz tone, without ScreenCaptureKit.
    private func startTestTone() async throws {
        let fanout = fanout
        testTone = Task.detached {
            let format = AudioFormats.pcm(channels: 2)
            var phase = 0.0
            while !Task.isCancelled {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960),
                      let channels = buffer.floatChannelData else { return }
                buffer.frameLength = 960
                for frame in 0..<960 {
                    let value = Float(sin(phase) * 0.3)
                    channels[0][frame] = value
                    channels[1][frame] = value
                    phase += 2 * .pi * 440 / AudioFormats.sampleRate
                }
                fanout.queue.async { fanout.push(buffer) }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    private func stopCapture() {
        let wasRunning = stream != nil || testTone != nil
        testTone?.cancel()
        testTone = nil
        if let stream {
            Task { try? await stream.stopCapture() }
        }
        stream = nil
        delegate = nil
        fanout.reset()
        if wasRunning { InputInjector.recordForTests("sound stop") }
    }

    private func captureStopped(_ message: String) {
        guard stream != nil else { return }
        log.error("La captura de sonido se paró: \(message, privacy: .public)")
        stopAll()
        onStopped?(message)
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "SoundStreamer", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Encodes once and sends the same packet to each iPhone. All on its own queue.
private final class SoundFanout: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.joseojalvo.macremote.sound", qos: .userInteractive)
    private let lock = NSLock()
    private var lanes: [String: AudioChannel] = [:]
    private var encoder = OpusEncoder(stream: .macSound)

    var listenerIDs: Set<String> { lock.withLock { Set(lanes.keys) } }
    var isEmpty: Bool { lock.withLock { lanes.isEmpty } }

    func add(_ id: String, lane: AudioChannel) { lock.withLock { lanes[id] = lane } }
    func remove(_ id: String) { _ = lock.withLock { lanes.removeValue(forKey: id) } }
    func removeAll() { lock.withLock { lanes.removeAll() } }

    func reset() {
        queue.async { self.encoder = OpusEncoder(stream: .macSound) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let buffer = Self.pcm(from: sampleBuffer) else { return }
        push(buffer)
    }

    /// Always call from `queue`.
    func push(_ buffer: AVAudioPCMBuffer) {
        let targets = lock.withLock { Array(lanes.values) }
        guard !targets.isEmpty, let encoder else { return }
        for packet in encoder.encode(buffer) {
            for lane in targets { lane.send(packet) }
        }
    }

    private static func pcm(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = sampleBuffer.formatDescription,
              let streamDescription = description.audioStreamBasicDescription else { return nil }
        var asbd = streamDescription
        guard let format = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
