import Foundation
import RemoteKit

/// The same figures as Activity Monitor.
public struct Memory: Equatable, Sendable {
    public var total: UInt64
    public var app: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    public var cached: UInt64
    public var free: UInt64
    public var used: UInt64 { app + wired + compressed }

    public init(total: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, free: UInt64) {
        self.total = total
        self.app = app
        self.wired = wired
        self.compressed = compressed
        self.cached = cached
        self.free = free
    }
}

public struct SwapUsage: Equatable, Sendable {
    public var used: UInt64
    public var total: UInt64

    public init(used: UInt64, total: UInt64) {
        self.used = used
        self.total = total
    }
}

/// What the agent measures about memory. `memory` is nil if it couldn't be read.
public struct MemoryFacts: Equatable, Sendable {
    public var memory: Memory?
    /// kern.memorystatus_vm_pressure_level.
    public var pressure: Int?
    public var swap: SwapUsage?

    public init(memory: Memory?, pressure: Int? = nil, swap: SwapUsage? = nil) {
        self.memory = memory
        self.pressure = pressure
        self.swap = swap
    }
}

/// The memory card.
public enum MemoryReport {
    public static func text(_ facts: MemoryFacts) -> String {
        guard let memory = facts.memory else { return L("No se pudo leer la memoria del Mac.") }
        let size = ReportFormat.size
        var lines: [String] = []
        if let pressure = facts.pressure {
            lines.append(L("Presión de memoria: \(pressureName(pressure))"))
        }
        lines.append(L("Usada: \(size(memory.used)) de \(size(memory.total))"))
        lines.append(L("Ocupación: \(ReportFormat.percent(Double(memory.used) / Double(max(memory.total, 1))))"))
        lines.append(L("Memoria de apps: \(size(memory.app))"))
        lines.append(L("Memoria fija: \(size(memory.wired))"))
        lines.append(L("Comprimida: \(size(memory.compressed))"))
        lines.append(L("Archivos en caché: \(size(memory.cached))"))
        lines.append(L("Libre: \(size(memory.free))"))
        if let swap = facts.swap, swap.total > 0 {
            lines.append(L("Swap usado: \(size(swap.used)) de \(size(swap.total))"))
        } else {
            lines.append(L("Swap usado: Nada"))
        }
        return lines.joined(separator: "\n")
    }

    /// 1 normal, 2 warning (yellow in Activity Monitor), 4 critical (red).
    public static func pressureName(_ level: Int) -> String {
        switch level {
        case 1: L("Normal")
        case 2: L("Alta")
        case 4: L("Crítica")
        default: L("Desconocida")
        }
    }
}
