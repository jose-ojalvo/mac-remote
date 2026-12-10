import Foundation
import RemoteKit
import WebRTC

/// El canal de audio de una conexión: sin orden ni reenvíos (un paquete que llega tarde ya
/// no sirve). Funciona fuera del main actor: el audio no puede esperar a la interfaz.
public final class AudioLane: @unchecked Sendable {
    public static let label = "audio"
    /// Si hay más de esto pendiente de salir, la red no da abasto: se tira el paquete.
    public static let maxBuffered: UInt64 = 64 * 1024

    private let lock = NSLock()
    private var channel: RTCDataChannel?
    private var handler: (@Sendable (AudioPacket) -> Void)?
    private var _dropped = 0

    public var isOpen: Bool { lock.withLock { channel?.readyState == .open } }
    /// Paquetes que no se mandaron porque la red iba atascada.
    public var dropped: Int { lock.withLock { _dropped } }

    /// Lo que llega del otro lado. Se llama en un hilo de WebRTC.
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
