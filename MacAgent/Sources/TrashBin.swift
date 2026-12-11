import Foundation
import RemoteKit

/// The Mac's trash folders, one per volume: the boot disk's is in ~/.Trash and each
/// external disk's in /Volumes/<disk>/.Trashes/<uid>. They're emptied separately.
enum TrashBin {
    struct Volume {
        var url: URL
        var isBoot: Bool
        /// The same title as the volume's block in the disk detail view.
        var title: String
    }

    /// The visible volumes, boot volume first.
    static func volumes() -> [Volume] {
        let root = URL(fileURLWithPath: "/")
        let others = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsRootFileSystemKey], options: [.skipHiddenVolumes]) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.volumeIsRootFileSystemKey]).volumeIsRootFileSystem) != true && $0.path != "/" }
        return ([root] + others).map { url in
            let isBoot = url == root
            let name = ((try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? url.lastPathComponent)
                .replacingOccurrences(of: "\n", with: " ")
            return Volume(url: url, isBoot: isBoot, title: name + (isBoot ? L(" (arranque)") : ""))
        }
    }

    /// Where that volume's trash is. In tests, there's only one, and it's fake.
    static func directory(for volume: Volume) -> URL? {
        if TestMode.isActive {
            return volume.isBoot ? AgentPaths.directory.appendingPathComponent("Trash", isDirectory: true) : nil
        }
        return volume.isBoot
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
            : volume.url.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true)
    }

    /// How much space it takes. 0 if the disk has no trash yet; nil if macOS won't let us read it.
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

    /// The trash folders that can be read, with their size.
    static func list() -> [Trash] {
        volumes().compactMap { volume in
            size(of: volume).map { Trash(volume: volume.url.path, title: volume.title, bytes: $0) }
        }
    }

    /// Permanently deletes what's in that volume's trash. Only accepts volumes that
    /// the Mac itself sees as mounted: the path coming from the iPhone isn't used for anything else.
    static func empty(volume path: String) throws -> TrashEmptied {
        guard let volume = volumes().first(where: { $0.url.path == path }), let directory = directory(for: volume) else {
            throw failure(L("Ese disco ya no está conectado al Mac."))
        }
        guard let before = size(of: volume) else {
            throw failure(L("macOS no deja a Mac Remote abrir la papelera de \(volume.title). Dale Acceso total al disco en Ajustes del Sistema → Privacidad y seguridad."))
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
