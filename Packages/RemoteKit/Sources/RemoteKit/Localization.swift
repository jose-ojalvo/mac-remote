import Foundation

/// The languages the apps are translated into. `system` follows the device; if the device
/// language isn't one of these, the apps fall back to English (the development region).
public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case es, en, fr, de, it, ca
    // Plain «pt» so both Portugal and Brazil match it.
    case pt

    public var id: String { rawValue }

    /// Each language in its own name, so anyone can find theirs.
    public var nativeName: String {
        switch self {
        case .system: ""
        case .es: "Español"
        case .en: "English"
        case .fr: "Français"
        case .de: "Deutsch"
        case .it: "Italiano"
        case .ca: "Català"
        case .pt: "Português"
        }
    }

    /// The localization actually in use (resolves `system` against the app's translations).
    public var resolvedCode: String {
        if self != .system { return rawValue }
        return Bundle.main.preferredLocalizations.first { code in
            AppLanguage.allCases.contains { $0 != .system && $0.rawValue == code }
        } ?? AppLanguage.en.rawValue
    }

    public var locale: Locale { Locale(identifier: resolvedCode) }

    /// UserDefaults key where each app keeps its choice.
    public static let storageKey = "language"

    public static var stored: AppLanguage {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    /// The language to use for text the other device produces (Mac reports, errors).
    public static func peerLanguage(_ code: String?) -> AppLanguage? {
        guard let code else { return nil }
        return AppLanguage.allCases.first { $0 != .system && $0.rawValue == code }
    }
}

/// Switches the app's language at runtime, without restarting: every lookup through
/// `Bundle.main` (SwiftUI `Text`, `String(localized:)`) goes to the chosen `.lproj`.
public enum Localization {
    private nonisolated(unsafe) static var chosen: Bundle?
    private nonisolated(unsafe) static var installed = false
    private nonisolated(unsafe) static var bundles: [String: Bundle] = [:]
    private static let lock = NSLock()

    /// The language a request is being answered in (per iPhone on the Mac). nil: the app's own.
    @TaskLocal public static var requestLanguage: AppLanguage?

    public static func apply(_ language: AppLanguage) {
        lock.lock()
        defer { lock.unlock() }
        if !installed {
            object_setClass(Bundle.main, LanguageBundle.self)
            installed = true
        }
        chosen = language == .system ? nil : bundleUnlocked(for: language.rawValue)
        current = language
    }

    /// Where text is looked up right now: the language of the iPhone being answered,
    /// else the one chosen in the app, else the system's (through the main bundle).
    public static var currentBundle: Bundle {
        if let request = requestLanguage, request != .system, let bundle = bundle(for: request.rawValue) {
            return bundle
        }
        return override ?? .main
    }

    /// Locale for numbers, dates and sizes, matching `currentBundle`.
    public static var currentLocale: Locale {
        if let request = requestLanguage, request != .system { return request.locale }
        lock.lock()
        defer { lock.unlock() }
        return current.locale
    }

    private nonisolated(unsafe) static var current: AppLanguage = .system

    /// The language chosen in the app (`.system` follows the device).
    public static var language: AppLanguage {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    static func bundle(for code: String) -> Bundle? {
        lock.lock()
        defer { lock.unlock() }
        return bundleUnlocked(for: code)
    }

    // periphery:ignore
    /// Tests only: the `.lproj` bundle to use for `code` (the test runner's main bundle has none).
    static func use(_ bundle: Bundle, for code: String) {
        lock.lock()
        defer { lock.unlock() }
        bundles[code] = bundle
    }

    private static func bundleUnlocked(for code: String) -> Bundle? {
        if let cached = bundles[code] { return cached }
        guard let path = Bundle.main.path(forResource: code, ofType: "lproj"), let bundle = Bundle(path: path) else { return nil }
        bundles[code] = bundle
        return bundle
    }

    fileprivate static var override: Bundle? {
        lock.lock()
        defer { lock.unlock() }
        return chosen
    }
}

/// User-facing text outside SwiftUI views (errors, reports, alerts), in the current language.
/// Write the Spanish source text as a literal, interpolations included: `L("Liberados \(size)")`.
public func L(_ value: String.LocalizationValue) -> String {
    String(localized: value, bundle: Localization.currentBundle, locale: Localization.currentLocale)
}

private final class LanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        // A request answered for an iPhone in another language wins over the app's language.
        if let request = Localization.requestLanguage, request != .system,
           let bundle = Localization.bundle(for: request.rawValue) {
            return bundle.localizedString(forKey: key, value: value, table: tableName)
        }
        if let bundle = Localization.override {
            return bundle.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}
