import Foundation

/// Where the clipboard history is kept between launches (on this iPhone only).
@MainActor
public protocol ClipboardHistoryStoring: AnyObject {
    func load() -> [ClipboardItem]
    func save(_ items: [ClipboardItem])
}

/// The iPhone's own clipboard.
@MainActor
public protocol PhoneClipboard: AnyObject {
    func copy(_ text: String)
}
