import Foundation

/// The Mac's screen in iOS's floating window (Picture in Picture), so leaving the app from the
/// screen view doesn't mean losing sight of the Mac.
@MainActor
public protocol PictureInPicture: AnyObject {
    /// Lets iOS float the screen on its own when the app leaves (home, another app, the lock).
    func setAutomatic(_ on: Bool)
    /// Closes the floating window (even if iOS doesn't think it's open).
    func stop()
    /// What happens to the floating window.
    func events() -> AsyncStream<PictureInPictureEvent>
}

public enum PictureInPictureEvent: Equatable, Sendable {
    case started
    /// iOS didn't let it start (without video yet, for example).
    case failed
    /// The user tapped the button to go back to the app: the screen view opens again.
    case restore
    case stopped
}
