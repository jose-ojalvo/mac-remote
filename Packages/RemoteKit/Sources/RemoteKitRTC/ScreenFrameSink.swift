import CoreVideo
import Foundation
import WebRTC

/// Feeds frames (CVPixelBuffer) into the screen's video track.
///
/// Callable from any thread: the Mac's ScreenCaptureKit queue uses it.
public final class ScreenFrameSink: @unchecked Sendable {
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer

    public init(source: RTCVideoSource) {
        self.source = source
        capturer = RTCVideoCapturer(delegate: source)
    }

    /// `timestampNs`: monotonic clock in nanoseconds (e.g. the capture sample's).
    public func push(_ pixelBuffer: CVPixelBuffer, timestampNs: Int64) {
        let buffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let frame = RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: timestampNs)
        source.capturer(capturer, didCapture: frame)
    }

    /// Solid-color frame (NV12): for tests and for the agent in test mode.
    public static func solidFrame(width: Int, height: Int, luma: UInt8) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard CVPixelBufferCreate(nil, width, height, format, attributes, &buffer) == kCVReturnSuccess,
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

/// Counts the frames arriving on a track (tests and diagnostics).
public final class FrameCounter: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    private var _size = CGSize.zero

    // periphery:ignore
    public var count: Int { lock.withLock { _count } }
    // periphery:ignore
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
