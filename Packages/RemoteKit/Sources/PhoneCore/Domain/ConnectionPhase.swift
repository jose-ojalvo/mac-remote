import Foundation
import RemoteKit

/// Where the connection with the paired Mac stands.
public enum ConnectionPhase: Equatable, Sendable {
    case idle
    case reachingServer
    case macOffline
    case connecting
    case connected
    case failed(String)

    public var label: String {
        switch self {
        case .idle: L("Sin conectar")
        case .reachingServer: L("Buscando el servidor…")
        case .macOffline: L("Mac no disponible")
        case .connecting: L("Conectando…")
        case .connected: L("Conectado")
        case .failed(let message): message
        }
    }

    /// Still on its way (a spinner instead of a coloured dot).
    public var isInProgress: Bool { self == .connecting || self == .reachingServer }
}
