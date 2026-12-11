import Foundation
import RemoteKit

/// What happens to each iPhone when the Mac's displays change.
public enum DisplayChange: Equatable, Sendable {
    /// Stays on the same display; only the list changed.
    case listChanged(ScreenInfo)
    /// Its display disappeared and it moves to another.
    case moved(ScreenInfo, from: String)
    /// No displays left.
    case stopped(String)
}

/// Captures the Mac's displays for the iPhones viewing them.
@MainActor
public protocol ScreenSharing: AnyObject {
    /// A capture stopped on its own (permission revoked…): the reason and who was viewing it.
    var onStopped: ((String, Set<String>) -> Void)? { get set }
    /// A display's capture stopped because the display is gone: whoever was viewing it must be moved.
    var onDisplaysChanged: (() -> Void)? { get set }

    /// Rectangle (global coordinates, origin at top left) of the display this iPhone is viewing.
    func displayFrame(for viewer: String) -> CGRect?
    /// Starts sending `viewer` the requested display (or the one it was already viewing, or the main one).
    func start(for viewer: String, sink: ScreenSink, displayID: UInt32?) async throws -> ScreenInfo
    func stop(for viewer: String)
    func stopAll()
    /// After a display is connected or disconnected: whoever was viewing one that's gone moves to the main one.
    func displaysChanged() async -> [String: DisplayChange]
}

/// The iPhone's mouse and keyboard turned into system events.
@MainActor
public protocol InputControlling: AnyObject {
    func handle(_ event: InputEvent, on frame: CGRect)
    /// Releases any buttons left pressed (if the iPhone leaves in the middle of a drag).
    func releaseAll()
}

/// The macOS permissions screen sharing needs, and the assistant that helps grant them at the Mac.
@MainActor
public protocol PermissionsGuiding: AnyObject {
    var current: ScreenPermissions { get }
    /// Screen Recording (also needed for the Mac's sound).
    var canCapture: Bool { get }
    func show()
}

/// The shared clipboard while the screen is being viewed.
@MainActor
public protocol ClipboardSharing: AnyObject {
    /// Text copied on the Mac.
    var onCopy: ((String) -> Void)? { get set }
    /// Starts watching (if it wasn't already). Whatever was already copied isn't sent.
    func start()
    func stop()
    /// What the iPhone pastes. It isn't sent back as a new copy.
    func set(_ text: String)
}
