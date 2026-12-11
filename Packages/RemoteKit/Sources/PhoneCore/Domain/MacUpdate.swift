import Foundation
import RemoteKit

/// Something that changed on the connection or on the Mac without the iPhone asking.
public enum MacUpdate: Equatable, Sendable {
    case phase(ConnectionPhase)
    /// A new WebRTC connection (after a drop, for example): the screen session is rebuilt.
    case link(generation: Int)
    case status(MacStatus)
    case actions([QuickAction])
    /// The Mac stopped sharing the screen on its own (and why).
    case screenStopped(reason: String)
    /// The Mac changed displays (lid closed, monitor…): the one shown now and why.
    case screenChanged(ScreenInfo, note: String?)
    /// Something was copied on the Mac (already in the iPhone's clipboard).
    case copiedFromMac(String)
    /// The Mac stopped sending its sound (and why).
    case macSoundStopped(reason: String)
}
