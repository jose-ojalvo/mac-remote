import SwiftUI

/// Entrada animada: continúa la pantalla de arranque del sistema (el mismo azul liso), el
/// degradado del icono aparece, el portátil se dibuja, entra el puntero, salen las ondas y
/// todo se abre hacia la app. No bloquea los toques. Con «Reducir movimiento», solo un fundido.
struct SplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = true
    @State private var gradient = false
    @State private var screen: CGFloat = 0
    @State private var base: CGFloat = 0
    @State private var cursor = false
    @State private var waves = [false, false]
    @State private var leaving = false

    var body: some View {
        if visible {
            ZStack {
                Color("LaunchBackground")
                LinearGradient(colors: Self.gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(gradient ? 1 : 0)
                logo
                    .frame(width: 230, height: 230)
                    .scaleEffect(leaving ? 1.35 : 1)
                    .opacity(leaving ? 0 : 1)
            }
            .ignoresSafeArea()
            .opacity(leaving ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task { await play() }
        }
    }

    static let gradientColors: [Color] = [
        Color(red: 0x4F / 255, green: 0xA3 / 255, blue: 1),
        Color(red: 0x1E / 255, green: 0x63 / 255, blue: 0xE9 / 255),
        Color(red: 0x0A / 255, green: 0x2C / 255, blue: 0x7A / 255),
    ]

    private var logo: some View {
        GeometryReader { proxy in
            let unit = proxy.size.width / 1024
            ZStack {
                SplashGlyph.Screen()
                    .trim(from: 0, to: screen)
                    .stroke(.white, style: StrokeStyle(lineWidth: 46 * unit, lineCap: .round, lineJoin: .round))
                SplashGlyph.Base()
                    .fill(.white)
                    .scaleEffect(x: base, y: 1, anchor: .center)
                SplashGlyph.Cursor()
                    .fill(.white)
                    .overlay(SplashGlyph.Cursor().stroke(.white, style: StrokeStyle(lineWidth: 14 * unit, lineJoin: .round)))
                    .offset(x: cursor ? 0 : 140 * unit, y: cursor ? 0 : 160 * unit)
                    .opacity(cursor ? 1 : 0)
                ForEach(0..<2, id: \.self) { index in
                    SplashGlyph.Wave(radius: index == 0 ? 50 : 96)
                        .stroke(.white, style: StrokeStyle(lineWidth: 26 * unit, lineCap: .round))
                        .opacity(waves[index] ? 1 : 0)
                        .scaleEffect(waves[index] ? 1 : 0.6, anchor: UnitPoint(x: 486 / 1024, y: 430 / 1024))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func play() async {
        if reduceMotion {
            screen = 1; base = 1; cursor = true; waves = [true, true]; gradient = true
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(.easeOut(duration: 0.3)) { leaving = true }
            try? await Task.sleep(for: .milliseconds(300))
            visible = false
            return
        }
        withAnimation(.easeInOut(duration: 0.5)) { gradient = true }
        withAnimation(.easeInOut(duration: 0.55)) { screen = 1 }
        try? await Task.sleep(for: .milliseconds(300))
        withAnimation(.spring(duration: 0.45, bounce: 0.25)) { base = 1 }
        try? await Task.sleep(for: .milliseconds(250))
        withAnimation(.spring(duration: 0.5, bounce: 0.35)) { cursor = true }
        try? await Task.sleep(for: .milliseconds(300))
        for index in 0..<2 {
            withAnimation(.spring(duration: 0.35, bounce: 0.4)) { waves[index] = true }
            try? await Task.sleep(for: .milliseconds(130))
        }
        try? await Task.sleep(for: .milliseconds(350))
        withAnimation(.easeIn(duration: 0.35)) { leaving = true }
        try? await Task.sleep(for: .milliseconds(350))
        visible = false
    }
}

/// El dibujo del icono (scripts/icons/render.swift), en las mismas coordenadas de 1024.
private enum SplashGlyph {
    static func scaled(_ rect: CGRect) -> CGFloat { rect.width / 1024 }

    struct Screen: Shape {
        func path(in rect: CGRect) -> Path {
            let k = scaled(rect)
            return Path(roundedRect: CGRect(x: 236 * k, y: 290 * k, width: 552 * k, height: 368 * k), cornerRadius: 52 * k)
        }
    }

    struct Base: Shape {
        func path(in rect: CGRect) -> Path {
            let k = scaled(rect)
            return Path(roundedRect: CGRect(x: 160 * k, y: 694 * k, width: 704 * k, height: 54 * k), cornerRadius: 27 * k)
        }
    }

    static let tip = CGPoint(x: 492, y: 436)

    struct Cursor: Shape {
        func path(in rect: CGRect) -> Path {
            let k = scaled(rect)
            let points: [(CGFloat, CGFloat)] = [(0, 0), (0, 178), (44, 138), (78, 212), (112, 197), (80, 125), (138, 122)]
            var path = Path()
            path.addLines(points.map { CGPoint(x: (tip.x + $0.0 * 0.86) * k, y: (tip.y + $0.1 * 0.86) * k) })
            path.closeSubpath()
            return path
        }
    }

    /// Onda de señal que sale de la punta del puntero, hacia arriba a la izquierda.
    struct Wave: Shape {
        let radius: CGFloat

        func path(in rect: CGRect) -> Path {
            let k = scaled(rect)
            let center = CGPoint(x: tip.x - 6, y: tip.y - 6)
            let steps = 24
            let points = (0...steps).map { step -> CGPoint in
                let angle = .pi * (1.06 + 0.38 * CGFloat(step) / CGFloat(steps))
                return CGPoint(x: (center.x + radius * cos(angle)) * k, y: (center.y + radius * sin(angle)) * k)
            }
            var path = Path()
            path.addLines(points)
            return path
        }
    }
}
