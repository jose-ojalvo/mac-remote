import SwiftUI
import VisionKit

struct OnboardingView: View {
    @Bindable var model: AppModel
    @State private var showScanner = false
    @State private var showPaste = false
    @State private var pastedLink = ""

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

                if model.isPairing, let code = model.pairingCode {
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
                } else if model.isPairing {
                    ProgressView("Emparejando…")
                } else if let error = model.pairingError ?? model.identityError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("pairing.error")
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                Spacer()

                VStack(spacing: 12) {
                    Button {
                        showScanner = true
                    } label: {
                        Label("Escanear código QR", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .prominentButtonStyle()
                    .controlSize(.large)
                    .disabled(!QRScanner.isAvailable || model.isPairing)

                    Button("Pegar enlace de emparejamiento") { showPaste = true }
                        .disabled(model.isPairing)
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
                ToolbarItem(placement: .topBarTrailing) { LanguageMenu(language: $model.language) }
            }
            .sheet(isPresented: $showScanner) {
                QRScanner { code in
                    showScanner = false
                    Task { await model.pair(withLink: code) }
                }
                .ignoresSafeArea()
            }
            .alert("Enlace de emparejamiento", isPresented: $showPaste) {
                TextField("macremote://pair?d=…", text: $pastedLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    
                Button("Emparejar") {
                    let link = pastedLink
                    pastedLink = ""
                    Task { await model.pair(withLink: link) }
                }
                Button("Cancelar", role: .cancel) { pastedLink = "" }
            } message: {
                Text("En el Mac pulsa «Copiar enlace» en la ventana del código QR.")
            }
        }
    }
}

/// QR scanner using VisionKit.
struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    @MainActor static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var delivered = false

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard !delivered, case .barcode(let barcode) = item,
                      let value = barcode.payloadStringValue, value.hasPrefix("macremote://") else { continue }
                delivered = true
                dataScanner.stopScanning()
                onCode(value)
            }
        }
    }
}
