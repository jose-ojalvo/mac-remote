import PhoneCore
import RemoteKit
import SwiftUI

/// The clipboard history, like Windows' ⊞V: tap a text to paste it on the Mac. Pinned texts stay
/// until you unpin them; the rest keeps the latest 25.
struct ClipboardHistoryView: View {
    let store: Store<ClipboardState, ClipboardIntent>
    /// The Mac accepts input (Accessibility granted): otherwise texts can only be copied to the iPhone.
    let canPaste: Bool
    @State private var confirmingClear = false

    private var history: ClipboardHistory { store.state.history }

    var body: some View {
        NavigationStack {
            List {
                if let problem = store.state.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("clipboard.problem")
                }
                if !history.pinned.isEmpty {
                    Section("Fijados") { rows(history.pinned) }
                }
                if !history.recent.isEmpty {
                    Section("Recientes") { rows(history.recent) }
                }
            }
            .overlay {
                if history.isEmpty {
                    ContentUnavailableView(
                        "El historial está vacío",
                        systemImage: "list.clipboard",
                        description: Text("Aquí aparecerá lo que copies en el Mac y lo que pegues desde el iPhone.")
                    )
                }
            }
            .navigationTitle("Historial del portapapeles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { store.send(.show(false)) }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Borrar", role: .destructive) { confirmingClear = true }
                        .disabled(history.recent.isEmpty)
                        .accessibilityIdentifier("clipboard.clear")
                }
            }
            .confirmationDialog("¿Borrar el historial?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Borrar", role: .destructive) { store.send(.clear) }
            } message: {
                Text("Los textos fijados se mantienen.")
            }
        }
    }

    private func rows(_ items: [ClipboardItem]) -> some View {
        ForEach(items) { item in
            ClipboardRow(item: item)
                .contentShape(Rectangle())
                .onTapGesture {
                    store.send(canPaste ? .pasteOnMac(item.id) : .copyToPhone(item.id))
                }
                .contextMenu { menu(for: item) }
                .swipeActions(edge: .leading) {
                    Button {
                        store.send(.togglePin(item.id))
                    } label: {
                        Label(item.pinned ? L("No fijar") : L("Fijar"), systemImage: item.pinned ? "pin.slash" : "pin")
                    }
                    .tint(.orange)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        store.send(.remove(item.id))
                    } label: {
                        Label("Eliminar", systemImage: "trash")
                    }
                }
                .accessibilityIdentifier("clipboard.item")
                .accessibilityHint(canPaste ? L("Lo pega en el Mac") : L("Lo copia en el iPhone"))
        }
    }

    @ViewBuilder
    private func menu(for item: ClipboardItem) -> some View {
        if canPaste {
            Button("Pegar en el Mac", systemImage: "arrow.right.doc.on.clipboard") { store.send(.pasteOnMac(item.id)) }
        }
        Button("Copiar en el iPhone", systemImage: "doc.on.doc") { store.send(.copyToPhone(item.id)) }
        Button(item.pinned ? L("No fijar") : L("Fijar"), systemImage: item.pinned ? "pin.slash" : "pin") {
            store.send(.togglePin(item.id))
        }
        Button("Eliminar", systemImage: "trash", role: .destructive) { store.send(.remove(item.id)) }
    }
}

private struct ClipboardRow: View {
    let item: ClipboardItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.text)
                .lineLimit(3)
                .font(.body)
            HStack(spacing: 4) {
                Image(systemName: item.origin == .mac ? "laptopcomputer" : "iphone")
                Text(item.origin == .mac ? L("Del Mac") : L("Del iPhone"))
                Text(verbatim: "·")
                Text(item.date, format: .relative(presentation: .named))
                if item.pinned {
                    Image(systemName: "pin.fill").foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
