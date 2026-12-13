import os
import PhoneCore
import RemoteKit
import RemoteKitRTC
import SwiftUI

private let screenLog = Logger(subsystem: "com.joseojalvo.macremote.ios", category: "screen")

/// Remote desktop: the Mac's screen full-screen, with gesture-driven mouse and keyboard.
/// The rules (session, zoom, keyboard) are in `ScreenFeature`; this view draws them and owns
/// only the video view, which is UIKit.
struct ScreenView: View {
    @State var store: Store<ScreenState, ScreenIntent>
    /// Sound and microphone: the session's, so they keep going when this view closes.
    let audio: Store<AudioState, AudioIntent>
    /// The clipboard history: the session's, so it keeps what was copied between views.
    let clipboard: Store<ClipboardState, ClipboardIntent>
    /// A new video view over the current connection (nil if it's closed).
    let makeVideo: () -> RemoteScreenView?
    let makePermissions: () -> Store<PermissionsState, PermissionsIntent>
    @Environment(\.dismiss) private var dismiss
    @State private var screenView: RemoteScreenView?

    private var state: ScreenState { store.state }

    var body: some View {
        // The Mac's screen takes up whatever the keyboard and its key bar leave free.
        VStack(spacing: 0) {
            screenArea
            if state.keyboardOn { KeysBar(store: store) }
        }
        // Fills the whole screen except the keyboard: when it opens, the Mac view shrinks above it.
        .ignoresSafeArea(.container)
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                ScreenTopBar(store: store, audio: audio, clipboard: clipboard) { dismiss() }
                ScreenAudioProblem(store: audio)
                if let notice = state.notice {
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
            .animation(.default, value: state.notice)
            .animation(.default, value: audio.state.problem)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task(id: state.sessionKey) { await startSession() }
        // Follows the connection while the view is open (and hides the hint after a few seconds).
        .task { await store.perform(.start) }
        .sheet(isPresented: Binding(get: { state.showingPermissions }, set: { store.send(.showPermissions($0)) })) {
            PermissionsGuide(store: makePermissions()) {
                store.send(.permissionsReady)
                Task { await startSession() }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: Binding(get: { clipboard.state.showing }, set: { clipboard.send(.show($0)) })) {
            ClipboardHistoryView(store: clipboard, canPaste: state.canControl)
                .presentationDetents([.medium, .large])
        }
        .onAppear {
            screenLog.notice("Vista de pantalla abierta")
            audio.send(.screenOpened)
        }
        .onDisappear {
            screenLog.notice("Vista de pantalla cerrada")
            // With sound or microphone on, the screen floats (Picture in Picture); otherwise the Mac stops sharing it.
            audio.send(.screenClosed)
            store.cancelAll()
            screenView?.detach()
        }
    }

    private var screenArea: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let screenView {
                    let rect = state.viewport.contentRect
                    VideoContainer(view: screenView)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
                        .allowsHitTesting(false)
                }
                TouchSurface(handler: touchHandler)
                    .accessibilityIdentifier("screen.surface")
                KeyCatcher(
                    isActive: Binding(get: { state.keyboardOn }, set: { store.send(.setKeyboard($0)) }),
                    onText: { store.send(.typed($0)) },
                    onDelete: { store.send(.deleteBackward) }
                )
                .frame(width: 1, height: 1)
                .opacity(0.01)
                ScreenOverlay(store: store) { Task { await startSession() } }
                if let copied = state.copied {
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
            .animation(.default, value: state.copied)
            .animation(.default, value: state.hasFrame)
            .animation(.default, value: state.showHint)
            .onAppear { resize(to: geometry.size) }
            .onChange(of: geometry.size) { _, size in resize(to: size) }
        }
        .clipped()
    }

    // MARK: - Session

    /// A new video view for the current connection, then the core starts the stream.
    private func startSession() async {
        screenView?.detach()
        screenView = nil
        screenLog.notice("Sesión de pantalla: fase \(state.phase.label, privacy: .public), conexión \(state.linkGeneration)")
        var video: RemoteScreenView?
        if state.isConnected {
            video = makeVideo()
            if video == nil { screenLog.error("Sin vista de vídeo (conexión cerrada)") }
        }
        video?.onFirstFrame = { store.send(.firstFrame) }
        screenView = video
        await store.perform(.startSession(hasVideo: video != nil))
        if let info = state.info {
            let name = info.display?.name ?? "?"
            screenLog.notice("Pantalla \(name, privacy: .public) \(info.width)x\(info.height), control: \(info.canControl)")
        } else if let error = state.errorMessage {
            screenLog.error("No empezó: \(error, privacy: .public)")
        }
    }

    private func resize(to size: CGSize) {
        if state.isBigResize(toHeight: size.height) {
            withAnimation(.easeOut(duration: 0.25)) { _ = store.send(.resize(width: size.width, height: size.height)) }
        } else {
            store.send(.resize(width: size.width, height: size.height))
        }
    }

    // MARK: - Mouse

    private var touchHandler: TouchSurface.Handler {
        TouchSurface.Handler(
            tap: { store.send(.tap(x: $0.x, y: $0.y)) },
            doubleTap: { store.send(.doubleTap(x: $0.x, y: $0.y)) },
            longPress: { store.send(.longPress(x: $0.x, y: $0.y)) },
            isZoomed: { store.state.viewport.isZoomed },
            pan: { store.send(.pan(dx: $0.width, dy: $0.height)) },
            drag: { phase, point in store.send(.drag(phase, x: point.x, y: point.y)) },
            scroll: { delta, point in store.send(.scroll(dx: delta.width, dy: delta.height, x: point.x, y: point.y)) },
            zoom: { factor, anchor, pan in
                store.send(.zoom(factor: factor, anchorX: anchor.x, anchorY: anchor.y, panX: pan.width, panY: pan.height))
            }
        )
    }
}
