import RemoteKit
import RemoteKitRTC
import SwiftUI
import UIKit
import os

private let screenLog = Logger(subsystem: "com.joseojalvo.macremote.ios", category: "screen")

/// Escritorio remoto: la pantalla del Mac a pantalla completa, con ratón por gestos y teclado.
struct ScreenView: View {
    let connection: MacConnection
    @Environment(\.dismiss) private var dismiss

    @State private var info: ScreenInfo?
    @State private var screenView: RemoteScreenView?
    @State private var hasFrame = false
    @State private var errorMessage: String?
    @State private var viewport = ScreenViewport(viewWidth: 0, viewHeight: 0, aspectRatio: 16.0 / 10.0)
    @State private var keyboardOn = false
    @State private var modifiers: Set<Modifier> = []
    @State private var showHint = true
    /// La pantalla elegida: se mantiene si la conexión se rehace.
    @State private var chosenDisplay: UInt32?
    @State private var switching = false
    @State private var notice: String?
    @State private var copied: String?
    @State private var showPermissions = false
    /// La guía de permisos se ofrece sola una vez por vista; luego, desde el aviso.
    @State private var offeredPermissions = false
    @State private var missingPermissions = false
    @State private var explainedZoom = false
    /// Último punto del Mac que se tocó (0…1): al abrir el teclado, se deja a la vista.
    @State private var focusPoint: (x: Double, y: Double)?

    /// La sesión de pantalla se rehace con cada conexión nueva (por ejemplo, tras un corte en 4G).
    private struct SessionKey: Equatable {
        let generation: Int
        let connected: Bool
    }

