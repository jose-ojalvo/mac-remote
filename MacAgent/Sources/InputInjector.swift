import AppKit
import ApplicationServices
import Foundation
import RemoteKit

/// Convierte el ratón y el teclado del iPhone en eventos del sistema.
///
/// Necesita el permiso de Accesibilidad: sin él macOS descarta los eventos en silencio.
/// Solo se usa para los iPhones que están viendo la pantalla en ese momento.
@MainActor
final class InputInjector {
    /// La pantalla que ve quien manda el evento, en coordenadas globales (origen arriba a la izquierda).
    private var displayFrame: CGRect = .zero
    private var buttonsDown: Set<MouseButton> = []

    static var canControl: Bool { TestMode.isActive ? !TestMode.lacks("accessibility") : AXIsProcessTrusted() }

    /// Abre el diálogo de macOS para conceder Accesibilidad (solo delante del Mac).
    static func requestControlPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Punto global para unas coordenadas normalizadas (0…1), dentro de la pantalla.
    nonisolated static func point(x: Double, y: Double, in frame: CGRect) -> CGPoint {
        let px = frame.minX + min(max(x, 0), 1) * frame.width
        let py = frame.minY + min(max(y, 0), 1) * frame.height
        return CGPoint(x: min(px, frame.maxX - 1), y: min(py, frame.maxY - 1))
    }

    func handle(_ event: InputEvent, on frame: CGRect) {
        displayFrame = frame
        handle(event)
    }

    private func handle(_ event: InputEvent) {
        if TestMode.isActive {
            Self.recordForTests(Self.describe(event))
            return
        }
        switch event {
        case .move(let x, let y):
            let type: CGEventType = buttonsDown.contains(.left) ? .leftMouseDragged
                : buttonsDown.contains(.right) ? .rightMouseDragged : .mouseMoved
            postMouse(type, at: point(x, y), button: buttonsDown.contains(.right) ? .right : .left)
        case .down(let button, let x, let y):
            buttonsDown.insert(button)
            postMouse(button == .left ? .leftMouseDown : .rightMouseDown, at: point(x, y), button: cg(button))
        case .up(let button, let x, let y):
            buttonsDown.remove(button)
            postMouse(button == .left ? .leftMouseUp : .rightMouseUp, at: point(x, y), button: cg(button))
        case .click(let button, let x, let y, let count):
            let location = point(x, y)
            postMouse(.mouseMoved, at: location, button: .left)
            for click in 1...max(1, count) {
                postMouse(button == .left ? .leftMouseDown : .rightMouseDown, at: location, button: cg(button), clickState: click)
                postMouse(button == .left ? .leftMouseUp : .rightMouseUp, at: location, button: cg(button), clickState: click)
            }
        case .scroll(let dx, let dy, let x, let y):
            postMouse(.mouseMoved, at: point(x, y), button: .left)
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                    wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)?
                .post(tap: .cghidEventTap)
        case .text(let text):
            type(text)
        case .key(let key, let modifiers):
            guard let code = key.macKeyCode else { return }
            postKey(code, flags: flags(modifiers))
        }
    }

    // MARK: - Eventos

    private func point(_ x: Double, _ y: Double) -> CGPoint { Self.point(x: x, y: y, in: displayFrame) }

    private func cg(_ button: MouseButton) -> CGMouseButton { button == .left ? .left : .right }

    private func postMouse(_ type: CGEventType, at location: CGPoint, button: CGMouseButton, clickState: Int? = nil) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: button) else { return }
        if let clickState { event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState)) }
        event.post(tap: .cghidEventTap)
    }

    private func postKey(_ code: UInt16, flags: CGEventFlags) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    /// Texto Unicode tal cual: no depende de la distribución de teclado del Mac.
    /// Los saltos de línea van como tecla Retorno (en muchos campos el texto no los acepta).
    private func type(_ text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            if index > 0 { postKey(36, flags: []) }
            let units = Array(String(line).utf16)
            var start = 0
            while start < units.count {
                let chunk = Array(units[start..<min(start + 20, units.count)])
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    event.post(tap: .cghidEventTap)
                }
                start += 20
            }
        }
    }

    private func flags(_ modifiers: [Modifier]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for modifier in modifiers {
            switch modifier {
            case .command: flags.insert(.maskCommand)
            case .option: flags.insert(.maskAlternate)
            case .control: flags.insert(.maskControl)
            case .shift: flags.insert(.maskShift)
            }
        }
        return flags
    }

    /// Suelta los botones que quedaran pulsados (si el iPhone se va a mitad de un arrastre).
    func releaseAll() {
        for button in buttonsDown {
            handle(.up(button, x: 0.5, y: 0.5))
        }
        buttonsDown.removeAll()
    }

    // MARK: - Modo de pruebas

    nonisolated static func describe(_ event: InputEvent) -> String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        switch event {
        case .move(let x, let y): return "move \(f(x)) \(f(y))"
        case .down(let b, let x, let y): return "down \(b.rawValue) \(f(x)) \(f(y))"
        case .up(let b, let x, let y): return "up \(b.rawValue) \(f(x)) \(f(y))"
        case .click(let b, let x, let y, let count): return "click \(b.rawValue) \(f(x)) \(f(y)) x\(count)"
        case .scroll(let dx, let dy, _, _): return "scroll \(f(dx)) \(f(dy))"
        case .text(let text): return "text \(text)"
        case .key(let key, let modifiers):
            let name: String
            if case .character(let c) = key { name = c } else { name = "\(key)" }
            return (["key", name] + modifiers.map(\.rawValue)).joined(separator: " ")
        }
    }

    /// En modo de pruebas anota en input.log lo que habría hecho.
    nonisolated static func recordForTests(_ line: String) {
        guard TestMode.isActive else { return }
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: AgentPaths.inputLog) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: AgentPaths.inputLog)
        }
    }
}
