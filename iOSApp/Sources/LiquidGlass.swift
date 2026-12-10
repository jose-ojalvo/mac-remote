import SwiftUI

// Liquid Glass en iOS 26 o posterior; en versiones anteriores, el aspecto de siempre.
// Solo para controles y lo que flota sobre el contenido (como pide Apple), no para tarjetas de datos.

extension View {
    /// Botón principal de la pantalla.
    @ViewBuilder
    func prominentButtonStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// Botón secundario.
    @ViewBuilder
    func secondaryButtonStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// Fondo de algo que flota sobre la pantalla del Mac: cristal tintado (para leerse sobre
    /// cualquier imagen) o, sin Liquid Glass, negro translúcido.
    @ViewBuilder
    func floatingGlass<S: Shape>(in shape: S, darkness: Double = 0.45, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.tint(.black.opacity(darkness * 0.6)).interactive()
                                    : .regular.tint(.black.opacity(darkness * 0.6)), in: shape)
        } else {
            background(.black.opacity(darkness), in: shape)
        }
    }

    /// Barra de controles (la de teclas especiales).
    @ViewBuilder
    func barGlass() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: Rectangle())
        } else {
            background(.bar)
        }
    }
}
