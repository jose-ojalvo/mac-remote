#if os(iOS)
    import RemoteKit
    import UIKit
    import WebRTC

    /// Draws the Mac's screen arriving over the connection. Signals via `onFirstFrame` when
    /// the image appears (until then it's worth showing that it's loading).
    @MainActor
    public final class RemoteScreenView: UIView {
        public var onFirstFrame: (() -> Void)?
        private let video = RTCMTLVideoView()
        private weak var track: RTCVideoTrack?
        private var sawFrame = false
        private lazy var watcher = FirstFrameWatcher { [weak self] in self?.firstFrameArrived() }

        init(track: RTCVideoTrack) {
            self.track = track
            super.init(frame: .zero)
            backgroundColor = .black
            video.videoContentMode = .scaleToFill
            video.delegate = self
            video.translatesAutoresizingMaskIntoConstraints = false
            addSubview(video)
            NSLayoutConstraint.activate([
                video.leadingAnchor.constraint(equalTo: leadingAnchor),
                video.trailingAnchor.constraint(equalTo: trailingAnchor),
                video.topAnchor.constraint(equalTo: topAnchor),
                video.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            track.add(video)
            track.add(watcher)
            isAccessibilityElement = true
            accessibilityIdentifier = "screen.video"
            accessibilityLabel = L("Pantalla del Mac")
            accessibilityValue = "loading"
        }

        /// Fired by whichever comes first: the first decoded frame or the view's size change.
        private func firstFrameArrived() {
            guard !sawFrame else { return }
            sawFrame = true
            accessibilityValue = "ready"
            track?.remove(watcher)
            onFirstFrame?()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// Stops drawing (when the view closes).
        public func detach() {
            track?.remove(watcher)
            track?.remove(video)
            track = nil
        }
    }

    extension RemoteScreenView: RTCVideoViewDelegate {
        public nonisolated func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
            guard size.width > 0 else { return }
            Task { @MainActor in self.firstFrameArrived() }
        }
    }

    /// Fires once, on the main thread, when the first frame arrives.
    private final class FirstFrameWatcher: NSObject, RTCVideoRenderer, @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        private let action: @MainActor () -> Void

        init(action: @escaping @MainActor () -> Void) { self.action = action }

        func setSize(_ size: CGSize) {}

        func renderFrame(_ frame: RTCVideoFrame?) {
            guard frame != nil, lock.withLock({ () -> Bool in
                defer { fired = true }
                return !fired
            }) else { return }
            let action = action
            Task { @MainActor in action() }
        }
    }

    public extension PeerLink {
        /// Offerer: a view that draws the Mac's screen (nil if the connection is already closed).
        func makeRemoteScreenView() -> RemoteScreenView? {
            remoteVideoTrack.map(RemoteScreenView.init(track:))
        }
    }
#endif
