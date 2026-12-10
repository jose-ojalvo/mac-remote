import CoreImage.CIFilterBuiltins
import SwiftUI

struct PairingView: View {
    @Bindable var store: AgentStore
    @State private var copied = false

    var body: some View {
        VStack(spacing: 18) {
            switch store.pairing {
            case .idle:
                ProgressView().onAppear { store.startPairing() }

            case .waiting(let invite, let link):
                Text("Escanea este código con Mac Remote en tu iPhone")
                    .font(.headline)
                    .multilineTextAlignment(.center)

                if let image = QRCode.image(for: link.absoluteString) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 240, height: 240)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                }

                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(invite.expires.timeIntervalSince(context.date)))
                    Text(remaining > 0
                         ? "Caduca en \(remaining / 60):\(String(format: "%02d", remaining % 60))"
                         : "Caducado")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(remaining > 30 ? Color.secondary : Color.orange)
                }

                HStack {
                    Button(copied ? "Enlace copiado" : "Copiar enlace") {
                        // Solo en este Mac (sin Portapapeles universal) y marcado como dato sensible
                        // para que los gestores de historial del portapapeles no lo guarden.
                        let pasteboard = NSPasteboard.general
                        pasteboard.prepareForNewContents(with: .currentHostOnly)
                        pasteboard.setString(link.absoluteString, forType: .string)
                        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                        copied = true
                    }
                    Button("Generar otro") {
                        copied = false
                        store.startPairing()
                    }
                }

                Text("Servidor: \(invite.server.absoluteString)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .confirming(_, let request):
                Image(systemName: "iphone.badge.exclamationmark")
                    .font(.system(size: 44))
                    .foregroundStyle(.orange)
                Text("¿Permitir que «\(request.name)» controle este Mac?")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(request.code)
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .accessibilityLabel("Código \(request.code)")
                Text("Acepta solo si tu iPhone muestra este mismo código. Si no coincide, alguien más tiene el enlace: recházalo.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Rechazar", role: .destructive) { store.answerPairing(allow: false) }
                        .keyboardShortcut(.cancelAction)
                    Button("Permitir") { store.answerPairing(allow: true) }
                        .keyboardShortcut(.defaultAction)
                }

            case .paired(let name):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.green)
                Text("\(name) ya puede acceder a este Mac")
                    .font(.headline)
                Button("Emparejar otro iPhone") { store.startPairing() }

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.orange)
                Text(message)
                Button("Volver a intentarlo") { store.startPairing() }
            }
        }
        .padding(28)
        .frame(width: 360)
        .onDisappear {
            switch store.pairing {
            case .waiting, .confirming: store.cancelPairing()
            default: break
            }
        }
    }
}

enum QRCode {
    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
