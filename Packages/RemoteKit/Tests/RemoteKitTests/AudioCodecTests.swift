import AVFoundation
@testable import RemoteKit
import Testing

@Suite("Audio: packets and Opus")
struct AudioCodecTests {
    @Test func packetsRoundTrip() {
        let packet = AudioPacket(stream: .phoneMicrophone, sequence: 0xDEAD_BEEF, payload: Data([1, 2, 3]))
        #expect(AudioPacket(packet.encoded) == packet)
        #expect(AudioPacket(Data([0, 0, 0, 0])) == nil)          // too short
        #expect(AudioPacket(Data([9, 0, 0, 0, 0, 1])) == nil)    // unknown stream
        #expect(AudioPacket(Data([0, 0, 0, 0, 0]) + Data(count: 2_000)) == nil) // too long
    }

    /// One second of a tone at 44.1 kHz integer (as a microphone might deliver it) comes out
    /// in 20 ms packets and plays back almost the same.
    @Test(arguments: [AudioStream.macSound, .phoneMicrophone])
    func toneSurvivesTheCodec(stream: AudioStream) throws {
        let encoder = try #require(OpusEncoder(stream: stream))
        let decoder = try #require(OpusDecoder(stream: stream))
        let input = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 2, interleaved: true))
        var packets: [AudioPacket] = []
        var phase = 0.0
        for _ in 0..<10 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4_410))
            buffer.frameLength = 4_410
            let samples = try #require(buffer.int16ChannelData)[0]
            for frame in 0..<4_410 {
                let value = Int16(sin(phase) * 12_000)
                samples[frame * 2] = value
                samples[frame * 2 + 1] = value
                phase += 2 * .pi * 440 / 44_100
            }
            packets += encoder.encode(buffer)
        }
        #expect(packets.count >= 48 && packets.count <= 50)
        #expect(packets.map(\.sequence) == Array(0..<UInt32(packets.count)))
        #expect(packets.allSatisfy { $0.stream == stream && $0.payload.count < AudioPacket.maxPayload })

        var energy = 0.0
        var frames = 0
        for packet in packets.dropFirst(5) {
            let pcm = try #require(decoder.decode(packet))
            #expect(pcm.format.channelCount == AVAudioChannelCount(stream.channels))
            let data = try #require(pcm.floatChannelData)[0]
            for i in 0..<Int(pcm.frameLength) { energy += Double(data[i] * data[i]) }
            frames += Int(pcm.frameLength)
        }
        let rms = (energy / Double(frames)).squareRoot()
        // The tone had an amplitude of 12000/32768 ≈ 0.37 → RMS ≈ 0.26.
        #expect(rms > 0.18 && rms < 0.34, "RMS \(rms)")
    }

    @Test func garbageDoesNotDecode() throws {
        let decoder = try #require(OpusDecoder(stream: .macSound))
        let other = AudioPacket(stream: .phoneMicrophone, sequence: 1, payload: Data([1, 2, 3]))
        #expect(decoder.decode(other) == nil)
    }
}
