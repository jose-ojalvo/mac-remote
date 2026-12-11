import PhoneCore
import RemoteKit
import SwiftUI

/// The result of a quick action: formatted (or the raw text), with how it went and how long it took.
struct ActionResultView: View {
    let result: ActionResult
    let title: String?
    @Environment(\.dismiss) private var dismiss
    @State private var showRaw = false
    @State private var copied = false

    private var output: ActionOutput { ActionOutput(result.output) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if showRaw {
                        RawOutput(text: result.output)
                    } else {
                        FormattedOutput(output: output, succeeded: result.succeeded)
                    }
                    if result.truncated {
                        Label("La salida era muy larga: se muestran los primeros 16 KB.", systemImage: "scissors")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title ?? L("Resultado"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button(showRaw ? L("Ver formateado") : L("Ver texto original"),
                               systemImage: showRaw ? "list.bullet.rectangle" : "terminal") {
                            withAnimation { showRaw.toggle() }
                        }
                        .disabled(result.output.isEmpty)
                        Button("Copiar salida", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = result.output
                            copied = true
                        }
                        .disabled(result.output.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Opciones del resultado")
                    .accessibilityIdentifier("result.menu")
                }
            }
            .sensoryFeedback(result.succeeded ? .success : .error, trigger: true)
            .sensoryFeedback(.success, trigger: copied)
        }
        .presentationDetents([.medium, .large])
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundStyle(result.succeeded ? .green : .orange)
                .symbolEffect(.bounce, value: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ActionResultText.status(result))
                    .font(.headline)
                    .accessibilityIdentifier("result.status")
                Text(ActionResultText.duration(result.duration))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}
