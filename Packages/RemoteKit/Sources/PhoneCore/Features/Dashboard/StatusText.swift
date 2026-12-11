import Foundation
import RemoteKit

/// The texts and levels of the dashboard's status cards, from the Mac's status.
public enum StatusText {
    public static func batterySymbol(_ battery: MacStatus.Battery) -> String {
        if battery.isCharging { return "battery.100percent.bolt" }
        switch battery.level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    public static func batteryValue(_ battery: MacStatus.Battery) -> String {
        "\(battery.level) %"
    }

    public static func batteryDetail(_ battery: MacStatus.Battery) -> String {
        if battery.isCharging { return L("Cargando") }
        if battery.onACPower { return L("Enchufado") }
        if let minutes = battery.minutesRemaining { return L("Quedan \(minutes / 60) h \(minutes % 60) min") }
        return L("Con batería")
    }

    /// Low battery and not plugged in: the card turns red.
    public static func batteryIsLow(_ battery: MacStatus.Battery) -> Bool {
        battery.level <= 20 && !battery.onACPower
    }

    public static func cpuValue(_ usage: Double) -> String {
        "\(Int((usage * 100).rounded())) %"
    }

    public static var cpuDetail: String { L("En uso") }

    public static func cpuIsBusy(_ usage: Double) -> Bool { usage > 0.85 }

    public static func memoryValue(_ status: MacStatus) -> String { bytes(status.memoryUsed) }

    public static func memoryDetail(_ status: MacStatus) -> String { L("de \(bytes(status.memoryTotal))") }

    public static func memoryFraction(_ status: MacStatus) -> Double {
        Double(status.memoryUsed) / Double(max(status.memoryTotal, 1))
    }

    public static func diskValue(_ status: MacStatus) -> String { bytes(status.diskFree) }

    public static func diskDetail(_ status: MacStatus) -> String { L("libres de \(bytes(status.diskTotal))") }

    /// How full the disk is (the bar).
    public static func diskFraction(_ status: MacStatus) -> Double {
        1 - freeDiskFraction(status)
    }

    /// Less than 10 % free: the card turns red.
    public static func diskIsAlmostFull(_ status: MacStatus) -> Bool {
        freeDiskFraction(status) < 0.1
    }

    public static func uptime(_ seconds: TimeInterval) -> String {
        let days = Int(seconds) / 86_400
        let hours = Int(seconds) % 86_400 / 3_600
        return days > 0 ? L("Encendido hace \(days) d \(hours) h") : L("Encendido hace \(hours) h \(Int(seconds) % 3_600 / 60) min")
    }

    /// Memory sizes (binary units, as Activity Monitor shows them).
    public static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    private static func freeDiskFraction(_ status: MacStatus) -> Double {
        Double(status.diskFree) / Double(max(status.diskTotal, 1))
    }
}
