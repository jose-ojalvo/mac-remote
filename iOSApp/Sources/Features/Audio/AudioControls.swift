import PhoneCore
import RemoteKit
import SwiftUI

/// Hear the Mac and lend it the microphone (for example, to take a call on the Mac).
struct AudioControls: View {
    let store: Store<AudioState, AudioIntent>
    let isConnected: Bool

    private var state: AudioState { store.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AudioToggle(
                    title: "Oír el Mac", symbol: "speaker.wave.2.fill", offSymbol: "speaker.slash",
                    isOn: state.hearing, busy: state.busy
                ) {
                    store.send(.toggleHearing)
                }
                .accessibilityIdentifier("audio.hear")
                AudioToggle(
                    title: "Micrófono", symbol: "mic.fill", offSymbol: "mic.slash",
                    isOn: state.talking, busy: state.busy
                ) {
                    store.send(.toggleTalking)
                }
                .accessibilityIdentifier("audio.talk")
            }
            if let problem = state.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("audio.problem")
            } else if state.isActive {
                Label("Por \(state.route). Sigue con el iPhone bloqueado.", systemImage: "airpodspro")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("audio.route")
            }
        }
        .disabled(!isConnected)
        .sensoryFeedback(.selection, trigger: state.hearing)
        .sensoryFeedback(.selection, trigger: state.talking)
    }
}

private struct AudioToggle: View {
    let title: LocalizedStringKey
    let symbol: String
    let offSymbol: String
    let isOn: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isOn ? symbol : offSymbol)
                    .symbolEffect(.variableColor.iterative, isActive: isOn && symbol.hasPrefix("speaker"))
                    .frame(width: 22)
                Text(title).fontWeight(.medium)
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(isOn ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityValue(isOn ? L("Activado") : L("Desactivado"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
