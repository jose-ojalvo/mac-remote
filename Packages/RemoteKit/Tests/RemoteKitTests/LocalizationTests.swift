import Foundation
@testable import RemoteKit
import Testing

// Language choice and lookup. The test runner has no translations of its own, so the lookups go
// to a temporary Italian `.lproj`: no other test answers in Italian, so it can't leak into them.

@Suite("Localization")
struct LocalizationTests {
    /// A real `.lproj` folder on disk with one translated key, registered for Italian.
    static let italian: Bundle? = {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("macremote-l10n-\(UUID().uuidString)/it.lproj", isDirectory: true)
        let strings = #""Sí" = "Sì";"# + "\n" + #""Liberados %@" = "Liberati %@";"#
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? Data(strings.utf8).write(to: folder.appendingPathComponent("Localizable.strings"))) != nil,
              let bundle = Bundle(path: folder.path) else { return nil }
        Localization.use(bundle, for: AppLanguage.it.rawValue)
        return bundle
    }()

    @Test func everyLanguageHasItsOwnName() {
        let named = AppLanguage.allCases.filter { $0 != .system }
        #expect(named.allSatisfy { !$0.nativeName.isEmpty })
        #expect(Set(named.map(\.nativeName)).count == named.count)
        #expect(AppLanguage.system.nativeName.isEmpty)
        #expect(AppLanguage.ca.nativeName == "Català")
        #expect(AppLanguage.allCases.map(\.id) == AppLanguage.allCases.map(\.rawValue))
    }

    @Test func aChosenLanguageResolvesToItselfAndSystemToATranslation() {
        #expect(AppLanguage.fr.resolvedCode == "fr")
        #expect(AppLanguage.pt.locale.identifier == "pt")
        let system = AppLanguage.system.resolvedCode
        #expect(AppLanguage.allCases.contains { $0 != .system && $0.rawValue == system })
    }

    @Test func peerLanguageOnlyAcceptsRealLanguages() {
        #expect(AppLanguage.peerLanguage(nil) == nil)
        #expect(AppLanguage.peerLanguage("de") == .de)
        #expect(AppLanguage.peerLanguage("system") == nil)
        #expect(AppLanguage.peerLanguage("xx") == nil)
    }

    @Test func theStoredChoiceIsReadFromUserDefaults() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: AppLanguage.storageKey)
        defer { defaults.set(previous, forKey: AppLanguage.storageKey) }
        defaults.set("ca", forKey: AppLanguage.storageKey)
        #expect(AppLanguage.stored == .ca)
        defaults.set("klingon", forKey: AppLanguage.storageKey)
        #expect(AppLanguage.stored == .system)
        defaults.removeObject(forKey: AppLanguage.storageKey)
        #expect(AppLanguage.stored == .system)
    }

    @Test func aRequestInAnotherLanguageIsAnsweredInIt() throws {
        let bundle = try #require(Self.italian)
        Localization.$requestLanguage.withValue(.it) {
            #expect(Localization.currentBundle == bundle)
            #expect(Localization.currentLocale.identifier == "it")
            #expect(L("Sí") == "Sì")
            #expect(L("Liberados \("3 GB")") == "Liberati 3 GB")
            // Keys without a translation keep the Spanish source text.
            #expect(L("Sin traducir") == "Sin traducir")
        }
        // A language without translations falls back to the app's own bundle.
        Localization.$requestLanguage.withValue(.ca) {
            #expect(Localization.currentBundle != bundle)
            #expect(L("Sí") == "Sí")
        }
    }

    /// `apply` routes every `Bundle.main` lookup through the chosen language. Applying `.system`
    /// keeps the app's own behaviour, so the rest of the tests (running in parallel) don't notice.
    @Test func theMainBundleFollowsTheRequestLanguage() throws {
        _ = try #require(Self.italian)
        Localization.apply(.system)
        #expect(Localization.language == .system)
        let lookup = { Bundle.main.localizedString(forKey: "Sí", value: nil, table: nil) }
        #expect(Localization.$requestLanguage.withValue(.it, operation: lookup) == "Sì")
        #expect(lookup() == "Sí")
    }
}
