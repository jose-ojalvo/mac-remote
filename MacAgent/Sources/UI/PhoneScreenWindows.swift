import AppKit
import Foundation
import RemoteKit
import WebRTC

/// One window per iPhone that's broadcasting its screen to this Mac. It opens when the image
/// arrives and closes when the iPhone stops; closing it by hand only hides it until the next
/// broadcast.
@MainActor
final class PhoneScreenWindows {
    private var windows: [String: PhoneScreenWindow] = [:]

    /// The iPhones broadcasting right now.
    var broadcasting: Set<String> { Set(windows.keys) }

    func show(_ track: RTCVideoTrack, from phoneID: String, name: String) {
        windows.removeValue(forKey: phoneID)?.close()
        let window = PhoneScreenWindow(track: track, title: L("Pantalla de \(name)"))
        windows[phoneID] = window
        window.present()
        InputInjector.recordForTests("phone screen on")
    }

    func present(_ phoneID: String) {
        windows[phoneID]?.present()
    }

    func close(_ phoneID: String) {
        guard let window = windows.removeValue(forKey: phoneID) else { return }
        window.close()
        InputInjector.recordForTests("phone screen off")
    }
}

/// Draws an iPhone's screen, keeping its shape (portrait or landscape, as the iPhone turns).
@MainActor
private final class PhoneScreenWindow: NSObject, RTCVideoViewDelegate {
    private let window: NSWindow
    private let video = RTCMTLNSVideoView(frame: NSRect(x: 0, y: 0, width: 360, height: 780))
    private weak var track: RTCVideoTrack?

    init(track: RTCVideoTrack, title: String) {
        self.track = track
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.contentView = video
        window.setAccessibilityIdentifier("phoneScreen.window")
        video.delegate = self
        track.add(video)
    }

    func present() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() {
        track?.remove(video)
        window.close()
    }

    nonisolated func videoView(_ videoView: any RTCVideoRenderer, didChangeVideoSize size: CGSize) {
        Task { @MainActor in self.fit(size) }
    }

    /// The window takes the image's shape, at most 80 % of the screen's height.
    private func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        InputInjector.recordForTests("phone screen \(Int(size.width))x\(Int(size.height))")
        let maxHeight = (window.screen?.visibleFrame.height ?? 900) * 0.8
        let height = min(maxHeight, size.height)
        let content = NSSize(width: height * size.width / size.height, height: height)
        window.contentAspectRatio = content
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = NSPoint(x: window.frame.midX - frame.width / 2, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true, animate: true)
    }
}
