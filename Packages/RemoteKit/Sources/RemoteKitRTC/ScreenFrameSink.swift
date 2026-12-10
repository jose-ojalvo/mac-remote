import CoreVideo
import Foundation
import WebRTC

/// Mete fotogramas (CVPixelBuffer) en la pista de vídeo de la pantalla.
///
/// Se puede llamar desde cualquier hilo: lo usa la cola de ScreenCaptureKit en el Mac.
public final class ScreenFrameSink: @unchecked Sendable {
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer

    public init(source: RTCVideoSource) {
        self.source = source
        capturer = RTCVideoCapturer(delegate: source)
    }

    /// `timestampNs`: reloj monótono en nanosegundos (p. ej. el de la muestra de captura).
    public func push(_ pixelBuffer: CVPixelBuffer, timestampNs: Int64) {
        let buffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let frame = RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: timestampNs)
        source.capturer(capturer, didCapture: frame)
    }

    /// Fotograma de un color (NV12): para pruebas y para el agente en modo de pruebas.
    public static func solidFrame(width: Int, height: Int, luma: UInt8) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
            let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(base, Int32(plane == 0 ? luma : 128), bytes)
        }
        return buffer
    }
}

/// Cuenta los fotogramas que llegan por una pista (pruebas y diagnóstico).
public final class FrameCounter: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    private var _size = CGSize.zero

    public var count: Int { lock.withLock { _count } }
    public var lastSize: CGSize { lock.withLock { _size } }

    public func setSize(_ size: CGSize) {
        lock.withLock { _size = size }
    }

    public func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        lock.withLock {
            _count += 1
            _size = CGSize(width: Int(frame.width), height: Int(frame.height))
        }
    }
}
