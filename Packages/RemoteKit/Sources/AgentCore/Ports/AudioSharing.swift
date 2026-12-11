import Foundation

/// Whatever plays on the Mac, sent to the iPhones listening.
@MainActor
public protocol SoundSharing: AnyObject {
    /// The capture stopped on its own, with the reason.
    var onStopped: ((String) -> Void)? { get set }
    func start(for listener: String, channel: AudioChannel) async throws
    func stop(for listener: String)
    func stopAll()
}

/// The iPhone's microphone as the Mac's microphone (one iPhone at a time).
@MainActor
public protocol MicrophoneSharing: AnyObject {
    func start(for phoneID: String, channel: AudioChannel) throws
    func stop(for phoneID: String)
}
