import Foundation
import RemoteKit

/// One text in the clipboard history.
public struct ClipboardItem: Codable, Equatable, Identifiable, Sendable {
    public enum Origin: String, Codable, Sendable { case mac, iPhone }

    public let id: UUID
    public var text: String
    public var origin: Origin
    public var date: Date
    public var pinned: Bool

    public init(id: UUID = UUID(), text: String, origin: Origin, date: Date, pinned: Bool = false) {
        self.id = id
        self.text = text
        self.origin = origin
        self.date = date
        self.pinned = pinned
    }
}

/// The rules of the history, like Windows' clipboard history: newest first, a repeated text
/// moves to the top instead of appearing twice, pinned items stay until unpinned, and only the
/// most recent unpinned ones are kept.
public struct ClipboardHistory: Equatable, Sendable {
    /// Unpinned items kept.
    public static let limit = 25

    public private(set) var items: [ClipboardItem]

    public init(_ items: [ClipboardItem] = []) {
        self.items = items
        trim()
    }

    public var pinned: [ClipboardItem] { items.filter(\.pinned) }
    public var recent: [ClipboardItem] { items.filter { !$0.pinned } }
    public var isEmpty: Bool { items.isEmpty }

    public func item(_ id: UUID) -> ClipboardItem? { items.first { $0.id == id } }

    /// Adds a copy. Empty texts, texts too big to paste and whitespace-only texts are ignored.
    /// Returns whether the history changed.
    @discardableResult
    public mutating func add(_ text: String, from origin: ClipboardItem.Origin, at date: Date) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= Clipboard.maxBytes else {
            return false
        }
        var item = ClipboardItem(text: text, origin: origin, date: date)
        if let index = items.firstIndex(where: { $0.text == text }) {
            let existing = items.remove(at: index)
            item = ClipboardItem(id: existing.id, text: text, origin: origin, date: date, pinned: existing.pinned)
        }
        items.insert(item, at: 0)
        trim()
        return true
    }

    public mutating func togglePin(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].pinned.toggle()
        trim()
    }

    public mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    /// Clears everything except the pinned items.
    public mutating func clear() {
        items.removeAll { !$0.pinned }
    }

    private mutating func trim() {
        var unpinned = 0
        items.removeAll { item in
            guard !item.pinned else { return false }
            unpinned += 1
            return unpinned > Self.limit
        }
    }
}
