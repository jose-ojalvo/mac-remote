@testable import PhoneCore
import RemoteKit
import Testing

@MainActor
@Suite("Screen")
struct ScreenTests {
    let mac = FakeMac()
    let screen = FakeScreen()

    func makeStore(sleep: @escaping Sleep = forever) -> Store<ScreenState, ScreenIntent> {
        Store(ScreenState(phase: .connected, linkGeneration: 1), reduce: ScreenFeature(mac: mac, screen: screen, sleep: sleep).reduce)
    }

    /// A 1000×625 view showing a 16:10 Mac, already started and controllable.
    func startedStore(sleep: @escaping Sleep = forever) async -> Store<ScreenState, ScreenIntent> {
        let store = makeStore(sleep: sleep)
        store.send(.resize(width: 1000, height: 625))
        await store.perform(.startSession(hasVideo: true))
        return store
    }

    // MARK: - Session

    @Test func startsOnTheChosenDisplay() async {
        let store = await startedStore()
        #expect(screen.started == [nil])
        #expect(store.state.info == .twoDisplays)
        #expect(store.state.chosenDisplay == 1)
        #expect(store.state.canControl)
        #expect(!store.state.isViewOnly)
        #expect(store.state.canChooseDisplay)
        #expect(store.state.displayName == "Pantalla integrada")
        #expect(!store.state.showingPermissions)

        store.send(.firstFrame)
        #expect(store.state.hasFrame)
        // A new connection starts again on the same display, and waits for its first frame.
        await store.perform(.startSession(hasVideo: true))
        #expect(screen.started == [nil, 1])
        #expect(!store.state.hasFrame)
    }

    @Test func withoutAConnectionNothingStarts() async {
        let store = Store(ScreenState(phase: .connecting, linkGeneration: 3), reduce: ScreenFeature(mac: mac, screen: screen).reduce)
        #expect(store.state.sessionKey == ScreenState.SessionKey(generation: 3, connected: false))
        await store.perform(.startSession(hasVideo: true))
        #expect(screen.started.isEmpty)
        store.send(.update(.phase(.connected)))
        await store.perform(.startSession(hasVideo: false))
        #expect(screen.started.isEmpty)
        #expect(store.state.sessionKey.connected)
    }

    @Test func viewOnlyOffersThePermissionsGuideOnce() async {
        screen.startResult = .success(ScreenInfo(width: 1280, height: 800, canControl: false))
        let store = await startedStore()
        #expect(store.state.isViewOnly)
        #expect(store.state.missingPermissions)
        #expect(store.state.showingPermissions)
        #expect(store.state.displayName == "Pantalla")
        store.send(.showPermissions(false))
        await store.perform(.startSession(hasVideo: true))
        #expect(!store.state.showingPermissions)
        store.send(.permissionsReady)
        #expect(!store.state.missingPermissions)
        // Without control, input isn't sent.
        store.send(.tap(x: 500, y: 300))
        #expect(screen.events.isEmpty)
    }

    @Test func aFailedStartChecksScreenRecording() async {
        screen.startResult = .failure(FakeError("Sin permiso de grabación"))
        screen.permissions = .success(ScreenPermissions(screenRecording: false, accessibility: true))
        let store = await startedStore()
        #expect(store.state.errorMessage == "Sin permiso de grabación")
        #expect(store.state.missingPermissions)
        #expect(store.state.showingPermissions)
        // Trying again clears the error.
        screen.startResult = .success(.twoDisplays)
        await store.perform(.startSession(hasVideo: true))
        #expect(store.state.errorMessage == nil)
    }

    @Test func aFailedStartWithPermissionsJustShowsTheError() async {
        screen.startResult = .failure(FakeError("El Mac no ha respondido a tiempo."))
        let store = await startedStore()
        #expect(store.state.errorMessage == "El Mac no ha respondido a tiempo.")
        #expect(!store.state.missingPermissions)
    }

