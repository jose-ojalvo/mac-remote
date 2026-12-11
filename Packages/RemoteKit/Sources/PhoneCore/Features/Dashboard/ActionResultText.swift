import Foundation
import RemoteKit

/// How the result of a quick action is described.
public enum ActionResultText {
    /// The header: «Hecho» or what went wrong, from the exit code.
    public static func status(_ result: ActionResult) -> String {
        if result.succeeded { return L("Hecho") }
        switch result.exitCode {
        case -1: return L("No se pudo ejecutar")
        case 124, 137, 143: return L("Tardó demasiado y se detuvo")
        case 126: return L("Sin permiso para ejecutarlo")
        case 127: return L("No se encontró el comando")
        default: return L("Terminó con un error (código \(Int(result.exitCode)))")
        }
    }

    public static func duration(_ duration: TimeInterval) -> String {
        if duration < 1 { return L("En menos de un segundo") }
        if duration < 60 { return String(format: L("En %.1f s"), duration) }
        return L("En \(Int(duration) / 60) min \(Int(duration) % 60) s")
    }

    /// Nothing to show in the formatted view.
    public static func empty(succeeded: Bool) -> String {
        succeeded ? L("La acción no devolvió nada.") : L("La acción no dio más detalles.")
    }

    public static func raw(_ output: String) -> String {
        output.isEmpty ? L("Sin salida.") : output
    }
}
