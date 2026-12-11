import PhoneCore
import RemoteKit
import SwiftUI

/// Hear the Mac and lend it the microphone (for example, to take a call on the Mac), from the
/// screen view's bar. The audio belongs to the session: it keeps going when the view closes.
struct ScreenAudioButtons: View {
    let store: Store<AudioState, AudioIntent>
    let isConnected: Bool

    private var state: AudioState { store.state }

    var body: some View {
        HStack(spacing: 6) {
            AudioIconToggle(
                title: "Oír el Mac", symbol: "speaker.wave.2.fill", offSymbol: "speaker.slash",
                isOn: state.hearing, busy: state.busy
            ) {
                store.send(.toggleHearing)
            }
            .accessibilityIdentifier("screen.hear")
            AudioIconToggle(
                title: "Micrófono", symbol: "mic.fill", offSymbol: "mic.slash",
                isOn: state.talking, busy: state.busy
            ) {
                store.send(.toggleTalking)
            }
            .accessibilityIdentifier("screen.talk")
        }
        .disabled(!isConnected)
        .sensoryFeedback(.selection, trigger: state.hearing)
        .sensoryFeedback(.selection, trigger: state.talking)
    }
}

/// Why the audio dropped or didn't start, floating under the screen view's bar.
struct ScreenAudioProblem: View {
    let store: Store<AudioState, AudioIntent>

    var body: some View {
        if let problem = store.state.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .floatingGlass(in: RoundedRectangle(cornerRadius: 12), darkness: 0.7)
                .padding(.horizontal, 16)
                .accessibilityIdentifier("audio.problem")
        }
    }
}

/// On the dashboard, only while sound or microphone are on (or something went wrong): what's on,
/// where it sounds, and a button to turn each one off without opening the screen.
struct AudioIndicator: View {
    let store: Store<AudioState, AudioIntent>

    private var state: AudioState { store.state }

    var body: some View {
        Group {
            if state.isActive {
                HStack(spacing: 12) {
                    Image(systemName: state.hearing ? "speaker.wave.2.fill" : "mic.fill")
                        .symbolEffect(.variableColor.iterative, isActive: state.hearing)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.summary).font(.subheadline.weight(.semibold))
                        Text("Por \(state.route). Sigue con el iPhone bloqueado.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("audio.route")
                    }
                    Spacer(minLength: 0)
                    if state.hearing {
                        offButton("Dejar de oír el Mac", symbol: "speaker.slash.fill") { store.send(.toggleHearing) }
                            .accessibilityIdentifier("audio.hearOff")
                    }
                    if state.talking {
                        offButton("Apagar el micrófono", symbol: "mic.slash.fill") { store.send(.toggleTalking) }
                            .accessibilityIdentifier("audio.talkOff")
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            if let problem = state.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("audio.problem")
            }
            #if DEBUG
                // UI tests: whether the floating window (Picture in Picture) was asked for.
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("audio.pip")
                    .accessibilityValue(Text(verbatim: pictureInPictureValue))
            #endif
        }
        .animation(.default, value: state.isActive)
    }

    #if DEBUG
        private var pictureInPictureValue: String {
            "\(state.pictureInPicture.rawValue) \(state.askedForPictureInPicture ? "asked" : "-")"
        }
    #endif

    private func offButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(state.busy)
        .accessibilityLabel(title)
    }
}

private struct AudioIconToggle: View {
    let title: LocalizedStringKey
    let symbol: String
    let offSymbol: String
    let isOn: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? symbol : offSymbol)
                .symbolEffect(.variableColor.iterative, isActive: isOn && symbol.hasPrefix("speaker"))
                .frame(width: 30, height: 30)
                .background(isOn ? Color.accentColor : Color.clear, in: Circle())
                .opacity(busy ? 0.5 : 1)
        }
        .disabled(busy)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? L("Activado") : L("Desactivado"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
