import SwiftUI

struct LockedView: View {
    let unlock: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("Mac Remote está bloqueado")
                .font(.title3.weight(.semibold))
            Button("Desbloquear", action: unlock)
                .prominentButtonStyle()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}
