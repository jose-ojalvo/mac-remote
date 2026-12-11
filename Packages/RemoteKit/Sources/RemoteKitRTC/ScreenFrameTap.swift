import CoreVideo
import Foundation
import WebRTC

/// Hands every frame of the Mac's screen to `onFrame` as a pixel buffer, on WebRTC's thread.
/// Frames decoded by the hardware already are one; the rest (I420) are converted to NV12.
/// The iPhone's Picture in Picture needs pixel buffers, not a view.
public final class ScreenFrameTap: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let onFrame: @Sendable (CVPixelBuffer) -> Void
    private let lock = NSLock()
    private weak var track: RTCVideoTrack?

    init(track: RTCVideoTrack, onFrame: @escaping @Sendable (CVPixelBuffer) -> Void) {
        self.onFrame = onFrame
        self.track = track
        super.init()
        track.add(self)
    }

    /// Stops receiving frames (the connection is closing or another one replaces it).
    public func stop() {
        let current = lock.withLock { () -> RTCVideoTrack? in
            defer { track = nil }
            return track
        }
        current?.remove(self)
    }

    public func setSize(_ size: CGSize) {}

    public func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame, let buffer = Self.pixelBuffer(of: frame.buffer) else { return }
        onFrame(buffer)
    }

    static func pixelBuffer(of buffer: RTCVideoFrameBuffer) -> CVPixelBuffer? {
        if let native = buffer as? RTCCVPixelBuffer { return native.pixelBuffer }
        return nv12(from: buffer.toI420())
    }

    /// I420 (three planes) to NV12 (luma + interleaved chroma), the format video layers take.
    static func nv12(from i420: RTCI420BufferProtocol) -> CVPixelBuffer? {
        let width = Int(i420.width)
        let height = Int(i420.height)
        var output: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard width > 0, height > 0,
              CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &output)
              == kCVReturnSuccess,
              let output else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(output, 0)?.assumingMemoryBound(to: UInt8.self),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(output, 1)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
        for row in 0..<height {
            (luma + row * lumaStride).update(from: i420.dataY + row * Int(i420.strideY), count: width)
        }
        let chromaWidth = Int(i420.chromaWidth)
        for row in 0..<Int(i420.chromaHeight) {
            let u = i420.dataU + row * Int(i420.strideU)
            let v = i420.dataV + row * Int(i420.strideV)
            let line = chroma + row * chromaStride
            for column in 0..<chromaWidth {
                line[2 * column] = u[column]
                line[2 * column + 1] = v[column]
            }
        }
        return output
    }
}

public extension PeerLink {
    /// Offerer: every frame of the Mac's screen as a pixel buffer, until `stop()` (nil if the
    /// connection is already closed).
    func tapScreenFrames(_ onFrame: @escaping @Sendable (CVPixelBuffer) -> Void) -> ScreenFrameTap? {
        remoteVideoTrack.map { ScreenFrameTap(track: $0, onFrame: onFrame) }
    }
}
