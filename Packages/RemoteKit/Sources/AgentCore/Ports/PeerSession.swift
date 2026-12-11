import Foundation
import RemoteKit

/// Where a display's frames go (a video track). Opaque to the core: only the screen adapter feeds it.
public protocol ScreenSink: AnyObject {}

/// A connection's audio channel: the Mac's sound goes out, the iPhone's microphone comes in.
public protocol AudioChannel: AnyObject, Sendable {
    /// What arrives from the iPhone (nil stops listening).
    func onPacket(_ handler: (@Sendable (AudioPacket) -> Void)?)
    @discardableResult
    func send(_ packet: AudioPacket) -> Bool
}

/// One iPhone's live connection (the WebRTC session), as the core sees it.
@MainActor
public protocol PeerSession: AnyObject {
    /// Sends a frame over the control channel (dropped if the channel is closed).
    func send(_ frame: ControlFrame)
    /// Where to feed the screen (nil if the iPhone didn't offer video: an old app).
    func openScreenSink() -> ScreenSink?
    var audioChannel: AudioChannel { get }
}

/// The live sessions, by iPhone: a session that was replaced or closed is no longer the current one.
@MainActor
public protocol SessionDirectory: AnyObject {
    func session(for phoneID: String) -> PeerSession?
}
