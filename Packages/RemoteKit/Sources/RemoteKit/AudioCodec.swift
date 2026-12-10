@preconcurrency import AVFoundation
import Foundation

/// Audio entre el Mac y el iPhone: Opus a 48 kHz en paquetes de 20 ms por un canal de datos
/// sin reenvíos (un paquete perdido se salta: más vale un chasquido que retraso).
public enum AudioStream: UInt8, Sendable {
    /// Lo que suena en el Mac, hacia el iPhone.
    case macSound = 0
    /// El micrófono del iPhone (o de los AirPods), hacia el Mac.
    case phoneMicrophone = 1

    public var channels: Int { self == .macSound ? 2 : 1 }
    public var bitRate: Int { self == .macSound ? 96_000 : 32_000 }
}

/// Un paquete: 1 byte de flujo, 4 de número de secuencia y el Opus.
public struct AudioPacket: Equatable, Sendable {
    public var stream: AudioStream
    public var sequence: UInt32
    public var payload: Data

    public static let maxPayload = 1_400

    public init(stream: AudioStream, sequence: UInt32, payload: Data) {
        self.stream = stream
        self.sequence = sequence
        self.payload = payload
    }

    public var encoded: Data {
        var data = Data(capacity: 5 + payload.count)
        data.append(stream.rawValue)
        withUnsafeBytes(of: sequence.bigEndian) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    public init?(_ data: Data) {
        guard data.count > 5, data.count <= 5 + Self.maxPayload,
              let stream = AudioStream(rawValue: data[data.startIndex]) else { return nil }
        let bytes = [UInt8](data.prefix(5))
        self.stream = stream
        self.sequence = UInt32(bytes[1]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 8 | UInt32(bytes[4])
        self.payload = Data(data.dropFirst(5))
    }
}

public enum AudioFormats {
    public static let sampleRate = 48_000.0
    /// 20 ms a 48 kHz.
    public static let framesPerPacket: AVAudioFrameCount = 960

    public static func pcm(channels: Int) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: false)!
    }

    public static func opus(channels: Int) -> AVAudioFormat {
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(framesPerPacket), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0, mReserved: 0
        )
        return AVAudioFormat(streamDescription: &description)!
    }
}

/// Convierte audio de cualquier formato a paquetes Opus de 20 ms.
/// No es seguro entre hilos: úsalo siempre desde la misma cola.
public final class OpusEncoder: @unchecked Sendable {
    public let stream: AudioStream
    private let pcmFormat: AVAudioFormat
    private let encoder: AVAudioConverter
    private var resampler: AVAudioConverter?
    /// Muestras pendientes de completar un paquete, por canal.
    private var pending: [[Float]]
    private var sequence: UInt32 = 0

    public init?(stream: AudioStream) {
        self.stream = stream
        pcmFormat = AudioFormats.pcm(channels: stream.channels)
        guard let encoder = AVAudioConverter(from: pcmFormat, to: AudioFormats.opus(channels: stream.channels)) else { return nil }
        encoder.bitRate = stream.bitRate
        self.encoder = encoder
        pending = Array(repeating: [], count: stream.channels)
    }

    /// Mete audio y devuelve los paquetes completos que salgan (0, 1 o varios).
    public func encode(_ buffer: AVAudioPCMBuffer) -> [AudioPacket] {
        guard let pcm = toPCM(buffer), let data = pcm.floatChannelData else { return [] }
        let frames = Int(pcm.frameLength)
        for channel in 0..<stream.channels {
            pending[channel].append(contentsOf: UnsafeBufferPointer(start: data[channel], count: frames))
        }
        var packets: [AudioPacket] = []
        let size = Int(AudioFormats.framesPerPacket)
        while pending[0].count >= size {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AudioFormats.framesPerPacket) else { break }
            chunk.frameLength = AudioFormats.framesPerPacket
            for channel in 0..<stream.channels {
                pending[channel].withUnsafeBufferPointer { source in
                    chunk.floatChannelData![channel].update(from: source.baseAddress!, count: size)
                }
                pending[channel].removeFirst(size)
            }
            if let payload = compress(chunk) {
                packets.append(AudioPacket(stream: stream, sequence: sequence, payload: payload))
                sequence &+= 1
            }
        }
        return packets
    }

    /// Pasa el audio de entrada (otra frecuencia, entero, intercalado, otros canales) al formato del códec.
    private func toPCM(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == pcmFormat { return buffer }
        if resampler?.inputFormat != buffer.format {
            resampler = AVAudioConverter(from: buffer.format, to: pcmFormat)
            if buffer.format.channelCount > pcmFormat.channelCount {
                // Mezclar a mono, no quedarse con el canal izquierdo.
                resampler?.downmix = true
            }
        }
        guard let resampler else { return nil }
        let ratio = pcmFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = resampler.convert(to: output, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : output
    }

    private func compress(_ chunk: AVAudioPCMBuffer) -> Data? {
        let output = AVAudioCompressedBuffer(format: encoder.outputFormat, packetCapacity: 1, maximumPacketSize: AudioPacket.maxPayload)
        var given = false
        var error: NSError?
        let status = encoder.convert(to: output, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return chunk
        }
        guard status != .error, output.packetCount > 0, output.byteLength > 0 else { return nil }
        return Data(bytes: output.data, count: Int(output.byteLength))
    }
}

