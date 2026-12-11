import AgentCore
import AppKit
import ApplicationServices
import Foundation
import RemoteKit

/// Turns the iPhone's mouse and keyboard into system events.
///
/// Needs the Accessibility permission: without it macOS silently drops the events.
/// Only used for the iPhones currently viewing the screen.
@MainActor
final class InputInjector: InputControlling {
    /// The screen seen by whoever sends the event, in global coordinates (origin at top left).
    private var displayFrame: CGRect = .zero
    private var buttonsDown: Set<MouseButton> = []

    static var canControl: Bool { TestMode.isActive ? !TestMode.lacks("accessibility") : AXIsProcessTrusted() }

    /// Opens the macOS dialog to grant Accessibility (only at the Mac).
    static func requestControlPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Global point for normalized coordinates (0…1), within the screen.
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

    // MARK: - Events

    private func point(_ x: Double, _ y: Double) -> CGPoint { Self.point(x: x, y: y, in: displayFrame) }

    private func cg(_ button: MouseButton) -> CGMouseButton { button == .left ? .left : .right }

    private func postMouse(_ type: CGEventType, at location: CGPoint, button: CGMouseButton, clickState: Int? = nil) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: button)
        guard let event else { return }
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

    /// Unicode text as is: it doesn't depend on the Mac's keyboard layout.
    /// Line breaks are sent as the Return key (many fields don't accept them as text).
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

    /// Releases any buttons left pressed (if the iPhone leaves in the middle of a drag).
    func releaseAll() {
        for button in buttonsDown {
            handle(.up(button, x: 0.5, y: 0.5))
        }
        buttonsDown.removeAll()
    }

    // MARK: - Test mode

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

    /// In test mode, logs to input.log what it would have done.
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
