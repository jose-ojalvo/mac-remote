import Foundation
import RemoteKit
import WebRTC

/// A connection's audio channel: unordered and without retransmissions (a packet that arrives late
/// is useless). Runs off the main actor: audio can't wait on the UI.
public final class AudioLane: @unchecked Sendable {
    public static let label = "audio"
    /// If more than this is waiting to go out, the network can't keep up: the packet is dropped.
    public static let maxBuffered: UInt64 = 64 * 1024

    private let lock = NSLock()
    private var channel: RTCDataChannel?
    private var handler: (@Sendable (AudioPacket) -> Void)?
    private var _dropped = 0

    public var isOpen: Bool { lock.withLock { channel?.readyState == .open } }
    /// Packets that weren't sent because the network was congested.
    public var dropped: Int { lock.withLock { _dropped } }

    /// What arrives from the other side. Called on a WebRTC thread.
    public func onPacket(_ handler: (@Sendable (AudioPacket) -> Void)?) {
        lock.withLock { self.handler = handler }
    }

    @discardableResult
    public func send(_ packet: AudioPacket) -> Bool {
        lock.withLock {
            guard let channel, channel.readyState == .open else { return false }
            guard channel.bufferedAmount < Self.maxBuffered else {
                _dropped += 1
                return false
            }
            return channel.sendData(RTCDataBuffer(data: packet.encoded, isBinary: true))
        }
    }

    func attach(_ channel: RTCDataChannel) {
        lock.withLock { self.channel = channel }
    }

    func close() {
        lock.withLock {
            channel?.close()
            channel = nil
            handler = nil
        }
    }

    func receive(_ data: Data) {
        guard let packet = AudioPacket(data), let handler = lock.withLock({ handler }) else { return }
        handler(packet)
    }

    static func configuration() -> RTCDataChannelConfiguration {
        let configuration = RTCDataChannelConfiguration()
        configuration.isOrdered = false
        configuration.maxRetransmits = 0
        return configuration
    }
}
