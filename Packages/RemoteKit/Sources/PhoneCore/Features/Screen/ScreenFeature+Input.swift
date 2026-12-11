import Foundation
import RemoteKit

/// Touch and keyboard: view points become Mac points, and input goes out in order.
extension ScreenFeature {
    func reduceInput(_ state: inout ScreenState, _ intent: ScreenIntent) -> Effect<ScreenIntent> {
        switch intent {
        case .resize(let width, let height):
            state.viewport = state.resized(width: width, height: height)
        case .tap(let x, let y):
            let point = state.macPoint(x: x, y: y)
            state.focusPoint = point
            return send(.click(.left, x: point.x, y: point.y, count: 1), state)
        case .doubleTap(let x, let y):
            let point = state.macPoint(x: x, y: y)
            state.focusPoint = point
            return send(.click(.left, x: point.x, y: point.y, count: 2), state)
        case .longPress(let x, let y):
            let point = state.macPoint(x: x, y: y)
            return send(.click(.right, x: point.x, y: point.y, count: 1), state)
        case .pan(let dx, let dy):
            state.viewport.pan(dx: dx, dy: dy)
        case .drag(let phase, let x, let y):
            let point = state.macPoint(x: x, y: y)
            switch phase {
            case .began: return send(.down(.left, x: point.x, y: point.y), state)
            case .changed: return send(.move(x: point.x, y: point.y), state)
            case .ended: return send(.up(.left, x: point.x, y: point.y), state)
            }
        case .scroll(let dx, let dy, let x, let y):
            let point = state.macPoint(x: x, y: y)
            let factor = state.scrollFactor()
            return send(.scroll(dx: dx * factor, dy: dy * factor, x: point.x, y: point.y), state)
        case .zoom(let factor, let anchorX, let anchorY, let panX, let panY):
            return zoom(&state, factor: factor, anchor: (anchorX, anchorY), pan: (panX, panY))
        case .resetZoom:
            state.viewport.resetZoom()
        default:
            return reduceKeyboard(&state, intent)
        }
        return .none
    }

    private func reduceKeyboard(_ state: inout ScreenState, _ intent: ScreenIntent) -> Effect<ScreenIntent> {
        switch intent {
        case .setKeyboard(let on):
            state.keyboardOn = on
        case .toggleKeyboard:
            state.keyboardOn.toggle()
        case .toggleModifier(let modifier):
            if state.modifiers.contains(modifier) { state.modifiers.remove(modifier) } else { state.modifiers.insert(modifier) }
        case .typed(let text):
            return typed(text, &state)
        case .deleteBackward:
            return send(.key(.delete, modifiers: state.takeModifiers()), state)
        case .key(let key):
            return send(.key(key, modifiers: state.takeModifiers()), state)
        case .paste(let strings):
            guard let text = strings.first, !text.isEmpty else { return .none }
            return .run { [screen] send in
                do {
                    try await screen.pasteOnMac(text)
                } catch {
                    await send(.showNotice(error.localizedDescription))
                }
            }
        default:
            break
        }
        return .none
    }

    /// Return is a key; a letter with modifiers is a shortcut; anything else is text.
    private func typed(_ text: String, _ state: inout ScreenState) -> Effect<ScreenIntent> {
        if text == "\n" {
            return send(.key(.returnKey, modifiers: state.takeModifiers()), state)
        }
        if !state.modifiers.isEmpty, text.count == 1, Key.character(text).macKeyCode != nil {
            return send(.key(.character(text.lowercased()), modifiers: state.takeModifiers()), state)
        }
        state.modifiers.removeAll()
        return send(.text(text), state)
    }

    private func zoom(
        _ state: inout ScreenState, factor: Double, anchor: (x: Double, y: Double), pan: (x: Double, y: Double)
    ) -> Effect<ScreenIntent> {
        state.viewport.zoom(by: factor, anchorX: anchor.x, anchorY: anchor.y)
        state.viewport.pan(dx: pan.x, dy: pan.y)
        guard state.viewport.isZoomed, !state.explainedZoom else { return .none }
        state.explainedZoom = true
        return show(notice: L("Con zoom, un dedo mueve la vista. Para arrastrar en el Mac, mantén pulsado y mueve."), in: &state)
    }

    /// Only when the Mac lets us control it; in order, right away.
    private func send(_ event: InputEvent, _ state: ScreenState) -> Effect<ScreenIntent> {
        guard state.canControl else { return .none }
        return .immediate { [screen] in screen.send(event) }
    }
}
