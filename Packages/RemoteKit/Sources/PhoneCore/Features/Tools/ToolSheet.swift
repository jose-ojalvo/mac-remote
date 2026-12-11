import Foundation
import RemoteKit

/// The detail behind each status card.
public enum ToolSheet: String, Identifiable, Sendable {
    case disk
    case processes
    case memory
    case battery
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .disk: L("Disco")
        case .processes: L("CPU")
        case .memory: L("Memoria")
        case .battery: L("Batería")
        }
    }

    /// One section of the sheet: what's requested from the Mac and its title (nil for the first).
    public struct Part: Equatable, Sendable {
        public let tool: MacTool
        public let heading: String?
    }

    public var parts: [Part] {
        switch self {
        case .disk: [Part(tool: .diskDetails, heading: nil)]
        case .processes: [Part(tool: .cpu, heading: nil), Part(tool: .processes, heading: L("Lo que más CPU usa"))]
        case .memory: [Part(tool: .memory, heading: nil), Part(tool: .memoryProcesses, heading: L("Lo que más memoria usa"))]
        case .battery: [Part(tool: .battery, heading: nil)]
        }
    }

    public var note: String? {
        switch self {
        case .processes: L("En la lista de procesos, más de 100 % es que usa varios núcleos.")
        case .memory: L("La presión es lo que de verdad indica si falta memoria: que esté casi llena es normal en macOS.")
        case .disk: L("«Libre» incluye lo que macOS puede liberar solo (cachés, copias de iCloud…).")
        default: nil
        }
    }
}