/// Paquetes Opus a audio PCM.
public final class OpusDecoder: @unchecked Sendable {
    public let stream: AudioStream
    public let format: AVAudioFormat
    private let decoder: AVAudioConverter
    private let opusFormat: AVAudioFormat

    public init?(stream: AudioStream) {
        self.stream = stream
        format = AudioFormats.pcm(channels: stream.channels)
        opusFormat = AudioFormats.opus(channels: stream.channels)
        guard let decoder = AVAudioConverter(from: opusFormat, to: format) else { return nil }
        self.decoder = decoder
    }

    public func decode(_ packet: AudioPacket) -> AVAudioPCMBuffer? {
        guard packet.stream == stream, !packet.payload.isEmpty else { return nil }
        let input = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 1, maximumPacketSize: packet.payload.count)
        packet.payload.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.payload.count) }
        input.byteLength = UInt32(packet.payload.count)
        input.packetCount = 1
        input.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.payload.count)
        )
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AudioFormats.framesPerPacket * 2) else { return nil }
        var given = false
        var error: NSError?
        let status = decoder.convert(to: output, error: &error) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return input
        }
        return status == .error || output.frameLength == 0 ? nil : output
    }
}

/// Reproduce lo que llega por la red con un colchón pequeño: arranca con 60 ms acumulados y,
/// si se acumula demasiado (la red se atascó y luego llegó todo de golpe), tira lo viejo para
/// no ir con retraso.
public final class AudioPlayback: @unchecked Sendable {
    public static let startBuffer = 0.06
    public static let maxBuffer = 0.25

    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let decoder: OpusDecoder
    private let lock = NSLock()
    private var queuedFrames: AVAudioFramePosition = 0
    private var lastSequence: UInt32?
    private var started = false
    public private(set) var playedPackets = 0

    /// - Parameters:
    ///   - engine: motor compartido (en el iPhone, el mismo que el micrófono, para cancelar el eco).
    ///   - outputDevice: (macOS) dispositivo de salida; nil = el de por defecto.
    public init?(stream: AudioStream, engine: AVAudioEngine = AVAudioEngine(), outputDevice: UInt32? = nil) {
        guard let decoder = OpusDecoder(stream: stream) else { return nil }
        self.decoder = decoder
        self.engine = engine
        engine.attach(player)
        #if os(macOS)
        if let outputDevice, let unit = engine.outputNode.audioUnit {
            var device = outputDevice
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<UInt32>.size))
        }
        #endif
        engine.connect(player, to: engine.mainMixerNode, format: decoder.format)
    }

    public func start() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    /// Para y suelta el motor (si es compartido, lo para para todos).
    public func stop() {
        player.stop()
        engine.stop()
        detach()
    }

    public func detach() {
        player.stop()
        if player.engine != nil { engine.detach(player) }
        lock.withLock {
            queuedFrames = 0
            started = false
            lastSequence = nil
        }
    }

    /// Para pruebas y para el indicador de «se oye».
    public var bufferedSeconds: Double {
        lock.withLock { Double(queuedFrames) / AudioFormats.sampleRate }
    }

    public func play(_ packet: AudioPacket) {
        // Paquetes que llegan tarde (detrás de uno ya tocado) se descartan.
        let accept = lock.withLock { () -> Bool in
            if let last = lastSequence, Int32(bitPattern: packet.sequence &- last) <= 0 { return false }
            lastSequence = packet.sequence
            return true
        }
        guard accept, let buffer = decoder.decode(packet) else { return }

        let frames = AVAudioFramePosition(buffer.frameLength)
        let (shouldPlay, shouldReset) = lock.withLock { () -> (Bool, Bool) in
            let reset = Double(queuedFrames) / AudioFormats.sampleRate > Self.maxBuffer
            if reset { queuedFrames = 0; started = false }
            queuedFrames += frames
            playedPackets += 1
            let play = !started && Double(queuedFrames) / AudioFormats.sampleRate >= Self.startBuffer
            if play { started = true }
            return (play, reset)
        }
        if shouldReset { player.stop() }
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.queuedFrames = max(0, self.queuedFrames - frames) }
        }
        if shouldPlay, engine.isRunning { player.play() }
    }
}
