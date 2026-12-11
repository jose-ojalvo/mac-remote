import PhoneCore
import RemoteKit
import SwiftUI

/// What opens when tapping a card: Disk (one section per volume, each with its
/// trash), CPU (processes), Memory (breakdown and apps) or Battery (health, usage, charger).
struct MacToolSheet: View {
    @State var store: Store<ToolsState, ToolsIntent>
    @Environment(\.dismiss) private var dismiss

    private var state: ToolsState { store.state }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let note = state.kind.note {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    content
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(state.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Actualizar", systemImage: "arrow.clockwise") { store.send(.load) }
                        .disabled(state.loading)
                        .accessibilityIdentifier("tool.refresh")
                }
            }
            .task { await store.perform(.load) }
            .refreshable { await store.perform(.load) }
            .sensoryFeedback(.success, trigger: state.emptied.count)
            .confirmationDialog(
                state.confirming.map(TrashText.confirmationTitle) ?? "",
                isPresented: Binding(
                    get: { state.confirming != nil }, set: { if !$0 { store.send(.askToEmpty(nil)) } }
                ),
                titleVisibility: .visible,
                presenting: state.confirming
            ) { trash in
                Button("Vaciar y liberar \(TrashText.size(trash.bytes))", role: .destructive) { store.send(.empty(trash)) }
            } message: { trash in
                // swiftlint:disable:next line_length
                Text("Liberarás \(TrashText.size(trash.bytes)) en \(TrashText.volumeName(trash.title)). Lo que hay en esa papelera se borra para siempre.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var content: some View {
        if !state.results.isEmpty {
            ForEach(state.kind.parts, id: \.tool) { part in
                if let result = state.results[part.tool] {
                    if let heading = part.heading {
                        Text(heading)
                            .font(.headline)
                            .padding(.top, 8)
                    }
                    let output = ActionOutput(result.output)
                    if state.kind == .disk, case .sections(let volumes) = output {
                        volumesView(volumes)
                    } else {
                        FormattedOutput(output: output, succeeded: result.succeeded)
                            .opacity(state.loading ? 0.5 : 1)
                    }
                }
            }
        } else if let problem = state.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .card()
                .accessibilityIdentifier("tool.problem")
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        }
    }

    /// Each volume with its data and, below it, its trash.
    private func volumesView(_ volumes: [ActionOutput.Section]) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(Array(volumes.enumerated()), id: \.offset) { _, volume in
                VStack(alignment: .leading, spacing: 8) {
                    Label(volume.title, systemImage: "internaldrive")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    KeyValueList(pairs: volume.pairs)
                        .opacity(state.loading ? 0.5 : 1)
                        .accessibilityIdentifier("result.output")
                    if let trash = state.trashes[volume.title] {
                        TrashRow(trash: trash, store: store)
                    }
                }
            }
        }
    }
}

/// A volume's trash: the button to empty it, then what was freed (or why not).
private struct TrashRow: View {
    let trash: Trash
    let store: Store<ToolsState, ToolsIntent>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(role: .destructive) {
                store.send(.askToEmpty(trash))
            } label: {
                HStack {
                    if store.state.emptying == trash.title {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: trash.bytes == 0 ? "trash.slash" : "trash")
                    }
                    Text(TrashText.button(trash))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .secondaryButtonStyle()
            .disabled(trash.bytes == 0 || store.state.emptying != nil)
            .accessibilityIdentifier("tool.emptyTrash")
            .accessibilityLabel(TrashText.accessibilityLabel(trash))

            if let done = store.state.emptied[trash.title] {
                Label(
                    TrashText.emptied(done),
                    systemImage: done.remainingItems > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(done.remainingItems > 0 ? .orange : .green)
                .accessibilityIdentifier("tool.trashDone")
            }
            if let message = store.state.trashProblems[trash.title] {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        }
    }
}
