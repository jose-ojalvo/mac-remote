import PhoneCore
import RemoteKit
import SwiftUI

struct SectionTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).font(.title3.weight(.semibold))
    }
}

/// The actions the user added on the Mac.
struct QuickActionsSection: View {
    let store: Store<DashboardState, DashboardIntent>

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Acciones rápidas")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(store.state.actions) { action in
                    Button {
                        store.send(.actionTapped(action))
                    } label: {
                        ActionTile(action: action, isRunning: store.state.runningAction == action.id)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.state.runningAction != nil)
                    .confirmation(for: "action.\(action.id)", in: store)
                    .accessibilityIdentifier("action.\(action.id)")
                }
            }
        }
    }
}

/// Keep awake, closed-lid mode, lock, display off and restart.
struct SystemSection: View {
    let store: Store<DashboardState, DashboardIntent>

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                Toggle(isOn: Binding(
                    get: { store.state.status?.keepAwake ?? false },
                    set: { store.send(.setKeepAwake($0)) }
                )) {
                    Label("Mantener despierto", systemImage: "cup.and.saucer")
                }
                .padding(.vertical, 12)
                .accessibilityIdentifier("keepAwake")

                Divider()
                lidClosedRow
                Divider()
                SystemRow(title: "Bloquear pantalla", symbol: "lock") { store.send(.lockScreen) }
                    .accessibilityIdentifier("system.lock")
                Divider()
                SystemRow(title: "Apagar la pantalla", symbol: "display") { store.send(.sleepDisplay) }
                    .accessibilityIdentifier("system.sleepDisplay")
                Divider()
                SystemRow(title: "Reiniciar", symbol: "arrow.clockwise", role: .destructive) { store.send(.restartTapped) }
                    .confirmation(for: "system.restart", in: store)
                    .accessibilityIdentifier("system.restart")
            }
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder
    private var lidClosedRow: some View {
        switch store.state.status?.lidClosed {
        case .on?, .off?:
            Toggle(isOn: Binding(
                get: { store.state.status?.lidClosed == .on },
                set: { store.send(.setLidClosedMode($0)) }
            )) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tapa cerrada")
                        Text("Experimental").font(.caption).foregroundStyle(.orange)
                    }
                } icon: {
                    Image(systemName: "laptopcomputer")
                }
            }
            .padding(.vertical, 12)
            .confirmation(for: "lidClosed", in: store)
            .accessibilityIdentifier("lidClosed")
        default:
            VStack(alignment: .leading, spacing: 2) {
                Label("Tapa cerrada (experimental)", systemImage: "laptopcomputer")
                Text("Con la tapa cerrada el Mac se duerme. Para evitarlo, activa el modo en el Mac: Ajustes de Mac Remote → Experimental.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lidClosed.unavailable")
        }
    }
}

private struct ActionTile: View {
    let action: QuickAction
    let isRunning: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if isRunning {
                    ProgressView()
                } else {
                    Image(systemName: action.symbol)
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 28, height: 28)
            Text(action.title)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct SystemRow: View {
    let title: LocalizedStringKey
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
    }
}

extension View {
    /// Confirmation dialog anchored to this control: it appears next to what was tapped,
    /// not at the top of the screen.
    func confirmation(for source: String, in store: Store<DashboardState, DashboardIntent>) -> some View {
        let pending = store.state.confirmation
        return confirmationDialog(
            pending?.source == source ? pending?.title ?? "" : "",
            isPresented: Binding(
                get: { store.state.confirmation?.source == source },
                set: { if !$0 { store.send(.dismissConfirmation) } }
            ),
            titleVisibility: .visible,
            presenting: pending
        ) { confirmation in
            Button(confirmation.buttonTitle, role: .destructive) { store.send(.confirmed(confirmation)) }
        } message: { confirmation in
            Text(confirmation.message)
        }
    }
}
