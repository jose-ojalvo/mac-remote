import SwiftUI

// Liquid Glass on iOS 26 or later; on earlier versions, the usual look.
// Only for controls and things floating over the content (as Apple asks), not for data cards.

extension View {
    /// Primary button on the screen.
    @ViewBuilder
    func prominentButtonStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// Secondary button.
    @ViewBuilder
    func secondaryButtonStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// Background for something floating over the Mac's screen: tinted glass (so it reads over
    /// any image) or, without Liquid Glass, translucent black.
    @ViewBuilder
    func floatingGlass<S: Shape>(in shape: S, darkness: Double = 0.45, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.tint(.black.opacity(darkness * 0.6)).interactive()
                                    : .regular.tint(.black.opacity(darkness * 0.6)), in: shape)
        } else {
            background(.black.opacity(darkness), in: shape)
        }
    }

    /// Control bar (the special-keys bar).
    @ViewBuilder
    func barGlass() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: Rectangle())
        } else {
            background(.bar)
        }
    }
}
