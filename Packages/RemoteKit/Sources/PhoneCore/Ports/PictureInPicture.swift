import Foundation

/// The Mac's screen in iOS's floating window (Picture in Picture), so sound and microphone can
/// keep going while the user is in another app without losing sight of the Mac.
@MainActor
public protocol PictureInPicture: AnyObject {
    /// Lets iOS float the screen on its own when the app goes to the background from the screen view.
    func setAutomatic(_ on: Bool)
    /// Floats the screen now (the screen view is closing).
    func start()
    func stop()
    /// What happens to the floating window.
    func events() -> AsyncStream<PictureInPictureEvent>
}

public enum PictureInPictureEvent: Equatable, Sendable {
    case started
    /// iOS didn't let it start (in the background, or without video yet).
    case failed
    /// The user tapped the button to go back to the app: the screen view opens again.
    case restore
    case stopped
}
