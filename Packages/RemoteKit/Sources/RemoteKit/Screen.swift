import Foundation

// MARK: - Remote desktop (phase 2)

/// The two macOS permissions needed to see and control the Mac.
public struct ScreenPermissions: Codable, Equatable, Sendable {
    /// Screen Recording: to see.
    public var screenRecording: Bool
    /// Accessibility: to move the mouse and type.
    public var accessibility: Bool

    public init(screenRecording: Bool, accessibility: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
    }

    public var allGranted: Bool { screenRecording && accessibility }
}

/// A Mac display (the built-in one, an external monitor…).
public struct DisplayInfo: Codable, Equatable, Sendable, Identifiable {
    /// The macOS CGDirectDisplayID.
    public var id: UInt32
    public var name: String
    /// In points, as macOS sees it.
    public var width: Int
    public var height: Int
    public var isMain: Bool

    public init(id: UInt32, name: String, width: Int, height: Int, isMain: Bool) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.isMain = isMain
    }
}

/// What the Mac reports when it starts sharing the screen.
public struct ScreenInfo: Codable, Equatable, Sendable {
    /// Pixel size of the video the Mac sends (not the actual display's, which may be larger).
    public var width: Int
    public var height: Int
    /// false if the Mac lacks the Accessibility permission: the screen is visible but can't be controlled.
    public var canControl: Bool
    /// The display being sent and all available ones, so you can switch.
    public var displayID: UInt32
    public var displays: [DisplayInfo]

    public init(width: Int, height: Int, canControl: Bool, displayID: UInt32 = 0, displays: [DisplayInfo] = []) {
        self.width = width
        self.height = height
        self.canControl = canControl
        self.displayID = displayID
        self.displays = displays
    }

    public var display: DisplayInfo? { displays.first { $0.id == displayID } }

    public var aspectRatio: Double { height > 0 ? Double(width) / Double(height) : 16.0 / 10.0 }
}

/// Mouse and keyboard from the iPhone to the Mac. Coordinates are normalized (0…1 over the shared
/// display), so they don't depend on the video's resolution or the Mac's.
public enum InputEvent: Codable, Equatable, Sendable {
    case move(x: Double, y: Double)
    case down(MouseButton, x: Double, y: Double)
    case up(MouseButton, x: Double, y: Double)
    case click(MouseButton, x: Double, y: Double, count: Int)
    /// In screen points; positive = content moves down/right (like on the trackpad).
    case scroll(dx: Double, dy: Double, x: Double, y: Double)
    /// Raw text (accents and emoji included): doesn't depend on the Mac's keyboard layout.
    case text(String)
    case key(Key, modifiers: [Modifier])

    /// The most the Mac accepts in a single text event.
    public static let maxTextLength = 2_000

    /// Clamps off-screen coordinates and excessive text: the Mac doesn't trust the iPhone.
    public var sanitized: InputEvent {
        func c(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        func s(_ v: Double) -> Double { v.isFinite ? min(max(v, -5_000), 5_000) : 0 }
        switch self {
        case .move(let x, let y): return .move(x: c(x), y: c(y))
        case .down(let b, let x, let y): return .down(b, x: c(x), y: c(y))
        case .up(let b, let x, let y): return .up(b, x: c(x), y: c(y))
        case .click(let b, let x, let y, let count): return .click(b, x: c(x), y: c(y), count: min(max(count, 1), 3))
        case .scroll(let dx, let dy, let x, let y): return .scroll(dx: s(dx), dy: s(dy), x: c(x), y: c(y))
        case .text(let text): return .text(String(text.prefix(Self.maxTextLength)))
        case .key: return self
        }
    }
}

public enum MouseButton: String, Codable, Sendable { case left, right }

public enum Modifier: String, Codable, Sendable, CaseIterable { case command, option, control, shift }

/// Non-text keys, plus letters/digits for shortcuts (⌘C, ⌘⇥…).
public enum Key: Codable, Equatable, Sendable {
    case returnKey, tab, escape, delete, forwardDelete, space
    case left, right, up, down, home, end, pageUp, pageDown
    /// A letter or digit (a-z, 0-9) with modifiers: for shortcuts.
    case character(String)

    /// macOS virtual key code (ANSI layout). nil if there isn't one.
    public var macKeyCode: UInt16? {
        switch self {
        case .returnKey: return 36
        case .tab: return 48
        case .escape: return 53
        case .delete: return 51
        case .forwardDelete: return 117
        case .space: return 49
        case .left: return 123
        case .right: return 124
        case .down: return 125
        case .up: return 126
        case .home: return 115
        case .end: return 119
        case .pageUp: return 116
        case .pageDown: return 121
        case .character(let text):
            guard text.count == 1, let char = text.lowercased().first else { return nil }
            return Self.ansiKeyCodes[char]
        }
    }

