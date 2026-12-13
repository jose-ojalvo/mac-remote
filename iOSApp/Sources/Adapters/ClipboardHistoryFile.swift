import Foundation
import PhoneCore
import UIKit

/// The clipboard history, in a file only readable while the iPhone is unlocked and left out of
/// backups: what you copy can be private.
@MainActor
final class ClipboardHistoryFile: ClipboardHistoryStoring {
    private static var url: URL? {
        try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("clipboard-history.json")
    }

    func load() -> [ClipboardItem] {
        guard let url = Self.url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ClipboardItem].self, from: data)) ?? []
    }

    func save(_ items: [ClipboardItem]) {
        guard var url = Self.url, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// UI tests start with an empty history.
    static func erase() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// The iPhone's clipboard.
@MainActor
final class SystemClipboard: PhoneClipboard {
    func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}