    var body: some View {
        // La pantalla del Mac ocupa lo que dejan libre el teclado y su barra de teclas.
        VStack(spacing: 0) {
            screenArea
            if keyboardOn { keysBar }
        }
        // Ocupa toda la pantalla salvo el teclado: al abrirlo, la vista del Mac se encoge encima.
        .ignoresSafeArea(.container)
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                topBar
                if let notice {
                    Label(notice, systemImage: "display.trianglebadge.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .floatingGlass(in: RoundedRectangle(cornerRadius: 12), darkness: 0.7)
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .accessibilityIdentifier("screen.notice")
                }
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task(id: SessionKey(generation: connection.linkGeneration, connected: connection.phase == .connected)) {
            await startSession()
        }
        .task {
            try? await Task.sleep(for: .seconds(5))
            withAnimation { showHint = false }
        }
        .onChange(of: connection.screenStoppedReason) { _, reason in
            if let reason { errorMessage = reason }
        }
        .onChange(of: connection.copiedFromMac?.serial) { _, _ in
            if let text = connection.copiedFromMac?.text { showCopied(text) }
        }
        .onChange(of: connection.screenChange?.serial) { _, _ in
            guard let change = connection.screenChange else { return }
            apply(change.info)
            if let note = change.note { showNotice(note) }
        }
        .sheet(isPresented: $showPermissions) {
            PermissionsGuide(connection: connection) {
                missingPermissions = false
                Task { await startSession() }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear { screenLog.notice("Vista de pantalla abierta") }
        .onDisappear {
            screenLog.notice("Vista de pantalla cerrada")
            connection.stopScreen()
            screenView?.detach()
        }
    }

    private var screenArea: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let screenView {
                    let rect = viewport.contentRect
                    VideoContainer(view: screenView)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
                        .allowsHitTesting(false)
                }
                TouchSurface(handler: touchHandler)
                    .accessibilityIdentifier("screen.surface")
                KeyCatcher(isActive: $keyboardOn, onText: typed, onDelete: { send(.key(.delete, modifiers: takeModifiers())) })
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                overlayMessage
                if let copied {
                    Label("Copiado del Mac: \(copied)", systemImage: "doc.on.clipboard")
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .floatingGlass(in: Capsule(), darkness: 0.6)
                        .padding(.horizontal, 24)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 16)
                        .allowsHitTesting(false)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .accessibilityIdentifier("screen.copied")
                }
            }
            .onAppear { resize(to: geometry.size) }
            .onChange(of: geometry.size) { _, size in resize(to: size) }
        }
        .clipped()
    }

    // MARK: - Sesión

    private func startSession() async {
        screenView?.detach()
        screenView = nil
        hasFrame = false
        screenLog.notice("Sesión de pantalla: fase \(connection.phase.label, privacy: .public), conexión \(connection.linkGeneration)")
        guard connection.phase == .connected else { return }
        errorMessage = nil
        guard let view = connection.makeScreenView() else {
            screenLog.error("Sin vista de vídeo (conexión cerrada)")
            return
        }
        view.onFirstFrame = { withAnimation { hasFrame = true } }
        screenView = view
        do {
            let info = try await connection.startScreen(displayID: chosenDisplay)
            apply(info)
            missingPermissions = !info.canControl
            screenLog.notice("Pantalla \(info.display?.name ?? "?", privacy: .public) \(info.width)x\(info.height), control: \(info.canControl)")
            if !info.canControl { offerPermissions() }
        } catch {
            screenLog.error("No empezó: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
            if let permissions = try? await connection.screenPermissions(), !permissions.screenRecording {
                missingPermissions = true
                offerPermissions()
            }
        }
    }

    private func offerPermissions() {
        guard !offeredPermissions else { return }
        offeredPermissions = true
        showPermissions = true
    }

    /// «Copiado del Mac»: aviso corto abajo, sin tapar la pantalla.
    private func showCopied(_ text: String) {
        let preview = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let short = preview.count > 40 ? String(preview.prefix(40)) + "…" : preview
        withAnimation { copied = short }
        Task {
            try? await Task.sleep(for: .seconds(3))
            withAnimation { if copied == short { copied = nil } }
        }
    }

    private func paste(_ strings: [String]) {
        guard let text = strings.first, !text.isEmpty else { return }
        Task {
            do {
                try await connection.pasteOnMac(text)
            } catch {
                showNotice(error.localizedDescription)
            }
        }
    }

    private func showNotice(_ text: String) {
        withAnimation { notice = text }
        Task {
            try? await Task.sleep(for: .seconds(6))
            withAnimation { if notice == text { notice = nil } }
        }
    }

    private func apply(_ info: ScreenInfo) {
        self.info = info
        chosenDisplay = info.displayID
        viewport = ScreenViewport(viewWidth: viewport.viewWidth, viewHeight: viewport.viewHeight, aspectRatio: info.aspectRatio)
    }

    /// Cambia de pantalla sin rehacer la conexión: el Mac pasa a mandar la otra por la misma pista.
    private func show(_ display: DisplayInfo) {
        guard display.id != info?.displayID, !switching else { return }
        switching = true
        Task {
            defer { switching = false }
            do {
                apply(try await connection.startScreen(displayID: display.id))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func resize(to size: CGSize) {
        let bigChange = abs(size.height - viewport.viewHeight) > 80 && viewport.viewHeight > 0
        var next = viewport
        next.viewWidth = size.width
        next.viewHeight = size.height
        next.pan(dx: 0, dy: 0)
        // Con zoom, lo que se estaba tocando (donde se escribe) queda en el centro de lo visible.
        if next.isZoomed, let focusPoint {
            let rect = next.contentRect
            let x = rect.x + focusPoint.x * rect.width
            let y = rect.y + focusPoint.y * rect.height
            next.pan(dx: size.width / 2 - x, dy: size.height / 2 - y)
        }
        if bigChange {
            withAnimation(.easeOut(duration: 0.25)) { viewport = next }
        } else {
            viewport = next
        }
    }

    private func focus(_ point: (x: Double, y: Double)) -> (x: Double, y: Double) {
        focusPoint = point
        return point
    }

    // MARK: - Ratón

    private var canControl: Bool { info?.canControl ?? false }

    private var touchHandler: TouchSurface.Handler {
        TouchSurface.Handler(
            tap: { point in
                let p = focus(viewport.normalized(x: point.x, y: point.y))
                send(.click(.left, x: p.x, y: p.y, count: 1))
            },
            doubleTap: { point in
                let p = focus(viewport.normalized(x: point.x, y: point.y))
                send(.click(.left, x: p.x, y: p.y, count: 2))
            },
            longPress: { point in
                let p = viewport.normalized(x: point.x, y: point.y)
                send(.click(.right, x: p.x, y: p.y, count: 1))
            },
            isZoomed: { viewport.isZoomed },
            pan: { delta in viewport.pan(dx: delta.width, dy: delta.height) },
            drag: { phase, point in
                let p = viewport.normalized(x: point.x, y: point.y)
                switch phase {
                case .began: send(.down(.left, x: p.x, y: p.y))
                case .changed: send(.move(x: p.x, y: p.y))
                case .ended: send(.up(.left, x: p.x, y: p.y))
                }
            },
            scroll: { delta, point in
                let p = viewport.normalized(x: point.x, y: point.y)
                // Los puntos de la vista, pasados a los de la pantalla del Mac.
                let rect = viewport.contentRect
                let factor = rect.height > 0 ? Double(info?.height ?? 800) / 2 / rect.height : 1
                send(.scroll(dx: delta.width * factor, dy: delta.height * factor, x: p.x, y: p.y))
            },
            zoom: { factor, anchor, pan in
                viewport.zoom(by: factor, anchorX: anchor.x, anchorY: anchor.y)
                viewport.pan(dx: pan.width, dy: pan.height)
                if viewport.isZoomed, !explainedZoom {
                    explainedZoom = true
                    showNotice("Con zoom, un dedo mueve la vista. Para arrastrar en el Mac, mantén pulsado y mueve.")
                }
            }
        )
    }

    private func send(_ event: InputEvent) {
        guard canControl else { return }
        connection.send(event)
    }

    // MARK: - Teclado

    private func typed(_ text: String) {
        if text == "\n" {
            send(.key(.returnKey, modifiers: takeModifiers()))
        } else if !modifiers.isEmpty, text.count == 1, Key.character(text).macKeyCode != nil {
            send(.key(.character(text.lowercased()), modifiers: takeModifiers()))
        } else {
            modifiers.removeAll()
            send(.text(text))
        }
    }

    /// Los modificadores valen para una sola tecla, como las teclas adhesivas.
    private func takeModifiers() -> [Modifier] {
        defer { modifiers.removeAll() }
        return Modifier.allCases.filter(modifiers.contains)
    }

    private var keysBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                KeyButton(label: "esc") { send(.key(.escape, modifiers: takeModifiers())) }
                KeyButton(label: "⇥") { send(.key(.tab, modifiers: takeModifiers())) }
                ForEach(Modifier.allCases, id: \.self) { modifier in
                    KeyButton(label: modifier.symbol, isOn: modifiers.contains(modifier)) {
                        if modifiers.contains(modifier) { modifiers.remove(modifier) } else { modifiers.insert(modifier) }
                    }
                    .accessibilityIdentifier("key.\(modifier.rawValue)")
                }
                KeyButton(label: "←") { send(.key(.left, modifiers: takeModifiers())) }
                KeyButton(label: "↑") { send(.key(.up, modifiers: takeModifiers())) }
                KeyButton(label: "↓") { send(.key(.down, modifiers: takeModifiers())) }
                KeyButton(label: "→") { send(.key(.right, modifiers: takeModifiers())) }
                KeyButton(label: "⌦") { send(.key(.forwardDelete, modifiers: takeModifiers())) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .barGlass()
    }

    // MARK: - Superposiciones

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Cerrar pantalla")
            .accessibilityIdentifier("screen.close")

            if let info, info.displays.count > 1 {
                Menu {
                    ForEach(info.displays) { display in
                        Button {
                            show(display)
                        } label: {
                            if display.id == info.displayID {
                                Label(display.name, systemImage: "checkmark")
                            } else {
                                Text(display.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "display.2")
                        Text(info.display?.name ?? "Pantalla").lineLimit(1)
                        if switching { ProgressView().controlSize(.mini).tint(.white) }
                    }
                }
                .accessibilityLabel("Elegir pantalla")
                .accessibilityIdentifier("screen.displays")
            }

            Spacer()

            if viewport.isZoomed {
                Button {
                    withAnimation(.spring(duration: 0.3)) { viewport.resetZoom() }
                } label: {
                    Text(String(format: "%.1f×", viewport.zoom))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.2), in: Capsule())
                }
                .accessibilityLabel("Quitar zoom")
                .accessibilityIdentifier("screen.zoomReset")
            }

            if info != nil, !canControl {
                Button {
                    showPermissions = true
                } label: {
                    Label("Solo ver · Arreglar", systemImage: "hand.raised.slash")
                        .font(.caption)
                }
                .accessibilityIdentifier("screen.viewOnly")
            }

            // El botón de pegar del sistema: lee el portapapeles del iPhone sin el aviso de iOS.
            PasteButton(payloadType: String.self) { strings in
                Task { @MainActor in paste(strings) }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .tint(.white.opacity(0.25))
            .disabled(!canControl)
            .accessibilityIdentifier("screen.paste")

            Button {
                keyboardOn.toggle()
            } label: {
                Image(systemName: keyboardOn ? "keyboard.chevron.compact.down" : "keyboard")
            }
            .disabled(!canControl)
            .accessibilityLabel(keyboardOn ? "Ocultar teclado" : "Teclado")
            .accessibilityIdentifier("screen.keyboard")
        }
        .font(.body.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .floatingGlass(in: Capsule(), interactive: true)
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var overlayMessage: some View {
        if let errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title)
                Text(errorMessage).multilineTextAlignment(.center)
                if missingPermissions {
                    Button("Configurar permisos del Mac") { showPermissions = true }
                        .prominentButtonStyle()
                        .accessibilityIdentifier("screen.permissions")
                }
                Button("Reintentar") { Task { await startSession() } }
                    .secondaryButtonStyle()
                    .tint(.white)
                    .disabled(connection.phase != .connected)
            }
            .foregroundStyle(.white)
            .padding(24)
            .floatingGlass(in: RoundedRectangle(cornerRadius: 16), darkness: 0.7)
            .padding(32)
            .accessibilityIdentifier("screen.error")
        } else if connection.phase != .connected {
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text(connection.phase.label).foregroundStyle(.white)
            }
        } else if !hasFrame {
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Cargando la pantalla…").foregroundStyle(.white)
            }
        } else {
            Color.clear
                .accessibilityElement()
                .accessibilityIdentifier("screen.ready")
                .allowsHitTesting(false)
            if showHint {
                Text("Toca: clic · Mantén: clic derecho · Mantén y mueve: arrastrar · Dos dedos: desplazar · Pellizca: zoom")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .floatingGlass(in: Capsule(), darkness: 0.6)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }
}

private extension Modifier {
    var symbol: String {
        switch self {
        case .command: "⌘"
        case .option: "⌥"
        case .control: "⌃"
        case .shift: "⇧"
        }
    }
}

private struct KeyButton: View {
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(.body, design: .rounded).weight(.medium))
                .frame(minWidth: 40, minHeight: 36)
                .background(isOn ? Color.accentColor : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(isOn ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Piezas UIKit

private struct VideoContainer: UIViewRepresentable {
    let view: RemoteScreenView
    func makeUIView(context: Context) -> RemoteScreenView { view }
    func updateUIView(_ uiView: RemoteScreenView, context: Context) {}
}

/// Recoge los gestos con UIKit (más precisos que los de SwiftUI y se combinan mejor).
struct TouchSurface: UIViewRepresentable {
    enum DragPhase { case began, changed, ended }

    struct Handler {
        var tap: (CGPoint) -> Void
        var doubleTap: (CGPoint) -> Void
        var longPress: (CGPoint) -> Void
        /// Con zoom, un dedo mueve la vista en vez de arrastrar en el Mac.
        var isZoomed: () -> Bool
        var pan: (CGSize) -> Void
        var drag: (DragPhase, CGPoint) -> Void
        var scroll: (CGSize, CGPoint) -> Void
        /// Factor de zoom, punto fijo y desplazamiento de la vista.
        var zoom: (Double, CGPoint, CGSize) -> Void
    }

    let handler: Handler

    func makeCoordinator() -> Coordinator { Coordinator(handler: handler) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator

        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.require(toFail: doubleTap)
        let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.longPressed(_:)))
        longPress.minimumPressDuration = 0.5
        let drag = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.dragged(_:)))
        drag.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.scrolled(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched(_:)))

        for recognizer in [doubleTap, tap, longPress, drag, scroll, pinch] as [UIGestureRecognizer] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }
        coordinator.pinch = pinch
        coordinator.scroll = scroll
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.handler = handler
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var handler: Handler
        weak var pinch: UIPinchGestureRecognizer?
        weak var scroll: UIPanGestureRecognizer?
        /// Un gesto de dos dedos es zoom o desplazamiento, nunca los dos: se decide al principio
        /// (lo que pase antes, pellizcar o mover) y se mantiene hasta levantar los dedos.
        private enum TwoFingers { case undecided, scroll, zoom }
        private var twoFingers = TwoFingers.undecided
        private var totalScale = 1.0
        private var lastPinchLocation: CGPoint?
        private var lastScroll = CGPoint.zero
        /// Lo movido antes de decidir (se manda de golpe si resulta ser desplazamiento).
        private var undecidedScroll = CGSize.zero
        /// Pellizcar más de un ~10 % es zoom; moverse 16 pt sin pellizcar es desplazar.
        private let zoomThreshold = 0.10
        private let scrollThreshold: CGFloat = 16
        /// Este arrastre de un dedo mueve la vista (con zoom) en vez del ratón.
        private var panningView = false
        private var lastPan = CGPoint.zero
        private var momentum: CADisplayLink?
        private var velocity = CGPoint.zero
        private var lastFrame: CFTimeInterval = 0
        /// Mantener pulsado: si el dedo se mueve, es un arrastre; si no, un clic derecho.
        private var pressStart = CGPoint.zero
        private var pressDragging = false
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        init(handler: Handler) { self.handler = handler }

        @objc func tapped(_ r: UITapGestureRecognizer) { handler.tap(r.location(in: r.view)) }
        @objc func doubleTapped(_ r: UITapGestureRecognizer) { handler.doubleTap(r.location(in: r.view)) }

        @objc func longPressed(_ r: UILongPressGestureRecognizer) {
            let point = r.location(in: r.view)
            switch r.state {
            case .began:
                pressStart = point
                pressDragging = false
                haptic.impactOccurred()
            case .changed:
                if !pressDragging, hypot(point.x - pressStart.x, point.y - pressStart.y) > 8 {
                    pressDragging = true
                    handler.drag(.began, pressStart)
                }
                if pressDragging { handler.drag(.changed, point) }
            case .ended:
                if pressDragging { handler.drag(.ended, point) } else { handler.longPress(point) }
                pressDragging = false
            case .cancelled, .failed:
                if pressDragging { handler.drag(.ended, point) }
                pressDragging = false
            default: break
            }
        }

        @objc func dragged(_ r: UIPanGestureRecognizer) {
            let point = r.location(in: r.view)
            switch r.state {
            case .began:
                stopMomentum()
                panningView = handler.isZoomed()
                lastPan = r.translation(in: r.view)
                if !panningView { handler.drag(.began, point) }
            case .changed:
                if panningView {
                    let translation = r.translation(in: r.view)
                    handler.pan(CGSize(width: translation.x - lastPan.x, height: translation.y - lastPan.y))
                    lastPan = translation
                } else {
                    handler.drag(.changed, point)
                }
            case .ended, .cancelled, .failed:
                if panningView {
                    startMomentum(r.velocity(in: r.view))
                } else {
                    handler.drag(.ended, point)
                }
                panningView = false
            default: break
            }
        }

        /// Al soltar, la vista sigue deslizándose y frena poco a poco, como un mapa.
        private func startMomentum(_ initial: CGPoint) {
            guard hypot(initial.x, initial.y) > 150 else { return }
            velocity = initial
            lastFrame = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(momentumStep(_:)))
            link.add(to: .main, forMode: .common)
            momentum = link
        }

        @objc private func momentumStep(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            let dt = min(now - lastFrame, 1.0 / 30)
            lastFrame = now
            handler.pan(CGSize(width: velocity.x * dt, height: velocity.y * dt))
            let decay = pow(0.04, dt) // pierde el 96 % de la velocidad por segundo
            velocity = CGPoint(x: velocity.x * decay, y: velocity.y * decay)
            if hypot(velocity.x, velocity.y) < 20 { stopMomentum() }
        }

        private func stopMomentum() {
            momentum?.invalidate()
            momentum = nil
        }

        /// Dos dedos moviéndose juntos: rueda del ratón.
        @objc func scrolled(_ r: UIPanGestureRecognizer) {
            let translation = r.translation(in: r.view)
            switch r.state {
            case .began:
                stopMomentum()
                lastScroll = translation
            case .changed:
                let delta = CGSize(width: translation.x - lastScroll.x, height: translation.y - lastScroll.y)
                lastScroll = translation
                switch twoFingers {
                case .zoom:
                    break
                case .scroll:
                    sendScroll(delta, at: r.location(in: r.view))
                case .undecided:
                    undecidedScroll.width += delta.width
                    undecidedScroll.height += delta.height
                    if hypot(undecidedScroll.width, undecidedScroll.height) > scrollThreshold,
                       abs(log(totalScale)) < zoomThreshold / 2 {
                        twoFingers = .scroll
                        sendScroll(undecidedScroll, at: r.location(in: r.view))
                    }
                }
            default:
                lastScroll = .zero
                twoFingersEnded()
            }
        }

        /// Casi siempre se quiere desplazar en vertical u horizontal: si un eje domina, solo ese.
        private func sendScroll(_ delta: CGSize, at point: CGPoint) {
            var delta = delta
            if abs(delta.height) > abs(delta.width) * 2 { delta.width = 0 }
            else if abs(delta.width) > abs(delta.height) * 2 { delta.height = 0 }
            guard delta != .zero else { return }
            handler.scroll(delta, point)
        }

        @objc func pinched(_ r: UIPinchGestureRecognizer) {
            let location = r.location(in: r.view)
            switch r.state {
            case .began:
                stopMomentum()
                lastPinchLocation = location
            case .changed:
                totalScale *= r.scale
                if twoFingers == .undecided, abs(log(totalScale)) > zoomThreshold {
                    twoFingers = .zoom
                    // Lo pellizcado hasta decidir también cuenta.
                    handler.zoom(totalScale, location, .zero)
                } else if twoFingers == .zoom {
                    let pan = lastPinchLocation.map { CGSize(width: location.x - $0.x, height: location.y - $0.y) } ?? .zero
                    handler.zoom(r.scale, location, pan)
                }
                lastPinchLocation = location
                r.scale = 1
            default:
                lastPinchLocation = nil
                twoFingersEnded()
            }
        }

        /// Cuando ya no queda ninguno de los dos gestos en marcha, el siguiente vuelve a decidir.
        private func twoFingersEnded() {
            let active: Set<UIGestureRecognizer.State> = [.began, .changed]
            guard !active.contains(pinch?.state ?? .possible), !active.contains(scroll?.state ?? .possible) else { return }
            twoFingers = .undecided
            totalScale = 1
            undecidedScroll = .zero
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Pellizco y desplazamiento a dos dedos van juntos; el resto, de uno en uno.
            (g === pinch && other === scroll) || (g === scroll && other === pinch)
        }
    }
}

/// Recoge lo que se escribe con el teclado del iPhone, sin campo de texto visible.
private struct KeyCatcher: UIViewRepresentable {
    @Binding var isActive: Bool
    let onText: (String) -> Void
    let onDelete: () -> Void

    func makeUIView(context: Context) -> KeyInputView {
        let view = KeyInputView()
        view.onText = onText
        view.onDelete = onDelete
        view.onResign = { isActive = false }
        return view
    }

    func updateUIView(_ view: KeyInputView, context: Context) {
        view.onText = onText
        view.onDelete = onDelete
        DispatchQueue.main.async {
            if isActive, !view.isFirstResponder { view.becomeFirstResponder() }
            if !isActive, view.isFirstResponder { _ = view.resignFirstResponder() }
        }
    }

    final class KeyInputView: UIView, UIKeyInput {
        var onText: (String) -> Void = { _ in }
        var onDelete: () -> Void = {}
        var onResign: () -> Void = {}

        override var canBecomeFirstResponder: Bool { true }
        var hasText: Bool { true }
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var spellCheckingType: UITextSpellCheckingType = .no
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

        func insertText(_ text: String) { onText(text) }
        func deleteBackward() { onDelete() }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { onResign() }
            return resigned
        }
    }
}
