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

    /// `timestampNs`: monotonic clock in nanoseconds (e.g. the capture sample's). `rotation`: how
    /// much the receiver has to turn the image clockwise to show it upright (0, 90, 180 or 270).
    public func push(_ pixelBuffer: CVPixelBuffer, timestampNs: Int64, rotation: Int = 0) {
        let buffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let frame = RTCVideoFrame(buffer: buffer, rotation: Self.rotation(rotation), timeStampNs: timestampNs)
        source.capturer(capturer, didCapture: frame)
    }

    /// Frames bigger or faster than this are scaled down and dropped before encoding (the
    /// broadcast extension has little memory and the iPhone's screen is large).
    public func limit(width: Int32, height: Int32, fps: Int32) {
        source.adaptOutputFormat(toWidth: width, height: height, fps: fps)
    }

    /// The frame's size scaled down (never up) so its long side fits, keeping its shape and even sides.
    public static func fitting(width: Int, height: Int, longSide: Int) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > longSide, long > 0 else { return (width, height) }
        let scale = Double(longSide) / Double(long)
        func even(_ value: Int) -> Int { max(2, Int((Double(value) * scale).rounded()) & ~1) }
        return (even(width), even(height))
    }

    static func rotation(_ degrees: Int) -> RTCVideoRotation {
        switch degrees {
        case 90: ._90
        case 180: ._180
        case 270: ._270
        default: ._0
        }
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
