import AVFoundation
@testable import RemoteKit
import Testing

// The jitter buffer in front of the player, without starting the audio engine (no sound device
// needed): what it accepts, what it discards and how much it keeps queued.

@Suite("Audio: playback buffer")
struct AudioPlaybackTests {
    /// `count` consecutive 20 ms Opus packets of a tone, numbered from `first`.
    static func tonePackets(_ count: Int, first: UInt32 = 0, stream: AudioStream = .macSound) throws -> [AudioPacket] {
        let encoder = try #require(OpusEncoder(stream: stream))
        let format = try #require(AudioFormats.pcm(channels: stream.channels))
        let frames = Int(AudioFormats.framesPerPacket)
        var phase = 0.0
        var packets: [AudioPacket] = []
        while packets.count < count + 2 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AudioFormats.framesPerPacket))
            buffer.frameLength = AudioFormats.framesPerPacket
            let channels = try #require(buffer.floatChannelData)
            for frame in 0..<frames {
                let value = Float(sin(phase) * 0.3)
                for channel in 0..<stream.channels { channels[channel][frame] = value }
                phase += 2 * .pi * 440 / AudioFormats.sampleRate
            }
            packets += encoder.encode(buffer)
        }
        return packets.prefix(count).enumerated().map { index, packet in
            AudioPacket(stream: stream, sequence: first &+ UInt32(index), payload: packet.payload)
        }
    }

    @Test func queuesWhatArrivesAndDiscardsLatePackets() throws {
        let playback = try #require(AudioPlayback(stream: .macSound))
        defer { playback.stop() }
        let packets = try Self.tonePackets(3, first: 10)
        for packet in packets { playback.play(packet) }
        #expect(playback.playedPackets == 3)
        #expect(playback.bufferedSeconds > 0 && playback.bufferedSeconds <= 0.061)

        // Behind (or equal to) the last one played: useless now.
        playback.play(packets[0])
        playback.play(packets[2])
        #expect(playback.playedPackets == 3)
        // Another stream's packet, or an empty one, doesn't decode.
        playback.play(AudioPacket(stream: .phoneMicrophone, sequence: 20, payload: Data([1, 2])))
        playback.play(AudioPacket(stream: .macSound, sequence: 21, payload: Data()))
        #expect(playback.playedPackets == 3)
    }

    @Test func sequenceNumbersWrapAround() throws {
        let playback = try #require(AudioPlayback(stream: .macSound))
        defer { playback.stop() }
        for packet in try Self.tonePackets(2, first: UInt32.max) { playback.play(packet) }
        #expect(playback.playedPackets == 2)
    }

    @Test func tooMuchQueuedDropsTheOldAudio() throws {
        let playback = try #require(AudioPlayback(stream: .macSound))
        defer { playback.stop() }
        // 15 packets = 300 ms, more than the 250 ms it keeps: it starts over instead of falling behind.
        for packet in try Self.tonePackets(15) { playback.play(packet) }
        #expect(playback.playedPackets == 15)
        #expect(playback.bufferedSeconds < AudioPlayback.maxBuffer)
    }

    @Test func detachingEmptiesTheQueue() throws {
        let engine = AVAudioEngine()
        let playback = try #require(AudioPlayback(stream: .phoneMicrophone, engine: engine))
        let packets = try Self.tonePackets(2, stream: .phoneMicrophone)
        for packet in packets { playback.play(packet) }
        playback.detach()
        #expect(playback.bufferedSeconds == 0)
        #expect(playback.playedPackets == 2)
    }
}
