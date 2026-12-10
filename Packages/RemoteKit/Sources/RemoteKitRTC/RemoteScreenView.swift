#if os(iOS)
import UIKit
import WebRTC

/// Dibuja la pantalla del Mac que llega por la conexión. Avisa con `onFirstFrame` cuando
/// aparece la imagen (hasta entonces conviene enseñar que se está cargando).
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
        accessibilityLabel = "Pantalla del Mac"
        accessibilityValue = "loading"
    }

    /// Lo avisa quien llegue antes: el primer fotograma decodificado o el cambio de tamaño de la vista.
    private func firstFrameArrived() {
        guard !sawFrame else { return }
        sawFrame = true
        accessibilityValue = "ready"
        track?.remove(watcher)
        onFirstFrame?()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Deja de dibujar (al cerrar la vista).
    public func detach() {
        track?.remove(watcher)
        track?.remove(video)
        track = nil
    }
}

extension RemoteScreenView: RTCVideoViewDelegate {
    nonisolated public func videoView(_ videoView: RTCVideoRenderer, didChangeVideoSize size: CGSize) {
        guard size.width > 0 else { return }
        Task { @MainActor in self.firstFrameArrived() }
    }
}

/// Avisa una vez, en el hilo principal, cuando llega el primer fotograma.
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

extension PeerLink {
    /// Offerer: una vista que dibuja la pantalla del Mac (nil si la conexión ya se cerró).
    public func makeRemoteScreenView() -> RemoteScreenView? {
        remoteVideoTrack.map(RemoteScreenView.init(track:))
    }
}
#endif
