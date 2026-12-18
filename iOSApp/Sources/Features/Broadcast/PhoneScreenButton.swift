import ReplayKit
import SwiftUI

/// «Mostrar la pantalla del iPhone en el Mac»: opens iOS's broadcast sheet with Mac Remote's
/// extension already chosen. The broadcast keeps going in any app until it's stopped from the
/// status bar, from Control Center or from the Mac's menu.
struct PhoneScreenButton: View {
    @State private var picker = BroadcastPicker()

    var body: some View {
        Button {
            picker.open()
        } label: {
            Label("Mostrar el iPhone en el Mac", systemImage: "iphone.and.arrow.forward")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .secondaryButtonStyle()
        .background(BroadcastPickerHost(picker: picker).frame(width: 1, height: 1).opacity(0.01))
        .accessibilityHint("Abre el menú de iOS para emitir la pantalla del iPhone a tu Mac")
        .accessibilityIdentifier("broadcast.open")
    }
}

/// iOS only starts a broadcast from its own picker view: this keeps one and presses it.
@MainActor
final class BroadcastPicker {
    static let extensionID = "com.joseojalvo.macremote.ios.broadcast"

    let view: RPSystemBroadcastPickerView = {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.preferredExtension = BroadcastPicker.extensionID
        view.showsMicrophoneButton = false
        return view
    }()

    func open() {
        view.subviews.compactMap { $0 as? UIButton }.first?.sendActions(for: .touchUpInside)
    }
}

private struct BroadcastPickerHost: UIViewRepresentable {
    let picker: BroadcastPicker

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView { picker.view }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