    @Test func followsTheMac() async {
        let store = makeStore()
        store.send(.start)
        #expect(await eventually { mac.isListening })
        mac.push(.link(generation: 2))
        mac.push(.screenStopped(reason: "Se ha bloqueado el Mac"))
        mac.push(.copiedFromMac("  hola\nmundo  "))
        #expect(await eventually { store.state.copied != nil })
        #expect(store.state.linkGeneration == 2)
        #expect(store.state.errorMessage == "Se ha bloqueado el Mac")
        #expect(store.state.copied == "hola mundo")

        var info = ScreenInfo.twoDisplays
        info.displayID = 2
        mac.push(.screenChanged(info, note: "Tapa cerrada: se muestra el monitor."))
        #expect(await eventually { store.state.notice != nil })
        #expect(store.state.chosenDisplay == 2)
        #expect(store.state.notice == "Tapa cerrada: se muestra el monitor.")
        mac.push(.screenChanged(.twoDisplays, note: nil))
        mac.push(.status(.sample()))
        #expect(await eventually { store.state.chosenDisplay == 1 })
        // Closing the view doesn't stop the screen by itself: the session decides (AudioFeature).
        #expect(screen.stops == 0)
        store.cancelAll()
    }

    @Test func noticesAndHintsGoAway() async {
        let store = makeStore(sleep: noWait)
        store.send(.start)
        #expect(await eventually { !store.state.showHint })
        store.cancelAll()
        await store.perform(.showNotice("Aviso"))
        #expect(store.state.notice == nil)
        await store.perform(.update(.copiedFromMac(String(repeating: "a", count: 50))))
        #expect(store.state.copied == nil)
        var state = ScreenState(phase: .connected, linkGeneration: 0)
        state.copied = "b"
        state.notice = "c"
        let feature = ScreenFeature(mac: mac, screen: screen)
        _ = feature.reduce(&state, .copiedExpired("a"))
        _ = feature.reduce(&state, .noticeExpired("a"))
        #expect(state.copied == "b")
        #expect(state.notice == "c")
    }

    @Test func longCopiesArePreviewed() {
        #expect(ScreenState.preview(of: String(repeating: "x", count: 41)) == String(repeating: "x", count: 40) + "…")
        #expect(ScreenState.preview(of: String(repeating: "x", count: 40)) == String(repeating: "x", count: 40))
    }

    // MARK: - Displays

    @Test func switchingDisplays() async {
        let store = await startedStore()
        let other = ScreenInfo.twoDisplays.displays[1]
        let switching = store.send(.chooseDisplay(other))
        #expect(store.state.switching)
        // While switching, or for the display already shown, nothing more is asked.
        store.send(.chooseDisplay(other))
        await switching.value
        #expect(screen.started == [nil, 2])
        #expect(!store.state.switching)
        #expect(store.state.chosenDisplay == 2)
        await store.perform(.chooseDisplay(other))
        #expect(screen.started == [nil, 2])

        screen.startResult = .failure(FakeError("Esa pantalla ya no está"))
        await store.perform(.chooseDisplay(ScreenInfo.twoDisplays.displays[0]))
        #expect(store.state.errorMessage == "Esa pantalla ya no está")
        #expect(!store.state.switching)
    }

    // MARK: - Geometry and touch

