@preconcurrency import AVFoundation
import Foundation

/// Audio between the Mac and the iPhone: Opus at 48 kHz in 20 ms packets over a data channel
/// without retransmissions (a lost packet is skipped: a click beats latency).
public enum AudioStream: UInt8, Sendable {
    /// What's playing on the Mac, towards the iPhone.
    case macSound = 0
    /// The iPhone's microphone (or the AirPods'), towards the Mac.
    case phoneMicrophone = 1

    public var channels: Int { self == .macSound ? 2 : 1 }
    public var bitRate: Int { self == .macSound ? 96_000 : 32_000 }
}

/// A packet: 1 stream byte, 4 sequence-number bytes, then the Opus data.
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
    /// 20 ms at 48 kHz.
    public static let framesPerPacket: AVAudioFrameCount = 960

    /// Float32, non-interleaved. nil only for a channel count Core Audio can't represent.
    public static func pcm(channels: Int) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: false)
    }

    public static func opus(channels: Int) -> AVAudioFormat? {
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(framesPerPacket), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0, mReserved: 0
        )
        return AVAudioFormat(streamDescription: &description)
    }
}

/// Converts audio in any format into 20 ms Opus packets.
/// Not thread-safe: always use it from the same queue.
public final class OpusEncoder: @unchecked Sendable {
    public let stream: AudioStream
    private let pcmFormat: AVAudioFormat
    private let encoder: AVAudioConverter
    private var resampler: AVAudioConverter?
    /// Samples still waiting to fill a packet, per channel.
    private var pending: [[Float]]
    private var sequence: UInt32 = 0

    public init?(stream: AudioStream) {
        guard let pcmFormat = AudioFormats.pcm(channels: stream.channels),
              let opusFormat = AudioFormats.opus(channels: stream.channels),
              let encoder = AVAudioConverter(from: pcmFormat, to: opusFormat) else { return nil }
        self.stream = stream
        self.pcmFormat = pcmFormat
        encoder.bitRate = stream.bitRate
        self.encoder = encoder
        pending = Array(repeating: [], count: stream.channels)
    }

    /// Feeds audio in and returns whatever complete packets come out (0, 1 or several).
    public func encode(_ buffer: AVAudioPCMBuffer) -> [AudioPacket] {
        guard let pcm = toPCM(buffer), let data = pcm.floatChannelData else { return [] }
        let frames = Int(pcm.frameLength)
        for channel in 0..<stream.channels {
            pending[channel].append(contentsOf: UnsafeBufferPointer(start: data[channel], count: frames))
        }
        var packets: [AudioPacket] = []
        let size = Int(AudioFormats.framesPerPacket)
        while pending[0].count >= size {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AudioFormats.framesPerPacket),
                  let target = chunk.floatChannelData else { break }
            chunk.frameLength = AudioFormats.framesPerPacket
            for channel in 0..<stream.channels {
                pending[channel].withUnsafeBufferPointer { source in
                    guard let base = source.baseAddress else { return }
                    target[channel].update(from: base, count: size)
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

    /// Converts input audio (other sample rate, integer, interleaved, other channel count) to the codec's format.
    private func toPCM(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == pcmFormat { return buffer }
        if resampler?.inputFormat != buffer.format {
            resampler = AVAudioConverter(from: buffer.format, to: pcmFormat)
            if buffer.format.channelCount > pcmFormat.channelCount {
                // Downmix to mono rather than keeping just the left channel.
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

/// Opus packets to PCM audio.
final class OpusDecoder: @unchecked Sendable {
    let stream: AudioStream
    let format: AVAudioFormat
    private let decoder: AVAudioConverter
    private let opusFormat: AVAudioFormat

    init?(stream: AudioStream) {
        guard let format = AudioFormats.pcm(channels: stream.channels),
              let opusFormat = AudioFormats.opus(channels: stream.channels),
              let decoder = AVAudioConverter(from: opusFormat, to: format) else { return nil }
        self.stream = stream
        self.format = format
        self.opusFormat = opusFormat
        self.decoder = decoder
    }

    func decode(_ packet: AudioPacket) -> AVAudioPCMBuffer? {
        guard packet.stream == stream, !packet.payload.isEmpty else { return nil }
        let input = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 1, maximumPacketSize: packet.payload.count)
        packet.payload.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            input.data.copyMemory(from: base, byteCount: packet.payload.count)
        }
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

/// Plays what arrives over the network with a small buffer: starts once 60 ms have built up and,
/// if too much piles up (the network stalled and then everything arrived at once), drops the old
/// audio so it doesn't fall behind.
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
    ///   - engine: shared engine (on the iPhone, the same one as the microphone, for echo cancellation).
    ///   - outputDevice: (macOS) output device; nil = the default one.
    public init?(stream: AudioStream, engine: AVAudioEngine = AVAudioEngine(), outputDevice: UInt32? = nil) {
        guard let decoder = OpusDecoder(stream: stream) else { return nil }
        self.decoder = decoder
        self.engine = engine
        engine.attach(player)
        #if os(macOS)
            if let outputDevice, let unit = engine.outputNode.audioUnit {
                var device = outputDevice
                let size = UInt32(MemoryLayout<UInt32>.size)
                AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, size)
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

    /// Stops and releases the engine (if it's shared, it stops it for everyone).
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

    // periphery:ignore
    /// How much audio is queued to play (tests).
    public var bufferedSeconds: Double {
        lock.withLock { Double(queuedFrames) / AudioFormats.sampleRate }
    }

    public func play(_ packet: AudioPacket) {
        // Late packets (behind one already played) are discarded.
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
