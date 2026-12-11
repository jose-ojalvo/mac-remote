import Foundation
import RemoteKit

/// What each connected iPhone is doing with this Mac.
public struct PhoneActivity: Equatable, Sendable {
    /// iPhones currently viewing the screen (shown in the menu).
    public var screenViewers: Set<String> = []
    /// iPhones listening to the Mac's sound.
    public var soundListeners: Set<String> = []
    /// iPhones whose microphone acts as the Mac's microphone.
    public var microphoneUsers: Set<String> = []
    /// The language each connected iPhone shows: the Mac answers it in that language.
    public var languages: [String: AppLanguage] = [:]

    public init() {}

    /// Whoever is currently viewing, listening or talking through this Mac.
    public var sharingPhones: Set<String> { screenViewers.union(soundListeners).union(microphoneUsers) }

    /// «Viendo tu pantalla, oyendo el sonido…», for the menu.
    public var sharingSummary: String {
        var parts: [String] = []
        if !screenViewers.isEmpty { parts.append(L("Viendo tu pantalla")) }
        if !soundListeners.isEmpty { parts.append(parts.isEmpty ? L("Oyendo el sonido") : L("oyendo el sonido")) }
        if !microphoneUsers.isEmpty { parts.append(parts.isEmpty ? L("Hablando por el micrófono") : L("hablando por el micrófono")) }
        return parts.joined(separator: ", ")
    }
}

/// The connected iPhones as the use cases share them: their activity and their sessions.
@MainActor
public final class ConnectedPhones {
    public private(set) var activity = PhoneActivity() {
        didSet { if activity != oldValue { onChange?(activity) } }
    }

    /// Called after every change (the app mirrors it for its views).
    public var onChange: ((PhoneActivity) -> Void)?
    private let sessions: SessionDirectory

    public init(sessions: SessionDirectory) {
        self.sessions = sessions
    }

    func update(_ change: (inout PhoneActivity) -> Void) {
        change(&activity)
    }

    /// Whether `session` is still that iPhone's session (it may have been replaced or closed while waiting).
    func isCurrent(_ session: PeerSession, for phoneID: String) -> Bool {
        sessions.session(for: phoneID) === session
    }

    func send(_ event: ControlEvent, to phoneID: String) {
        sessions.session(for: phoneID)?.send(.event(event))
    }

    /// Text for one iPhone in particular (events not tied to a request), in that iPhone's language.
    func inLanguage(of phoneID: String, _ text: () -> String) -> String {
        Localization.$requestLanguage.withValue(activity.languages[phoneID], operation: text)
    }

    func setLanguage(_ code: String, for phoneID: String) {
        update { $0.languages[phoneID] = AppLanguage.peerLanguage(code) }
    }

    /// The session is gone for good: its language is forgotten too.
    public func forgetLanguage(of phoneID: String) {
        update { $0.languages.removeValue(forKey: phoneID) }
    }
}

/// A failure the iPhone reads as is (already in its language).
public struct AgentError: LocalizedError, Equatable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}
