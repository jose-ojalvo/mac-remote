import RemoteKit
import SwiftUI

/// Language choice: «Automático» follows the iPhone (English if it isn't one of ours).
struct LanguagePicker: View {
    @Binding var language: AppLanguage
    /// Inside the «…» menu it's a submenu; behind the globe button the options show straight away.
    var inline = false

    var body: some View {
        Picker(selection: $language) {
            Text("Automático").tag(AppLanguage.system)
            ForEach(AppLanguage.allCases.filter { $0 != .system }) { option in
                Text(verbatim: option.nativeName).tag(option)
            }
        } label: {
            Label("Idioma", systemImage: "globe")
        }
        .modifier(PickerStyleChoice(inline: inline))
        .accessibilityIdentifier("language")
    }
}

/// The same picker as a toolbar button, for screens without the «…» menu (before pairing).
struct LanguageMenu: View {
    @Binding var language: AppLanguage

    var body: some View {
        Menu {
            LanguagePicker(language: $language, inline: true)
        } label: {
            Image(systemName: "globe")
        }
        .accessibilityLabel("Idioma")
        .accessibilityIdentifier("languageMenu")
    }
}

private struct PickerStyleChoice: ViewModifier {
    let inline: Bool

    func body(content: Content) -> some View {
        if inline { content.pickerStyle(.inline) } else { content.pickerStyle(.menu) }
    }
}
