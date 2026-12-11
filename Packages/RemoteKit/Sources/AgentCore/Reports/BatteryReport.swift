import Foundation
import RemoteKit

/// What IOPowerSources says about the internal battery.
public struct PowerSummary: Equatable, Sendable {
    public var level: Int
    public var isCharging = false
    public var onAC = false
    public var fullyCharged = false
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?

    public init(level: Int) {
        self.level = level
    }
}

/// Combines what IOPowerSources, the battery registry and system_profiler report.
public struct BatteryFacts {
    public var summary: PowerSummary
    /// AppleSmartBattery's registry properties.
    public var registry: [String: Any]
    /// The registry's «BatteryData».
    public var data: [String: Any]
    /// Health and maximum capacity, as shown in System Settings.
    public var profiler: (health: String?, maximum: String?)

    public init(
        summary: PowerSummary, registry: [String: Any] = [:], data: [String: Any] = [:],
        profiler: (health: String?, maximum: String?) = (nil, nil)
    ) {
        self.summary = summary
        self.registry = registry
        self.data = data
        self.profiler = profiler
    }

    public func lines() -> [String] {
        var lines: [String] = []
        lines.append(L("Estado: \(state)"))
        lines.append(summary.fullyCharged ? L("Carga: \(summary.level) % (completa)") : L("Carga: \(summary.level) %"))
        if let time = timeText { lines.append(time) }
        lines += capacityLines()
        if let watts = systemWatts { lines.append(L("Consumo del Mac: \(watts)")) }
        if let battery = batteryFlow { lines.append(battery) }
        if let millivolts = int("Voltage") {
            lines.append(L("Voltaje: \(ReportFormat.decimal(Double(millivolts) / 1000, digits: 2)) V"))
        }
        if let temperature = int("Temperature") ?? int("Temperature", in: data) ?? int("VirtualTemperature", in: data) {
            lines.append(L("Temperatura: \(ReportFormat.decimal(Double(temperature) / 100, digits: 1)) °C"))
        }
        if let adapter = registry["AdapterDetails"] as? [String: Any], summary.onAC {
            let watts = (adapter["Watts"] as? NSNumber)?.intValue
            if let watts, watts > 0 { lines.append(L("Cargador: \(watts) W")) }
        }
        return lines
    }

    /// Health, condition, cycles and capacities.
    private func capacityLines() -> [String] {
        let number = ReportFormat.number
        var lines: [String] = []
        if let maximum = profiler.maximum ?? estimatedMaximum {
            let percentage = maximum.replacingOccurrences(of: "\u{a0}", with: " ")
            lines.append(L("Salud: \(percentage) de la capacidad original"))
        }
        if let health = profiler.health { lines.append(L("Condición: \(conditionName(health))")) }
        if let cycles = int("CycleCount") {
            let design = int("DesignCycleCount9C")
            lines.append(design.map { L("Ciclos: \(number(cycles)) de \(number($0)) previstos") } ?? L("Ciclos: \(number(cycles))"))
        }
        if let full = int("NominalChargeCapacity", in: data) ?? int("AppleRawMaxCapacity"),
           let design = int("DesignCapacity", in: data) ?? int("DesignCapacity") {
            lines.append(L("Capacidad: \(number(full)) mAh de \(number(design)) mAh"))
        }
        if let remaining = int("AppleRawCurrentCapacity") ?? int("RemainingCapacity", in: data) {
            lines.append(L("Carga actual: \(number(remaining)) mAh"))
        }
        return lines
    }

    private var state: String {
        if summary.isCharging { return L("Cargando") }
        if summary.onAC { return summary.fullyCharged ? L("Enchufado, cargada") : L("Enchufado, sin cargar") }
        return L("Con batería")
    }

    private var timeText: String? {
        if summary.isCharging, let minutes = summary.minutesToFull { return L("Hasta cargarse: \(duration(minutes))") }
        if !summary.onAC, let minutes = summary.minutesToEmpty { return L("Tiempo restante: \(duration(minutes))") }
        return nil
    }

    /// If system_profiler doesn't respond: actual capacity versus design capacity.
    private var estimatedMaximum: String? {
        guard let full = int("NominalChargeCapacity", in: data), let design = int("DesignCapacity", in: data), design > 0 else {
            return nil
        }
        return "\(Int((Double(full) / Double(design) * 100).rounded())) %"
    }

    /// What the whole Mac is drawing right now (from the charger, the battery or both).
    private var systemWatts: String? {
        let telemetry = registry["PowerTelemetryData"] as? [String: Any] ?? [:]
        guard let milliwatts = int("SystemLoad", in: telemetry), milliwatts > 0 else { return nil }
        return watts(Double(milliwatts) / 1000)
    }

    /// What flows into or out of the battery: current in mA and power.
    private var batteryFlow: String? {
        guard let amperage = int("InstantAmperage") ?? int("Amperage"), let millivolts = int("Voltage") else { return nil }
        if amperage == 0 { return L("Corriente: ni entra ni sale") }
        let power = watts(abs(Double(amperage) * Double(millivolts)) / 1_000_000)
        return amperage > 0
            ? L("Corriente: entran \(ReportFormat.number(amperage)) mA (\(power))")
            : L("Corriente: salen \(ReportFormat.number(abs(amperage))) mA (\(power))")
    }

    private func int(_ key: String, in dictionary: [String: Any]? = nil) -> Int? {
        let value = (dictionary ?? registry)[key]
        guard let number = value as? NSNumber else { return nil }
        // Signed values (Amperage) arrive as unsigned 64-bit integers.
        return Int(truncatingIfNeeded: number.int64Value)
    }

    private func watts(_ value: Double) -> String {
        ReportFormat.decimal(value, digits: 1) + " W"
    }

    private func duration(_ minutes: Int) -> String {
        minutes >= 60 ? L("\(minutes / 60) h \(minutes % 60) min") : L("\(minutes) min")
    }

    private func conditionName(_ health: String) -> String {
        switch health.lowercased() {
        case "good", "normal": L("Normal")
        case "fair", "check battery": L("Revisar")
        case "poor", "service battery", "service recommended": L("Se recomienda revisión")
        default: health
        }
    }
}

/// The battery card.
public enum BatteryReport {
    /// `facts` is nil on a Mac without a battery.
    public static func text(_ facts: BatteryFacts?) -> String {
        guard let facts else { return L("Este Mac no tiene batería.") }
        return facts.lines().joined(separator: "\n")
    }
}