    @Test func touchesBecomeClicksOnTheMac() async {
        let store = await startedStore()
        store.send(.tap(x: 500, y: 312.5))
        store.send(.doubleTap(x: 0, y: 0))
        store.send(.longPress(x: 1000, y: 625))
        #expect(screen.events == [
            .click(.left, x: 0.5, y: 0.5, count: 1),
            .click(.left, x: 0, y: 0, count: 2),
            .click(.right, x: 1, y: 1, count: 1)
        ])
        #expect(store.state.focusPoint == ScreenState.MacPoint(x: 0, y: 0))
    }

    @Test func dragsKeepTheirOrder() async {
        let store = await startedStore()
        store.send(.drag(.began, x: 0, y: 0))
        store.send(.drag(.changed, x: 500, y: 312.5))
        store.send(.drag(.ended, x: 2000, y: 2000))
        #expect(screen.events == [.down(.left, x: 0, y: 0), .move(x: 0.5, y: 0.5), .up(.left, x: 1, y: 1)])
    }

    @Test func scrollIsScaledToTheMacScreen() async {
        let store = await startedStore()
        // 1000 Mac pixels / 2 over 625 view points.
        store.send(.scroll(dx: 0, dy: 10, x: 500, y: 312.5))
        #expect(screen.events == [.scroll(dx: 0, dy: 8, x: 0.5, y: 0.5)])
        var state = ScreenState(phase: .connected, linkGeneration: 0)
        #expect(state.scrollFactor() == 1)
        state.viewport = ScreenViewport(viewWidth: 400, viewHeight: 250, aspectRatio: 1.6)
        #expect(state.scrollFactor() == 800.0 / 2 / 250)
    }

    @Test func zoomIsClampedAndExplainedOnce() async {
        let store = await startedStore()
        store.send(.zoom(factor: 0.5, anchorX: 500, anchorY: 300, panX: 0, panY: 0))
        #expect(store.state.viewport.zoom == 1)
        #expect(store.state.notice == nil)
        store.send(.zoom(factor: 100, anchorX: 500, anchorY: 300, panX: 0, panY: 0))
        #expect(store.state.viewport.zoom == ScreenViewport.maxZoom)
        #expect(store.state.zoomLabel == "5.0×")
        #expect(store.state.explainedZoom)
        #expect(store.state.notice?.hasPrefix("Con zoom") == true)
        store.send(.showNotice("otra"))
        store.send(.zoom(factor: 0.9, anchorX: 500, anchorY: 300, panX: 0, panY: 0))
        #expect(store.state.notice == "otra")
        store.send(.resetZoom)
        #expect(!store.state.viewport.isZoomed)
        store.cancelAll()
    }

    @Test func panningStopsAtTheEdges() async {
        let store = await startedStore()
        store.send(.zoom(factor: 2, anchorX: 500, anchorY: 312.5, panX: 0, panY: 0))
        store.send(.pan(dx: 10_000, dy: 10_000))
        let rect = store.state.viewport.contentRect
        // The screen's top-left corner can't come further in than the view's.
        #expect(rect.x == 0)
        #expect(rect.y == 0)
        store.cancelAll()
    }

    @Test func resizingKeepsTheTouchedPointInView() async {
        let store = await startedStore()
        #expect(!store.state.isBigResize(toHeight: 600))
        #expect(store.state.isBigResize(toHeight: 300))
        #expect(!ScreenState(phase: .idle, linkGeneration: 0).isBigResize(toHeight: 300))
        store.send(.zoom(factor: 3, anchorX: 500, anchorY: 312.5, panX: 0, panY: 0))
        store.send(.tap(x: 500, y: 312.5))
        store.send(.resize(width: 1000, height: 300))
        let rect = store.state.viewport.contentRect
        // The touched point (the Mac's centre) is now in the middle of the smaller view.
        #expect(abs(rect.x + 0.5 * rect.width - 500) < 0.001)
        #expect(abs(rect.y + 0.5 * rect.height - 150) < 0.001)
        store.cancelAll()
    }

    // MARK: - Keyboard

    @Test func modifiersApplyToOneKey() async {
        let store = await startedStore()
        store.send(.toggleKeyboard)
        #expect(store.state.keyboardOn)
        store.send(.toggleModifier(.shift))
        store.send(.toggleModifier(.command))
        store.send(.toggleModifier(.shift))
        store.send(.toggleModifier(.shift))
        store.send(.typed("C"))
        store.send(.typed("c"))
        store.send(.toggleModifier(.option))
        store.send(.typed("ñ"))
        store.send(.typed("\n"))
        store.send(.deleteBackward)
        store.send(.key(.escape))
        #expect(screen.events == [
            .key(.character("c"), modifiers: [.command, .shift]),
            .text("c"),
            .text("ñ"),
            .key(.returnKey, modifiers: []),
            .key(.delete, modifiers: []),
            .key(.escape, modifiers: [])
        ])
        #expect(store.state.modifiers.isEmpty)
        store.send(.setKeyboard(false))
        #expect(!store.state.keyboardOn)
    }

    @Test func pastingGoesToTheMac() async {
        let store = await startedStore()
        await store.perform(.paste([]))
        await store.perform(.paste([""]))
        await store.perform(.paste(["hola"]))
        #expect(screen.pasted == ["hola"])
        screen.pasteError = FakeError("Es demasiado texto para pegarlo de una vez (máximo 64 KB).")
        store.send(.paste(["mucho"]))
        #expect(await eventually { store.state.notice != nil })
        #expect(store.state.notice == "Es demasiado texto para pegarlo de una vez (máximo 64 KB).")
        store.cancelAll()
    }
}
