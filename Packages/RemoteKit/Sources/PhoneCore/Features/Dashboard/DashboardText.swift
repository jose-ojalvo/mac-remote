import Foundation
import RemoteKit

public enum DashboardText {
    /// With FileVault, after a restart the Mac stays on the unlock screen: nobody can
    /// get back in remotely until the password is typed in front of it.
    /// `fileVault` is nil when the Mac doesn't know (or it's an older agent).
    public static func restartWarning(fileVault: Bool?) -> String { // swiftlint:disable:this discouraged_optional_boolean
        switch fileVault {
        case true?:
            // swiftlint:disable:next line_length
            L("FileVault está activado: tras reiniciar, el Mac se quedará pidiendo la contraseña y no podrás volver a conectarte hasta que alguien la escriba delante de él. Las apps abiertas se cerrarán.")
        case false?:
            // swiftlint:disable:next line_length
            L("Se cerrarán las apps abiertas. Mac Remote volverá al iniciarse sesión: solo si el Mac tiene activado el inicio de sesión automático; si no, alguien tendrá que hacerlo delante.")
        case nil:
            // swiftlint:disable:next line_length
            L("Se cerrarán las apps abiertas. Puede que no puedas volver a conectarte hasta que alguien inicie sesión delante del Mac (con FileVault, seguro).")
        }
    }
}
