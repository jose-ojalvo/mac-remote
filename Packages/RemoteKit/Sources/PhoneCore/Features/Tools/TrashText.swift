import Foundation
import RemoteKit

/// The texts around a volume's trash.
public enum TrashText {
    /// File sizes (decimal units, as Finder shows them).
    public static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// «Macintosh HD (arranque)» → «Macintosh HD» (strips the "(startup)" suffix). The Mac sends
    /// the suffix in the phone's language, so it's looked up with the same key.
    public static func volumeName(_ title: String) -> String {
        let suffix = L(" (arranque)")
        return title.hasSuffix(suffix) ? String(title.dropLast(suffix.count)) : title
    }

    public static func confirmationTitle(_ trash: Trash) -> String {
        L("¿Vaciar la papelera de \(volumeName(trash.title))?")
    }

    public static func button(_ trash: Trash) -> String {
        trash.bytes == 0 ? L("La papelera está vacía") : L("Vaciar la papelera · \(size(trash.bytes))")
    }

    public static func accessibilityLabel(_ trash: Trash) -> String {
        trash.bytes == 0
            ? L("La papelera de \(volumeName(trash.title)) está vacía")
            : L("Vaciar la papelera de \(volumeName(trash.title)), libera \(size(trash.bytes))")
    }

    /// What was freed and, if something couldn't be deleted, how many items.
    public static func emptied(_ done: TrashEmptied) -> String {
        let freed = L("Liberados \(size(done.freed))")
        guard done.remainingItems > 0 else { return freed }
        let remaining = done.remainingItems == 1
            ? L("\(done.remainingItems) elemento no se pudo borrar (en uso o sin permiso).")
            : L("\(done.remainingItems) elementos no se pudieron borrar (en uso o sin permiso).")
        return freed + ". " + remaining
    }
}
