import Foundation
import RemoteKit

/// Cumulative processor ticks (host_statistics): usage is the difference between two readings.
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt64
    public var system: UInt64
    public var total: UInt64

    public init(user: UInt64, system: UInt64, total: UInt64) {
        self.user = user
        self.system = system
        self.total = total
    }
}

/// Average and hottest processor sensor, in °C.
public struct ChipTemperature: Equatable, Sendable {
    public var average: Double
    public var maximum: Double

    public init(average: Double, maximum: Double) {
        self.average = average
        self.maximum = maximum
    }
}

/// What the agent measures about the processor.
public struct CPUFacts: Sendable {
    public var brand: String?
    /// Two readings half a second apart.
    public var ticks: (first: CPUTicks, second: CPUTicks)?
    /// Load average over 1, 5 and 15 minutes (nil if it couldn't be read).
    public var loadAverages: [Double]?
    public var cores: Int
    public var performanceCores: Int?
    public var efficiencyCores: Int?
    public var temperature: ChipTemperature?
    public var thermalState: ProcessInfo.ThermalState = .nominal
    public var processes = 0

    public init(cores: Int) {
        self.cores = cores
    }
}

/// The CPU card: «Key: value» lines (values ending in % get a bar on the iPhone).
public enum CPUReport {
    public static func text(_ facts: CPUFacts) -> String {
        var lines: [String] = []
        if let brand = facts.brand { lines.append(L("Procesador: \(brand)")) }
        lines += usageLines(facts.ticks)
        if let loads = facts.loadAverages, loads.count == 3 {
            let text = loads.map { ReportFormat.decimal($0, digits: 2) }
            lines.append(L("Carga media (1, 5, 15 min): \(text[0]) · \(text[1]) · \(text[2])"))
        }
        let cores = facts.cores
        if let performance = facts.performanceCores, let efficiency = facts.efficiencyCores {
            lines.append(L("Núcleos: \(cores) (\(performance) de rendimiento y \(efficiency) de eficiencia)"))
        } else {
            lines.append(L("Núcleos: \(cores)"))
        }
        if let temperature = facts.temperature {
            let average = ReportFormat.temperature(temperature.average), maximum = ReportFormat.temperature(temperature.maximum)
            lines.append(L("Temperatura: \(average) (máx. \(maximum))"))
        }
        lines.append(L("Estado térmico: \(thermalName(facts.thermalState))"))
        lines.append(L("Procesos: \(ReportFormat.number(facts.processes))"))
        return lines.joined(separator: "\n")
    }

    private static func usageLines(_ ticks: (first: CPUTicks, second: CPUTicks)?) -> [String] {
        guard let (first, second) = ticks else { return [] }
        let total = Double(second.total &- first.total)
        guard total > 0 else { return [] }
        let user = Double(second.user &- first.user) / total
        let system = Double(second.system &- first.system) / total
        return [
            L("Uso: \(ReportFormat.percent(user + system))"),
            L("De apps: \(ReportFormat.spaced(ReportFormat.percent(user)))"),
            L("Del sistema: \(ReportFormat.spaced(ReportFormat.percent(system)))"),
            L("Sin usar: \(ReportFormat.spaced(ReportFormat.percent(max(0, 1 - user - system))))")
        ]
    }

    public static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: L("Normal")
        case .fair: L("Templado")
        case .serious: L("Caliente (va más lento)")
        case .critical: L("Crítico")
        @unknown default: L("Desconocido")
        }
    }
}
