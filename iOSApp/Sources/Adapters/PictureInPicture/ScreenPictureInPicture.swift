import AVKit
import os
import PhoneCore
import RemoteKitRTC
import UIKit

private let pipLog = Logger(subsystem: "com.joseojalvo.macremote.ios", category: "pip")

/// The Mac's screen in iOS's floating window. Frames from the WebRTC video track go into an
/// `AVSampleBufferDisplayLayer` (`sourceView`, kept in the window behind the app by `RootView`) and
/// `AVPictureInPictureController` floats that layer. Implements the `PictureInPicture` port;
/// when to float is decided by `AudioFeature`.
@MainActor
final class ScreenPictureInPicture: NSObject, PictureInPicture {
    /// The layer the floating window shows. It has to be in the window for iOS to float it.
    let sourceView = SampleBufferView()
    private let feeder: FrameFeeder
    private var controller: AVPictureInPictureController?
    private var tap: ScreenFrameTap?
    private var automatic = false
    private var listeners: [UUID: AsyncStream<PictureInPictureEvent>.Continuation] = [:]

    override init() {
        feeder = FrameFeeder(renderer: sourceView.displayLayer.sampleBufferRenderer)
        super.init()
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            pipLog.notice("Este dispositivo no admite imagen en imagen")
            return
        }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: sourceView.displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = true
        self.controller = controller
    }

    /// Frames come from the current connection; a new one (after a drop) replaces the old.
    func attach(_ link: PeerLink?) {
        tap?.stop()
        let feeder = feeder
        tap = link?.tapScreenFrames { feeder.enqueue($0) }
    }

    // MARK: - PictureInPicture

    func setAutomatic(_ on: Bool) {
        automatic = on
        controller?.canStartPictureInPictureAutomaticallyFromInline = on
        updateFeeding()
    }

    func start() {
        guard let controller, controller.isPictureInPicturePossible else {
            pipLog.notice("Imagen en imagen no disponible ahora")
            emit(.failed)
            return
        }
        guard !controller.isPictureInPictureActive else { return }
        feeder.isFeeding = true
        controller.startPictureInPicture()
    }

    func stop() {
        guard let controller, controller.isPictureInPictureActive else { return }
        controller.stopPictureInPicture()
    }

    func events() -> AsyncStream<PictureInPictureEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            listeners[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.listeners[id] = nil }
            }
        }
    }

    // MARK: - Private

    private func emit(_ event: PictureInPictureEvent) {
        listeners.values.forEach { $0.yield(event) }
    }

    /// Frames are only converted while they may be needed.
    private func updateFeeding() {
        feeder.isFeeding = automatic || controller?.isPictureInPictureActive == true
        if !feeder.isFeeding { sourceView.displayLayer.sampleBufferRenderer.flush() }
    }

    fileprivate func pictureInPictureStarted() {
        pipLog.notice("Imagen en imagen abierta")
        emit(.started)
    }

    fileprivate func pictureInPictureFailed(_ error: Error) {
        pipLog.error("Imagen en imagen no arrancó: \(error.localizedDescription, privacy: .public)")
        updateFeeding()
        emit(.failed)
    }

    fileprivate func pictureInPictureStopped() {
        pipLog.notice("Imagen en imagen cerrada")
        updateFeeding()
        emit(.stopped)
    }

    fileprivate func restore() {
        emit(.restore)
    }
}

extension ScreenPictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { pictureInPictureStarted() }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
        MainActor.assumeIsolated { pictureInPictureFailed(error) }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { pictureInPictureStopped() }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated { restore() }
        completionHandler(true)
    }
}

/// A live stream: no timeline, no pause, no skipping.
extension ScreenPictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

/// A view that draws sample buffers.
final class SampleBufferView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        displayLayer.videoGravity = .resizeAspect
        layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        displayLayer.frame = bounds
    }
}

/// Turns pixel buffers into sample buffers shown right away. Called on WebRTC's thread.
private final class FrameFeeder: @unchecked Sendable {
    private let renderer: AVSampleBufferVideoRenderer
    private let lock = NSLock()
    private var feeding = false

    init(renderer: AVSampleBufferVideoRenderer) { self.renderer = renderer }

    var isFeeding: Bool {
        get { lock.withLock { feeding } }
        set { lock.withLock { feeding = newValue } }
    }

    func enqueue(_ pixelBuffer: CVPixelBuffer) {
        guard isFeeding, let sample = Self.sampleBuffer(pixelBuffer) else { return }
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }

    private static func sampleBuffer(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format
        ) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
