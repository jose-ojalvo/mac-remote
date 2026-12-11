import PhoneCore
import RemoteKit
import SwiftUI

struct ConnectionBanner: View {
    let phase: ConnectionPhase
    let status: MacStatus?

    var body: some View {
        HStack(spacing: 10) {
            if phase.isInProgress {
                ProgressView().controlSize(.small)
            } else {
                Circle().fill(color).frame(width: 9, height: 9)
            }
            Text(phase.label).font(.subheadline.weight(.medium))
                .accessibilityIdentifier("connection.phase")
            Spacer()
            if phase == .connected, let status {
                Text(status.model).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }

    private var color: Color {
        switch phase {
        case .connected: .green
        case .macOffline, .failed: .red
        default: .orange
        }
    }
}

/// The four status cards; each opens its detail while connected.
struct StatusGrid: View {
    let status: MacStatus
    /// Opens a card's detail (nil when offline: then they can't be tapped).
    let open: ((ToolSheet) -> Void)?

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            if let battery = status.battery {
                tappable(.battery, id: "status.battery") {
                    MetricCard(
                        title: "Batería", symbol: StatusText.batterySymbol(battery),
                        value: StatusText.batteryValue(battery), detail: StatusText.batteryDetail(battery),
                        fraction: Double(battery.level) / 100, tint: StatusText.batteryIsLow(battery) ? .red : .green,
                        opensDetail: open != nil
                    )
                }
            }
            tappable(.processes, id: "status.cpu") {
                MetricCard(
                    title: "CPU", symbol: "cpu", value: StatusText.cpuValue(status.cpuUsage),
                    detail: StatusText.cpuDetail, fraction: status.cpuUsage,
                    tint: StatusText.cpuIsBusy(status.cpuUsage) ? .orange : .blue,
                    opensDetail: open != nil
                )
            }
            tappable(.memory, id: "status.memory") {
                MetricCard(
                    title: "Memoria", symbol: "memorychip", value: StatusText.memoryValue(status),
                    detail: StatusText.memoryDetail(status), fraction: StatusText.memoryFraction(status), tint: .purple,
                    opensDetail: open != nil
                )
            }
            tappable(.disk, id: "status.disk") {
                MetricCard(
                    title: "Disco", symbol: "internaldrive", value: StatusText.diskValue(status),
                    detail: StatusText.diskDetail(status), fraction: StatusText.diskFraction(status),
                    tint: StatusText.diskIsAlmostFull(status) ? .red : .teal,
                    opensDetail: open != nil
                )
            }
        }

        HStack {
            Label(StatusText.uptime(status.uptime), systemImage: "clock")
            Spacer()
            if let address = status.localAddresses.first {
                Label(address, systemImage: "network")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func tappable(_ sheet: ToolSheet, id: String, @ViewBuilder card: () -> some View) -> some View {
        if let open {
            Button { open(sheet) } label: { card() }
                .buttonStyle(.plain)
                .accessibilityIdentifier(id)
        } else {
            card()
        }
    }
}

private struct MetricCard: View {
    let title: LocalizedStringKey
    let symbol: String
    let value: String
    let detail: String
    let fraction: Double
    let tint: Color
    var opensDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if opensDetail {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(tint)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}
