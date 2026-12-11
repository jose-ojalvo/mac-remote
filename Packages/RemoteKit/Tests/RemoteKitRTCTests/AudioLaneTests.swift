import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

/// Packets that arrive on a WebRTC thread, collected for the test.
private final class PacketBox: @unchecked Sendable {
    private let lock = NSLock()
    private var packets: [AudioPacket] = []
    var all: [AudioPacket] { lock.withLock { packets } }
    func add(_ packet: AudioPacket) { lock.withLock { packets.append(packet) } }
}

/// The audio channel next to the control channel: unordered, no retransmissions, any thread.
@MainActor
@Suite(.serialized) struct AudioLaneTests {
    @Test func carriesPacketsBothWays() async throws {
        let loop = Loopback()
        try await loop.connect()
        try await waitUntil(timeout: .seconds(10)) { loop.phone.audio.isOpen && loop.mac.audio.isOpen }
        let atMac = PacketBox()
        let atPhone = PacketBox()
        loop.mac.audio.onPacket { atMac.add($0) }
        loop.phone.audio.onPacket { atPhone.add($0) }

        let microphone = (0..<5).map { AudioPacket(stream: .phoneMicrophone, sequence: UInt32($0), payload: Data([UInt8($0), 1])) }
        for packet in microphone { #expect(loop.phone.audio.send(packet)) }
        let sound = AudioPacket(stream: .macSound, sequence: 7, payload: Data(repeating: 9, count: AudioPacket.maxPayload))
        #expect(loop.mac.audio.send(sound))
        try await waitUntil(timeout: .seconds(10)) { atMac.all.count == microphone.count && atPhone.all.count == 1 }
        // Unordered on purpose: compare as a set.
        #expect(Set(atMac.all.map(\.sequence)) == Set(microphone.map(\.sequence)))
        #expect(atPhone.all == [sound])

        // Junk on the channel is dropped before reaching the handler.
        loop.mac.audio.receive(Data([42]))
        // Without a handler, packets are simply discarded.
        loop.mac.audio.onPacket(nil)
        #expect(loop.phone.audio.send(microphone[0]))

        loop.phone.close()
        loop.mac.close()
        #expect(!loop.phone.audio.isOpen)
        #expect(!loop.phone.audio.send(microphone[0]))
        #expect(atMac.all.count == microphone.count)
    }

    @Test func aLaneWithoutAChannelSendsNothing() {
        let lane = AudioLane()
        #expect(!lane.isOpen)
        #expect(!lane.send(AudioPacket(stream: .macSound, sequence: 0, payload: Data([1]))))
        lane.close()
        #expect(!lane.isOpen)
    }
}
