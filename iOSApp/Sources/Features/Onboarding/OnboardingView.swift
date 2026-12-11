import PhoneCore
import RemoteKit
import SwiftUI

/// Before pairing: scan the Mac's QR code or paste its link, then confirm the code on the Mac.
struct OnboardingView: View {
    @Binding var language: AppLanguage
    let store: Store<OnboardingState, OnboardingIntent>

    private var state: OnboardingState { store.state }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer()

                Image(systemName: "macbook.and.iphone")
                    .font(.system(size: 64))
                    .foregroundStyle(.tint)

                VStack(spacing: 10) {
                    Text("Conecta tu Mac")
                        .font(.largeTitle.weight(.bold))
                    Text("En el Mac, abre Mac Remote en la barra de menús y elige «Emparejar iPhone». Después escanea el código.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)

                if state.isPairing, let code = state.code {
                    VStack(spacing: 8) {
                        Text("Confírmalo en el Mac")
                            .font(.headline)
                        Text(code)
                            .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                            .accessibilityIdentifier("pairing.code")
                        Text("Pulsa «Permitir» en el Mac solo si muestra este mismo código.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal)
                } else if state.isPairing {
                    ProgressView("Emparejando…")
                } else if let error = state.visibleError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("pairing.error")
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                Spacer()

                VStack(spacing: 12) {
                    Button {
                        store.send(.showScanner(true))
                    } label: {
                        Label("Escanear código QR", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .prominentButtonStyle()
                    .controlSize(.large)
                    .disabled(!QRScanner.isAvailable || state.isPairing)

                    Button("Pegar enlace de emparejamiento") { store.send(.showPaste(true)) }
                        .disabled(state.isPairing)
                        .accessibilityIdentifier("pairing.paste")

                    if !QRScanner.isAvailable {
                        Text("La cámara no está disponible en este dispositivo.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { LanguageMenu(language: $language) }
            }
            .sheet(isPresented: Binding(get: { state.showingScanner }, set: { store.send(.showScanner($0)) })) {
                QRScanner { code in store.send(.scanned(code)) }
                    .ignoresSafeArea()
            }
            .alert("Enlace de emparejamiento", isPresented: Binding(get: { state.showingPaste }, set: { store.send(.showPaste($0)) })) {
                TextField("macremote://pair?d=…", text: Binding(get: { state.pastedLink }, set: { store.send(.editPastedLink($0)) }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button("Emparejar") { store.send(.submitPastedLink) }
                Button("Cancelar", role: .cancel) { store.send(.cancelPaste) }
            } message: {
                Text("En el Mac pulsa «Copiar enlace» en la ventana del código QR.")
            }
        }
    }
}
