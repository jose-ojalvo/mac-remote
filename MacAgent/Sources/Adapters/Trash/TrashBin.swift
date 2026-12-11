import AgentCore
import Foundation

/// The Mac's trash folders, one per volume: the boot disk's is in ~/.Trash and each
/// external disk's in /Volumes/<disk>/.Trashes/<uid>. They're emptied separately.
struct TrashBin: TrashStoring {
    /// The visible volumes, boot volume first.
    func volumes() -> [MountedVolume] {
        let root = URL(fileURLWithPath: "/")
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeIsRootFileSystemKey], options: [.skipHiddenVolumes]
        ) ?? []
        let others = mounted.filter { url in
            (try? url.resourceValues(forKeys: [.volumeIsRootFileSystemKey]).volumeIsRootFileSystem) != true && url.path != "/"
        }
        return ([root] + others).map { url in
            let name = ((try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? url.lastPathComponent)
                .replacingOccurrences(of: "\n", with: " ")
            return MountedVolume(url: url, name: name, isBoot: url == root)
        }
    }

    /// Where that volume's trash is. In tests, there's only one, and it's fake.
    private func directory(for volume: MountedVolume) -> URL? {
        if TestMode.isActive {
            return volume.isBoot ? AgentPaths.directory.appendingPathComponent("Trash", isDirectory: true) : nil
        }
        return volume.isBoot
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
            : volume.url.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true)
    }

    func hasTrash(on volume: MountedVolume) -> Bool {
        directory(for: volume) != nil
    }

    /// How much space it takes. 0 if the disk has no trash yet; nil if macOS won't let us read it.
    func trashSize(of volume: MountedVolume) -> UInt64? {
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

    /// Permanently deletes what's in that volume's trash. Returns how many items couldn't be deleted.
    func emptyTrash(of volume: MountedVolume) -> Int {
        guard let directory = directory(for: volume) else { return 0 }
        var failures = 0
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])) ?? []
        for item in items {
            do { try FileManager.default.removeItem(at: item) } catch { failures += 1 }
        }
        return failures
    }
}
