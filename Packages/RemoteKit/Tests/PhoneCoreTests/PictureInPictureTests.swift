@testable import PhoneCore
import RemoteKit
import Testing

/// The screen view's audio buttons and the floating window (Picture in Picture).
@MainActor
@Suite("Picture in Picture")
struct PictureInPictureTests {
    let mac = FakeMac()
    let audio = FakeAudio()
    let screen = FakeScreen()
    let floating = FakePictureInPicture()

    func makeStore() -> Store<AudioState, AudioIntent> {
        Store(AudioState(), reduce: AudioFeature(mac: mac, audio: audio, screen: screen, pictureInPicture: floating).reduce)
    }

    /// The screen view is open (its video coming).
    func inTheScreen() -> Store<AudioState, AudioIntent> {
        let store = makeStore()
        store.send(.screenOpened)
        return store
    }

    /// The app left from the screen view and iOS floated the screen; the lock closed the view.
    func floatingAfterLeaving() -> Store<AudioState, AudioIntent> {
        let store = inTheScreen()
        store.send(.appActive(false))
        store.send(.pictureInPicture(.started))
        store.send(.screenClosed)
        return store
    }

    @Test func theScreenViewTogglesTheSameAudio() async {
        let store = inTheScreen()
        #expect(store.state.screenOpen)
        #expect(store.state.screenStreaming)
        await store.perform(.toggleHearing)
        await store.perform(.toggleTalking)
        #expect(store.state.hearing && store.state.talking)
        #expect(audio.calls == ["hear true", "talk true"])
        #expect(store.state.summary == "Oyendo el Mac y con el micrófono")
        await store.perform(.toggleHearing)
        #expect(store.state.summary == "Micrófono encendido")
        await store.perform(.toggleTalking)
        #expect(store.state.summary.isEmpty)
        await store.perform(.toggleHearing)
        #expect(store.state.summary == "Oyendo el Mac")
        // Audio has nothing to do with the floating window.
        #expect(floating.calls == ["automatic true"])
    }

    @Test func onlyTheScreenViewLetsIOSFloatTheScreen() async {
        let store = makeStore()
        // Sound on from the dashboard: no video, no floating window.
        await store.perform(.toggleHearing)
        #expect(floating.calls.isEmpty)
        #expect(store.state.needsConnection)
        // The screen view, with or without audio, lets iOS float it when the app leaves.
        store.send(.screenOpened)
        #expect(floating.calls == ["automatic true"])
    }

    @Test func closingTheScreenViewInsideTheAppStopsTheVideoOnly() async {
        let store = inTheScreen()
        await store.perform(.toggleHearing)
        store.send(.screenClosed)
        #expect(floating.calls == ["automatic true", "automatic false"])
        #expect(store.state.pictureInPicture == .off)
        #expect(!store.state.screenStreaming)
        #expect(screen.stops == 1)
        // The sound goes on.
        #expect(store.state.hearing)
        #expect(audio.calls == ["hear true"])
        // Without video or audio, the lock may drop the connection.
        await store.perform(.toggleHearing)
        #expect(!store.state.needsConnection)
    }

    @Test func leavingTheAppFromTheScreenKeepsTheVideoForTheFloatingWindow() {
        let store = floatingAfterLeaving()
        #expect(store.state.pictureInPicture == .on)
        #expect(store.state.screenStreaming)
        #expect(store.state.needsConnection)
        #expect(screen.stops == 0)
        #expect(!floating.calls.contains("automatic false"))
    }

    @Test func comingBackClosesTheFloatingWindowAndShowsTheScreen() {
        let store = floatingAfterLeaving()
        floating.calls = []
        store.send(.appActive(true))
        // Closed now, without waiting for iOS to tell.
        #expect(floating.calls == ["stop"])
        #expect(store.state.pictureInPicture == .off)
        #expect(store.state.reopenScreen)
        // iOS's late notice doesn't stop the video the screen view is about to show.
        store.send(.pictureInPicture(.stopped))
        #expect(screen.stops == 0)
        store.send(.screenOpened)
        #expect(!store.state.reopenScreen)
        #expect(store.state.screenOpen)
    }

    @Test func comingBackWithoutAFloatingWindowStillShowsTheScreen() {
        let store = inTheScreen()
        store.send(.appActive(false))
        store.send(.screenClosed)
        // iOS couldn't float it: the video stops meanwhile.
        store.send(.pictureInPicture(.failed))
        #expect(screen.stops == 1)
        floating.calls = []
        store.send(.appActive(true))
        #expect(store.state.reopenScreen)
        #expect(floating.calls.isEmpty)
    }

    @Test func comingBackFromTheDashboardChangesNothing() {
        let store = makeStore()
        store.send(.appActive(false))
        store.send(.appActive(true))
        #expect(!store.state.reopenScreen)
        #expect(floating.calls.isEmpty)
        #expect(screen.stops == 0)
    }

    @Test func closingTheFloatingWindowStopsTheVideo() {
        let store = floatingAfterLeaving()
        store.send(.pictureInPicture(.stopped))
        #expect(store.state.pictureInPicture == .off)
        #expect(screen.stops == 1)
        // Nothing left to stop.
        store.send(.pictureInPicture(.failed))
        #expect(screen.stops == 1)
    }

    @Test func restoringReopensTheScreenView() {
        let store = floatingAfterLeaving()
        store.send(.pictureInPicture(.restore))
        #expect(store.state.reopenScreen)
        store.send(.pictureInPicture(.stopped))
        #expect(screen.stops == 0)
        store.send(.screenOpened)
        #expect(!store.state.reopenScreen)
        // Already in the screen view: the button changes nothing.
        store.send(.pictureInPicture(.restore))
        #expect(!store.state.reopenScreen)
    }

    @Test func openingTheScreenViewClosesTheFloatingWindow() {
        let store = floatingAfterLeaving()
        floating.calls = []
        store.send(.screenOpened)
        #expect(floating.calls == ["automatic true", "stop"])
    }

    @Test func afterAReconnectionTheFloatingScreenIsAskedForAgain() async {
        let store = inTheScreen()
        await store.perform(.update(.phase(.connected)))
        #expect(screen.started.isEmpty)
        store.send(.appActive(false))
        store.send(.pictureInPicture(.started))
        store.send(.screenClosed)
        await store.perform(.update(.phase(.connected)))
        #expect(screen.started == [nil])
    }

    @Test func eventsFromTheFloatingWindowArrive() async {
        let store = inTheScreen()
        store.send(.start)
        #expect(await eventually { floating.isListening && mac.isListening })
        floating.push(.started)
        #expect(await eventually { store.state.pictureInPicture == .on })
        store.cancelAll()
    }
}
