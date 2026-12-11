import Foundation
import RemoteKit

/// Las papeleras del Mac, una por volumen: la del disco de arranque está en ~/.Trash y la de
/// cada disco externo en /Volumes/<disco>/.Trashes/<uid>. Se vacían por separado.
enum TrashBin {
    struct Volume {
        var url: URL
        var isBoot: Bool
        /// El mismo título que el bloque del volumen en el detalle del disco.
        var title: String
    }

    /// Los volúmenes visibles, primero el de arranque.
    static func volumes() -> [Volume] {
        let root = URL(fileURLWithPath: "/")
        let others = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsRootFileSystemKey], options: [.skipHiddenVolumes]) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.volumeIsRootFileSystemKey]).volumeIsRootFileSystem) != true && $0.path != "/" }
        return ([root] + others).map { url in
            let isBoot = url == root
            let name = ((try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? url.lastPathComponent)
                .replacingOccurrences(of: "\n", with: " ")
            return Volume(url: url, isBoot: isBoot, title: "\(name)\(isBoot ? " (arranque)" : "")")
        }
    }

    /// Dónde está la papelera de ese volumen. En pruebas, solo hay una y de mentira.
    static func directory(for volume: Volume) -> URL? {
        if TestMode.isActive {
            return volume.isBoot ? AgentPaths.directory.appendingPathComponent("Trash", isDirectory: true) : nil
        }
        return volume.isBoot
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
            : volume.url.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true)
    }

    /// Lo que ocupa. 0 si el disco aún no tiene papelera; nil si macOS no deja leerla.
    static func size(of volume: Volume) -> UInt64? {
        guard let directory = directory(for: volume) else { return nil }
        guard FileManager.default.fileExists(atPath: directory.path) else { return volume.isBoot && !TestMode.isActive ? nil : 0 }
        guard (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) != nil,
              let enumerator = FileManager.default.enumerator(
                  at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [], errorHandler: { _, _ in true }
              ) else { return nil }
        var total: UInt64 = 0
        var files = 0
        for case let url as URL in enumerator {
            total += UInt64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
            files += 1
            if files > 200_000 { break }
        }
        return total
    }

    /// Las papeleras que se pueden leer, con lo que ocupan.
    static func list() -> [Trash] {
        volumes().compactMap { volume in
            size(of: volume).map { Trash(volume: volume.url.path, title: volume.title, bytes: $0) }
        }
    }

    /// Borra para siempre lo que hay en la papelera de ese volumen. Solo acepta volúmenes que
    /// el propio Mac ve montados: la ruta que llega del iPhone no se usa para nada más.
    static func empty(volume path: String) throws -> TrashEmptied {
        guard let volume = volumes().first(where: { $0.url.path == path }), let directory = directory(for: volume) else {
            throw failure("Ese disco ya no está conectado al Mac.")
        }
        guard let before = size(of: volume) else {
            throw failure("macOS no deja a Mac Remote abrir la papelera de \(volume.title). Dale Acceso total al disco en Ajustes del Sistema → Privacidad y seguridad.")
        }
        var failures = 0
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])) ?? []
        for item in items {
            do { try FileManager.default.removeItem(at: item) } catch { failures += 1 }
        }
        let after = size(of: volume) ?? 0
        return TrashEmptied(freed: before > after ? before - after : 0, remainingItems: failures)
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TrashBin", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
