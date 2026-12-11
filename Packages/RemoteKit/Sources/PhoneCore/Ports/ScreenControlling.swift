import Foundation
import RemoteKit

/// Seeing and controlling the Mac's screen. The video itself is drawn by the app (adapter);
/// the core only starts and stops the stream and sends input.
@MainActor
public protocol ScreenControlling: AnyObject {
    /// nil: the display already shown, or the main one.
    func startScreen(displayID: UInt32?) async throws -> ScreenInfo
    func stopScreen()
    /// Mouse and keyboard. Without a connection they're lost, as in any remote desktop.
    func send(_ event: InputEvent)
    /// Puts the text on the Mac's clipboard and pastes it wherever the cursor is.
    func pasteOnMac(_ text: String) async throws
    func screenPermissions() async throws -> ScreenPermissions
    func showPermissionsAssistant() async throws
}
