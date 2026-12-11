import Foundation

/// Hearing the Mac and lending it the iPhone's microphone. Lives as long as the connection, not
/// a screen: audio keeps going while the iPhone is locked or another view is in front.
@MainActor
public protocol MacAudio: AnyObject {
    /// Where the audio goes and comes from right now (speaker, AirPods…).
    var routeName: String { get }
    func setHearing(_ on: Bool) async throws
    /// Asks for the microphone permission first when turning it on.
    func setTalking(_ on: Bool) async throws
}
