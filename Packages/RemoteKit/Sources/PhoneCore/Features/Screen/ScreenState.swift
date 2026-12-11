import Foundation
import RemoteKit

/// The remote desktop, minus the video itself: what's shown, the zoom and pan, the keyboard
/// and the notices over the Mac's screen.
public struct ScreenState: Equatable {
    /// The screen session is rebuilt with every new connection (for example, after a 4G drop).
    /// Only compared (the view restarts its session when it changes), never read field by field.
    public struct SessionKey: Equatable, Sendable {
        // periphery:ignore
        public let generation: Int
        // periphery:ignore
        public let connected: Bool
    }

    /// A point on the Mac (0…1).
    public struct MacPoint: Equatable, Sendable {
        public var x: Double
        public var y: Double
    }

    public var phase: ConnectionPhase
    public var linkGeneration: Int
    public var info: ScreenInfo?
    public var hasFrame = false
    public var errorMessage: String?
    public var viewport = ScreenViewport(viewWidth: 0, viewHeight: 0, aspectRatio: 16.0 / 10.0)
    public var keyboardOn = false
    /// Sticky modifiers for the next key.
    public var modifiers: Set<Modifier> = []
    public var showHint = true
    /// The chosen display: kept if the connection is rebuilt.
    public var chosenDisplay: UInt32?
    public var switching = false
    public var notice: String?
    /// A preview of what was just copied on the Mac.
    public var copied: String?
    public var showingPermissions = false
    /// The permissions guide offers itself once per view; after that, from the notice.
    public var offeredPermissions = false
    public var missingPermissions = false
    public var explainedZoom = false
    /// Last point on the Mac that was touched: when the keyboard opens, it's kept in view.
    public var focusPoint: MacPoint?

    public init(phase: ConnectionPhase, linkGeneration: Int) {
        self.phase = phase
        self.linkGeneration = linkGeneration
    }

    public var isConnected: Bool { phase == .connected }
    public var sessionKey: SessionKey { SessionKey(generation: linkGeneration, connected: isConnected) }
    public var canControl: Bool { info?.canControl ?? false }
    /// Seen but not controllable (the Accessibility permission is missing on the Mac).
    public var isViewOnly: Bool { info != nil && !canControl }
    public var canChooseDisplay: Bool { (info?.displays.count ?? 0) > 1 }
    public var displayName: String { info?.display?.name ?? L("Pantalla") }
    public var zoomLabel: String { String(format: "%.1f×", viewport.zoom) }

    /// The view changed size: when zoomed, whatever was being touched (where you type) stays
    /// centered in the visible area.
    public func resized(width: Double, height: Double) -> ScreenViewport {
        var next = viewport
        next.viewWidth = width
        next.viewHeight = height
        next.pan(dx: 0, dy: 0)
        if next.isZoomed, let focusPoint {
            let rect = next.contentRect
            let x = rect.x + focusPoint.x * rect.width
            let y = rect.y + focusPoint.y * rect.height
            next.pan(dx: width / 2 - x, dy: height / 2 - y)
        }
        return next
    }

    /// A big jump in height (the keyboard opening or closing) is animated.
    public func isBigResize(toHeight height: Double) -> Bool {
        abs(height - viewport.viewHeight) > 80 && viewport.viewHeight > 0
    }

    /// The Mac point under a view point.
    func macPoint(x: Double, y: Double) -> MacPoint {
        let point = viewport.normalized(x: x, y: y)
        return MacPoint(x: point.x, y: point.y)
    }

    /// View points of a two-finger scroll, converted to the Mac screen's points.
    func scrollFactor() -> Double {
        let rect = viewport.contentRect
        return rect.height > 0 ? Double(info?.height ?? 800) / 2 / rect.height : 1
    }

    /// Shows a display's info: its shape resets the zoom.
    mutating func apply(_ info: ScreenInfo) {
        self.info = info
        chosenDisplay = info.displayID
        viewport = ScreenViewport(viewWidth: viewport.viewWidth, viewHeight: viewport.viewHeight, aspectRatio: info.aspectRatio)
    }

    /// Modifiers apply to a single key, like sticky keys.
    mutating func takeModifiers() -> [Modifier] {
        defer { modifiers.removeAll() }
        return Modifier.allCases.filter(modifiers.contains)
    }

    /// «Copiado del Mac»: one line, at most 40 characters.
    static func preview(of text: String) -> String {
        let preview = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return preview.count > 40 ? String(preview.prefix(40)) + "…" : preview
    }
}
