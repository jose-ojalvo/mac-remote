import Foundation
import RemoteKit

/// Quick actions defined on the Mac (actions.json). The iPhone can only run
/// the ones listed here, by id: it never sends the command itself.
public struct ActionDefinition: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String
    public var command: String
    /// Optional in actions.json (absent means no confirmation).
    public var confirm: Bool? // swiftlint:disable:this discouraged_optional_boolean
    /// Maximum run time in seconds (60 by default, at most `ActionDefinition.maxTimeout`).
    public var timeout: Double?

    /// The iPhone waits 90 s for the reply: the action has to finish before then.
    public static let maxTimeout: Double = 80
    public static let defaultTimeout: Double = 60

    public init(id: String, title: String, symbol: String, command: String, confirm: Bool = false, timeout: Double? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.command = command
        self.confirm = confirm ? true : nil
        self.timeout = timeout
    }

    public var quickAction: QuickAction {
        QuickAction(id: id, title: title, symbol: symbol, confirm: confirm ?? false)
    }

    /// The run time actually allowed.
    public var effectiveTimeout: Double {
        guard let timeout, timeout.isFinite else { return Self.defaultTimeout }
        return min(max(timeout, 1), Self.maxTimeout)
    }
}