    private static let ansiKeyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46
    ]
}

// MARK: - Geometry

/// A rectangle in view points (the Mac's screen inside the iPhone's view).
public struct ScreenRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Where the Mac's screen is drawn inside the iPhone's view, and which Mac point lies
/// under each finger. Fits with letterboxing (aspect fit) and supports zoom and panning.
public struct ScreenViewport: Equatable, Sendable {
    public var viewWidth: Double
    public var viewHeight: Double
    public var aspectRatio: Double
    /// 1 = the whole screen fits in the view.
    public var zoom: Double
    /// Content offset in view points (after zoom).
    public var offsetX: Double
    public var offsetY: Double

    public static let maxZoom = 5.0

    public init(viewWidth: Double, viewHeight: Double, aspectRatio: Double, zoom: Double = 1, offsetX: Double = 0, offsetY: Double = 0) {
        self.viewWidth = viewWidth
        self.viewHeight = viewHeight
        self.aspectRatio = aspectRatio > 0 ? aspectRatio : 16.0 / 10.0
        self.zoom = zoom
        self.offsetX = offsetX
        self.offsetY = offsetY
        clamp()
    }

    /// Screen rect without zoom (centered, letterboxed).
    public var fittedSize: (width: Double, height: Double) {
        guard viewWidth > 0, viewHeight > 0 else { return (0, 0) }
        if viewWidth / viewHeight > aspectRatio {
            return (viewHeight * aspectRatio, viewHeight)
        }
        return (viewWidth, viewWidth / aspectRatio)
    }

    /// Screen rect with zoom and offset, in view points.
    public var contentRect: ScreenRect {
        let fitted = fittedSize
        let width = fitted.width * zoom
        let height = fitted.height * zoom
        return ScreenRect(x: (viewWidth - width) / 2 + offsetX, y: (viewHeight - height) / 2 + offsetY, width: width, height: height)
    }

    /// Mac point (0…1) under a view point. Outside the screen, it clamps to the edge.
    public func normalized(x: Double, y: Double) -> (x: Double, y: Double) {
        let rect = contentRect
        guard rect.width > 0, rect.height > 0 else { return (0.5, 0.5) }
        let nx = (x - rect.x) / rect.width
        let ny = (y - rect.y) / rect.height
        return (min(max(nx, 0), 1), min(max(ny, 0), 1))
    }

    /// Zooms while keeping the view point (anchorX, anchorY) fixed.
    public mutating func zoom(by factor: Double, anchorX: Double, anchorY: Double) {
        guard factor.isFinite, factor > 0 else { return }
        let newZoom = min(max(zoom * factor, 1), Self.maxZoom)
        let applied = newZoom / zoom
        let centerX = viewWidth / 2 + offsetX
        let centerY = viewHeight / 2 + offsetY
        offsetX += (anchorX - centerX) * (1 - applied)
        offsetY += (anchorY - centerY) * (1 - applied)
        zoom = newZoom
        clamp()
    }

    public mutating func pan(dx: Double, dy: Double) {
        offsetX += dx
        offsetY += dy
        clamp()
    }

    public var isZoomed: Bool { zoom > 1.01 }

    /// Back to the whole screen.
    public mutating func resetZoom() {
        zoom = 1
        offsetX = 0
        offsetY = 0
    }

    /// Pan limits: when zoomed you never see more black band than without zoom (the bands
    /// above and below when a landscape Mac is shown on a portrait iPhone). That way you can reach
    /// any corner and, when zooming near an edge, what's under your fingers doesn't move.
    /// Without zoom, always centered.
    private mutating func clamp() {
        zoom = min(max(zoom.isFinite ? zoom : 1, 1), Self.maxZoom)
        guard isZoomed else {
            offsetX = 0
            offsetY = 0
            return
        }
        let fitted = fittedSize
        let maxX = fitted.width * (zoom - 1) / 2
        let maxY = fitted.height * (zoom - 1) / 2
        offsetX = min(max(offsetX.isFinite ? offsetX : 0, -maxX), maxX)
        offsetY = min(max(offsetY.isFinite ? offsetY : 0, -maxY), maxY)
    }
}

/// Video size for a display: at most `maxLongSide` on the long side, never upscaled,
/// and with even sides (the encoder requires it).
public enum ScreenSizing {
    public static let maxLongSide = 1920

    public static func videoSize(width: Int, height: Int, maxLongSide: Int = maxLongSide) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (2, 2) }
        let scale = min(1, Double(maxLongSide) / Double(max(width, height)))
        func even(_ v: Double) -> Int { max(2, Int(v.rounded()) & ~1) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }
}
