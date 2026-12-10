import Foundation

// MARK: - Escritorio remoto (fase 2)

/// Los dos permisos de macOS que hacen falta para ver y controlar el Mac.
public struct ScreenPermissions: Codable, Equatable, Sendable {
    /// Grabación de pantalla: para ver.
    public var screenRecording: Bool
    /// Accesibilidad: para mover el ratón y escribir.
    public var accessibility: Bool

    public init(screenRecording: Bool, accessibility: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
    }

    public var allGranted: Bool { screenRecording && accessibility }
}

/// Una pantalla del Mac (la integrada, un monitor externo…).
public struct DisplayInfo: Codable, Equatable, Sendable, Identifiable {
    /// El CGDirectDisplayID de macOS.
    public var id: UInt32
    public var name: String
    /// En puntos, como la ve macOS.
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

/// Lo que el Mac cuenta al empezar a compartir la pantalla.
public struct ScreenInfo: Codable, Equatable, Sendable {
    /// Tamaño en píxeles del vídeo que manda el Mac (no el de la pantalla real, que puede ser mayor).
    public var width: Int
    public var height: Int
    /// false si al Mac le falta el permiso de Accesibilidad: se ve la pantalla, pero no se controla.
    public var canControl: Bool
    /// La pantalla que se está mandando y todas las que hay, para poder cambiar.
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

/// Ratón y teclado del iPhone al Mac. Las coordenadas van normalizadas (0…1 sobre la pantalla
/// compartida), así no dependen de la resolución del vídeo ni de la del Mac.
public enum InputEvent: Codable, Equatable, Sendable {
    case move(x: Double, y: Double)
    case down(MouseButton, x: Double, y: Double)
    case up(MouseButton, x: Double, y: Double)
    case click(MouseButton, x: Double, y: Double, count: Int)
    /// En puntos de pantalla; positivo = el contenido baja/va a la derecha (como en el trackpad).
    case scroll(dx: Double, dy: Double, x: Double, y: Double)
    /// Texto tal cual (incluye acentos y emojis): no depende de la distribución del teclado del Mac.
    case text(String)
    case key(Key, modifiers: [Modifier])

    /// Lo que el Mac acepta como mucho en un solo evento de texto.
    public static let maxTextLength = 2_000

    /// Recorta coordenadas fuera de la pantalla y texto excesivo: el Mac no se fía del iPhone.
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

/// Teclas que no son texto, y letras/números para atajos (⌘C, ⌘⇥…).
public enum Key: Codable, Equatable, Sendable {
    case returnKey, tab, escape, delete, forwardDelete, space
    case left, right, up, down, home, end, pageUp, pageDown
    /// Una letra o número (a-z, 0-9) con modificadores: para atajos.
    case character(String)

    /// Código de tecla virtual de macOS (distribución ANSI). nil si no existe.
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
        "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    ]
}

// MARK: - Geometría

/// Dónde se dibuja la pantalla del Mac dentro de la vista del iPhone, y qué punto del Mac hay
/// bajo cada dedo. Se ajusta con bandas (aspect fit) y admite zoom y desplazamiento.
public struct ScreenViewport: Equatable, Sendable {
    public var viewWidth: Double
    public var viewHeight: Double
    public var aspectRatio: Double
    /// 1 = la pantalla entera cabe en la vista.
    public var zoom: Double
    /// Desplazamiento del contenido en puntos de la vista (tras el zoom).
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

    /// Rectángulo de la pantalla sin zoom (centrado con bandas).
    public var fittedSize: (width: Double, height: Double) {
        guard viewWidth > 0, viewHeight > 0 else { return (0, 0) }
        if viewWidth / viewHeight > aspectRatio {
            return (viewHeight * aspectRatio, viewHeight)
        }
        return (viewWidth, viewWidth / aspectRatio)
    }

    /// Rectángulo de la pantalla con zoom y desplazamiento, en puntos de la vista.
    public var contentRect: (x: Double, y: Double, width: Double, height: Double) {
        let fitted = fittedSize
        let width = fitted.width * zoom
        let height = fitted.height * zoom
        return ((viewWidth - width) / 2 + offsetX, (viewHeight - height) / 2 + offsetY, width, height)
    }

    /// Punto del Mac (0…1) bajo un punto de la vista. Fuera de la pantalla, se pega al borde.
    public func normalized(x: Double, y: Double) -> (x: Double, y: Double) {
        let rect = contentRect
        guard rect.width > 0, rect.height > 0 else { return (0.5, 0.5) }
        let nx = (x - rect.x) / rect.width
        let ny = (y - rect.y) / rect.height
        return (min(max(nx, 0), 1), min(max(ny, 0), 1))
    }

    /// Hace zoom manteniendo fijo el punto (anchorX, anchorY) de la vista.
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

    /// Vuelve a la pantalla entera.
    public mutating func resetZoom() {
        zoom = 1
        offsetX = 0
        offsetY = 0
    }

    /// Límites del desplazamiento: con zoom nunca se ve más franja negra que sin él (las bandas
    /// de arriba y abajo cuando el Mac apaisado se ve en un iPhone vertical). Así se llega a
    /// cualquier rincón y, al ampliar cerca de un borde, lo que está bajo los dedos no se desplaza.
    /// Sin zoom, siempre centrada.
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

/// Tamaño del vídeo para una pantalla: como mucho `maxLongSide` en el lado largo, sin ampliar,
/// y con lados pares (lo exige el codificador).
public enum ScreenSizing {
    public static let maxLongSide = 1920

    public static func videoSize(width: Int, height: Int, maxLongSide: Int = maxLongSide) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (2, 2) }
        let scale = min(1, Double(maxLongSide) / Double(max(width, height)))
        func even(_ v: Double) -> Int { max(2, Int(v.rounded()) & ~1) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }
}
