import PhoneCore
import RemoteKit
import SwiftUI

/// Close, display choice, zoom, permissions, sound and microphone, paste, clipboard history and
/// keyboard, floating over the Mac's screen.
struct ScreenTopBar: View {
    let store: Store<ScreenState, ScreenIntent>
    let audio: Store<AudioState, AudioIntent>
    let clipboard: Store<ClipboardState, ClipboardIntent>
    let close: () -> Void

    private var state: ScreenState { store.state }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: close) {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Cerrar pantalla")
            .accessibilityIdentifier("screen.close")

            if let info = state.info, state.canChooseDisplay {
                displayMenu(info)
            }

            Spacer()

            if state.viewport.isZoomed {
                Button {
                    withAnimation(.spring(duration: 0.3)) { _ = store.send(.resetZoom) }
                } label: {
                    Text(state.zoomLabel)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.2), in: Capsule())
                }
                .accessibilityLabel("Quitar zoom")
                .accessibilityIdentifier("screen.zoomReset")
            }

            if state.isViewOnly {
                Button {
                    store.send(.showPermissions(true))
                } label: {
                    Label("Solo ver · Arreglar", systemImage: "hand.raised.slash")
                        .font(.caption)
                }
                .accessibilityIdentifier("screen.viewOnly")
            }

            ScreenAudioButtons(store: audio, isConnected: state.isConnected)

            // The system paste button: reads the iPhone's clipboard without the iOS prompt.
            PasteButton(payloadType: String.self) { strings in
                Task { @MainActor in
                    store.send(.paste(strings))
                    clipboard.send(.pastedFromPhone(strings))
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .tint(.white.opacity(0.25))
            .disabled(!state.canControl)
            .accessibilityIdentifier("screen.paste")

            Button {
                clipboard.send(.show(true))
            } label: {
                Image(systemName: "list.clipboard")
            }
            .accessibilityLabel("Historial del portapapeles")
            .accessibilityIdentifier("screen.clipboardHistory")

            Button {
                store.send(.toggleKeyboard)
            } label: {
                Image(systemName: state.keyboardOn ? "keyboard.chevron.compact.down" : "keyboard")
            }
            .disabled(!state.canControl)
            .accessibilityLabel(state.keyboardOn ? L("Ocultar teclado") : L("Teclado"))
            .accessibilityIdentifier("screen.keyboard")
        }
        .font(.body.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .floatingGlass(in: Capsule(), interactive: true)
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func displayMenu(_ info: ScreenInfo) -> some View {
        Menu {
            ForEach(info.displays) { display in
                Button {
                    store.send(.chooseDisplay(display))
                } label: {
                    if display.id == info.displayID {
                        Label(display.name, systemImage: "checkmark")
                    } else {
                        Text(display.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "display.2")
                Text(state.displayName).lineLimit(1)
                if state.switching { ProgressView().controlSize(.mini).tint(.white) }
            }
        }
        .accessibilityLabel("Elegir pantalla")
        .accessibilityIdentifier("screen.displays")
    }
}

/// The keys the iPhone keyboard doesn't have, and sticky modifiers.
struct KeysBar: View {
    let store: Store<ScreenState, ScreenIntent>

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                KeyButton(label: "esc") { store.send(.key(.escape)) }
                KeyButton(label: "⇥") { store.send(.key(.tab)) }
                ForEach(Modifier.allCases, id: \.self) { modifier in
                    KeyButton(label: modifier.symbol, isOn: store.state.modifiers.contains(modifier)) {
                        store.send(.toggleModifier(modifier))
                    }
                    .accessibilityIdentifier("key.\(modifier.rawValue)")
                }
                KeyButton(label: "←") { store.send(.key(.left)) }
                KeyButton(label: "↑") { store.send(.key(.up)) }
                KeyButton(label: "↓") { store.send(.key(.down)) }
                KeyButton(label: "→") { store.send(.key(.right)) }
                KeyButton(label: "⌦") { store.send(.key(.forwardDelete)) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .barGlass()
    }
}

/// What covers the screen: an error (with retry and permissions), the connection, loading, or the hint.
struct ScreenOverlay: View {
    let store: Store<ScreenState, ScreenIntent>
    let retry: () -> Void

    private var state: ScreenState { store.state }

    var body: some View {
        if let errorMessage = state.errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title)
                Text(errorMessage).multilineTextAlignment(.center)
                if state.missingPermissions {
                    Button("Configurar permisos del Mac") { store.send(.showPermissions(true)) }
                        .prominentButtonStyle()
                        .accessibilityIdentifier("screen.permissions")
                }
                Button("Reintentar", action: retry)
                    .secondaryButtonStyle()
                    .tint(.white)
                    .disabled(!state.isConnected)
            }
            .foregroundStyle(.white)
            .padding(24)
            .floatingGlass(in: RoundedRectangle(cornerRadius: 16), darkness: 0.7)
            .padding(32)
            .accessibilityIdentifier("screen.error")
        } else if !state.isConnected {
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(state.phase.label).foregroundStyle(.white)
            }
        } else if !state.hasFrame {
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Cargando la pantalla…").foregroundStyle(.white)
            }
        } else {
            Color.clear
                .accessibilityElement()
                .accessibilityIdentifier("screen.ready")
                .allowsHitTesting(false)
            if state.showHint {
                Text("Toca: clic · Mantén: clic derecho · Mantén y mueve: arrastrar · Dos dedos: desplazar · Pellizca: zoom")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .floatingGlass(in: Capsule(), darkness: 0.6)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }
}

private extension Modifier {
    var symbol: String {
        switch self {
        case .command: "⌘"
        case .option: "⌥"
        case .control: "⌃"
        case .shift: "⇧"
        }
    }
}

private struct KeyButton: View {
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(.body, design: .rounded).weight(.medium))
                .frame(minWidth: 40, minHeight: 36)
                .background(isOn ? Color.accentColor : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(isOn ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}
