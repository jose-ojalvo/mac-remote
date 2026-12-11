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

    /// The screen view is open and the sound was turned on from it.
    func hearingInTheScreen() async -> Store<AudioState, AudioIntent> {
        let store = makeStore()
        store.send(.screenOpened)
        await store.perform(.toggleHearing)
        return store
    }

    @Test func theScreenViewTogglesTheSameAudio() async {
        let store = makeStore()
        store.send(.screenOpened)
        #expect(store.state.screenOpen)
        #expect(store.state.screenStreaming)
        #expect(floating.calls.isEmpty)
        await store.perform(.toggleHearing)
        await store.perform(.toggleTalking)
        #expect(store.state.hearing && store.state.talking)
        #expect(audio.calls == ["hear true", "talk true"])
        // With audio, it may when the app goes to the background.
        #expect(floating.calls.last == "automatic true")
        #expect(store.state.summary == "Oyendo el Mac y con el micrófono")
        await store.perform(.toggleHearing)
        #expect(store.state.summary == "Micrófono encendido")
        await store.perform(.toggleTalking)
        #expect(store.state.summary.isEmpty)
        #expect(floating.calls.last == "automatic false")
        await store.perform(.toggleHearing)
        #expect(store.state.summary == "Oyendo el Mac")
    }

    @Test func leavingWithAudioOnFloatsTheScreen() async {
        let store = await hearingInTheScreen()
        store.send(.screenClosed)
        #expect(!store.state.screenOpen)
        #expect(store.state.pictureInPicture == .starting)
        #expect(store.state.askedForPictureInPicture)
        #expect(floating.calls.last == "start")
        // The video keeps coming, and so does the sound.
        #expect(screen.stops == 0)
        #expect(audio.calls == ["hear true"])
        store.send(.pictureInPicture(.started))
        #expect(store.state.pictureInPicture == .on)
    }

    @Test func leavingWithAudioOffStopsTheScreen() {
        let store = makeStore()
        store.send(.screenOpened)
        store.send(.screenClosed)
        #expect(store.state.pictureInPicture == .off)
        #expect(!store.state.askedForPictureInPicture)
        #expect(!floating.calls.contains("start"))
        #expect(screen.stops == 1)
    }

    @Test func iOSFloatingItByItselfIsNotAskedAgain() async {
        let store = await hearingInTheScreen()
        // The app went to the background: iOS floated it before the view closed.
        store.send(.pictureInPicture(.started))
        store.send(.screenClosed)
        #expect(!floating.calls.contains("start"))
        #expect(store.state.pictureInPicture == .on)
        #expect(screen.stops == 0)
    }

    @Test func ifItCannotFloatTheScreenStops() async {
        let store = await hearingInTheScreen()
        store.send(.screenClosed)
        store.send(.pictureInPicture(.failed))
        #expect(store.state.pictureInPicture == .off)
        #expect(screen.stops == 1)
        #expect(!store.state.screenStreaming)
        // The sound goes on.
        #expect(store.state.hearing)
    }

    @Test func closingTheFloatingWindowStopsTheScreen() async {
        let store = await hearingInTheScreen()
        store.send(.screenClosed)
        store.send(.pictureInPicture(.started))
        store.send(.pictureInPicture(.stopped))
        #expect(store.state.pictureInPicture == .off)
        #expect(screen.stops == 1)
        #expect(store.state.hearing)
    }

    @Test func restoringReopensTheScreenView() async {
        let store = await hearingInTheScreen()
        store.send(.screenClosed)
        store.send(.pictureInPicture(.started))
        store.send(.pictureInPicture(.restore))
        #expect(store.state.reopenScreen)
        // iOS stops the floating window right after: the video stays for the view on its way.
        store.send(.pictureInPicture(.stopped))
        #expect(screen.stops == 0)
        store.send(.screenOpened)
        #expect(!store.state.reopenScreen)
        #expect(!store.state.askedForPictureInPicture)
        #expect(store.state.screenOpen)
    }

    @Test func openingTheScreenViewClosesTheFloatingWindow() async {
        let store = await hearingInTheScreen()
        store.send(.screenClosed)
        store.send(.pictureInPicture(.started))
        floating.calls = []
        store.send(.screenOpened)
        #expect(floating.calls == ["stop"])
        store.send(.pictureInPicture(.stopped))
        #expect(screen.stops == 0)
    }

    @Test func turningTheAudioOffClosesTheFloatingWindow() async {
        let store = await hearingInTheScreen()
        store.send(.screenClosed)
        store.send(.pictureInPicture(.started))
        floating.calls = []
        await store.perform(.toggleHearing)
        #expect(floating.calls == ["automatic false", "stop"])
        store.send(.pictureInPicture(.stopped))
        #expect(screen.stops == 1)
    }

    @Test func theMacStoppingItsSoundClosesTheFloatingWindow() async {
        let store = await hearingInTheScreen()
        store.send(.screenClosed)
        store.send(.pictureInPicture(.started))
        floating.calls = []
        store.send(.update(.macSoundStopped(reason: "El Mac dejó de enviar el sonido.")))
        #expect(floating.calls == ["automatic false", "stop"])
        // With the view open, the same news only disarms the automatic float.
        let other = await hearingInTheScreen()
        floating.calls = []
        other.send(.update(.macSoundStopped(reason: "El Mac dejó de enviar el sonido.")))
        #expect(floating.calls == ["automatic false"])
    }

    @Test func afterAReconnectionTheFloatingScreenIsAskedForAgain() async {
        let store = await hearingInTheScreen()
        await store.perform(.update(.phase(.connected)))
        #expect(screen.started.isEmpty)
        store.send(.screenClosed)
        store.send(.pictureInPicture(.started))
        await store.perform(.update(.phase(.connected)))
        #expect(screen.started == [nil])
    }

    @Test func fromTheDashboardTheFloatingScreenStartsTheStream() async {
        let store = makeStore()
        // Sound on from the dashboard (the screen view isn't open): iOS may float the screen.
        await store.perform(.toggleHearing)
        #expect(floating.calls == ["automatic true"])
        #expect(!store.state.screenStreaming)
        // The app went to the background and iOS floated it: the Mac starts sending its screen.
        await store.perform(.pictureInPicture(.started))
        #expect(store.state.pictureInPicture == .on)
        #expect(store.state.screenStreaming)
        #expect(screen.started == [nil])
        // Only once.
        await store.perform(.pictureInPicture(.started))
        #expect(screen.started == [nil])
        store.send(.pictureInPicture(.stopped))
        #expect(screen.stops == 1)
        // With nothing streaming, there's nothing to stop.
        store.send(.pictureInPicture(.failed))
        #expect(screen.stops == 1)
    }

    @Test func eventsFromTheFloatingWindowArrive() async {
        let store = await hearingInTheScreen()
        store.send(.start)
        #expect(await eventually { floating.isListening && mac.isListening })
        store.send(.screenClosed)
        floating.push(.started)
        #expect(await eventually { store.state.pictureInPicture == .on })
        store.cancelAll()
    }
}
