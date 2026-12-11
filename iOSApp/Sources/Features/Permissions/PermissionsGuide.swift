import PhoneCore
import RemoteKit
import SwiftUI

/// Guide for granting the Mac the permissions to see the screen and use mouse and keyboard.
/// Items tick themselves off as they're granted in front of the Mac.
struct PermissionsGuide: View {
    @State var store: Store<PermissionsState, PermissionsIntent>
    /// Everything granted: go back to the screen.
    let onReady: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var state: PermissionsState { store.state }
    private var allGranted: Bool { state.allGranted }
    private var showManual: Binding<Bool> {
        Binding(get: { state.showManual }, set: { store.send(.setShowManual($0)) })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: allGranted ? "checkmark.seal.fill" : "desktopcomputer.and.arrow.down")
                            .font(.system(size: 40))
                            .foregroundStyle(allGranted ? .green : .accentColor)
                            .symbolEffect(.bounce, value: allGranted)
                        Text(state.title)
                            .font(.title2.bold())
                            .accessibilityIdentifier("permissions.title")
                        Text(state.subtitle)
                            .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 0) {
                        PermissionStep(
                            number: 1, title: "Ver la pantalla", subtitle: "Grabación de pantalla",
                            granted: state.permissions?.screenRecording
                        )
                        Divider().padding(.leading, 52)
                        PermissionStep(
                            number: 2, title: "Usar ratón y teclado", subtitle: "Accesibilidad",
                            granted: state.permissions?.accessibility
                        )
                    }
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

                    if allGranted {
                        Button {
                            dismiss()
                            onReady()
                        } label: {
                            Label("Ver la pantalla", systemImage: "display")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .prominentButtonStyle()
                        .accessibilityIdentifier("permissions.done")
                    } else {
                        Button {
                            store.send(.openAssistant)
                        } label: {
                            Label(state.assistantButton, systemImage: state.assistantOpened ? "checkmark" : "macbook")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .prominentButtonStyle()
                        .accessibilityIdentifier("permissions.openAssistant")
                        .sensoryFeedback(.success, trigger: state.assistantOpened)

                        Text(state.assistantHint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        DisclosureGroup("Hacerlo a mano", isExpanded: showManual) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("1. En el Mac: Ajustes del Sistema → Privacidad y seguridad.")
                                // swiftlint:disable:next line_length
                                Text("2. En «Grabación de pantalla» y en «Accesibilidad», activa Mac Remote. Si no aparece, pulsa + y elígelo en Aplicaciones.")
                                Text("3. Si ya estaba activado y no funciona (pasa al reinstalar), quítalo con − y vuelve a añadirlo.")
                                Text("4. Tras Grabación de pantalla, macOS pide salir y volver a abrir Mac Remote: acepta.")
                            }
                            .font(.callout)
                            .padding(.top, 6)
                        }
                        .accessibilityIdentifier("permissions.manual")
                    }

                    if let error = state.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Permisos del Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
            }
            .sensoryFeedback(.success, trigger: allGranted)
            .animation(.default, value: state.permissions)
        }
        .task { await store.perform(.watch) }
    }
}

private struct PermissionStep: View {
    let number: Int
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    /// nil while it isn't known yet.
    let granted: Bool? // swiftlint:disable:this discouraged_optional_boolean

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(granted == true ? Color.green : Color.accentColor.opacity(0.15))
                if granted == true {
                    Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.subheadline.bold()).foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch granted {
            case true?: Text("Listo").font(.callout.weight(.medium)).foregroundStyle(.green)
            case false?: Text("Falta").font(.callout.weight(.medium)).foregroundStyle(.orange)
            case nil: ProgressView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("permissions.step\(number)")
    }
}
