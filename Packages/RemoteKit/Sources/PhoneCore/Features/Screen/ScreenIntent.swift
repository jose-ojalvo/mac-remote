import Foundation
import RemoteKit

public enum DragPhase: Equatable, Sendable { case began, changed, ended }

public enum ScreenIntent: Equatable {
    // Lifecycle
    case start
    case update(MacUpdate)
    /// The view built (or couldn't build) a new video view for the current connection.
    case startSession(hasVideo: Bool)
    case started(ScreenInfo)
    case startFailed(String)
    case screenRecordingMissing
    case firstFrame
    case hintExpired
    case disappeared
    case showNotice(String)
    case noticeExpired(String)
    case copiedExpired(String)

    // Displays and permissions
    case chooseDisplay(DisplayInfo)
    case displaySwitched(ScreenInfo)
    case switchFailed(String)
    case showPermissions(Bool)
    /// The guide says everything is granted: the session starts again.
    case permissionsReady

    // Touch (view points)
    case resize(width: Double, height: Double)
    case tap(x: Double, y: Double)
    case doubleTap(x: Double, y: Double)
    case longPress(x: Double, y: Double)
    case pan(dx: Double, dy: Double)
    case drag(DragPhase, x: Double, y: Double)
    case scroll(dx: Double, dy: Double, x: Double, y: Double)
    case zoom(factor: Double, anchorX: Double, anchorY: Double, panX: Double, panY: Double)
    case resetZoom

    // Keyboard
    case setKeyboard(Bool)
    case toggleKeyboard
    case toggleModifier(Modifier)
    case typed(String)
    case deleteBackward
    case key(Key)
    case paste([String])
}
