@testable import PhoneCore
import RemoteKit
import Testing

@MainActor
@Suite("Audio")
struct AudioTests {
    let mac = FakeMac()
    let audio = FakeAudio()
    let screen = FakeScreen()
    let floating = FakePictureInPicture()

    func makeStore() -> Store<AudioState, AudioIntent> {
        Store(AudioState(), reduce: AudioFeature(mac: mac, audio: audio, screen: screen, pictureInPicture: floating).reduce)
    }

    @Test func hearingAndTalkingTurnOnAndOff() async {
        let store = makeStore()
        let turningOn = store.send(.toggleHearing)
        #expect(store.state.busy)
        await turningOn.value
        #expect(store.state.hearing)
        #expect(!store.state.busy)
        #expect(store.state.isActive)
        #expect(store.state.route == "Altavoz")
        await store.perform(.toggleTalking)
        await store.perform(.toggleHearing)
        #expect(!store.state.hearing)
        #expect(store.state.talking)
        #expect(audio.calls == ["hear true", "talk true", "hear false"])
    }

    @Test func aFailureToTurnOnIsExplained() async {
        audio.talkingError = FakeError("Mac Remote no tiene permiso para usar el micrófono.")
        let store = makeStore()
        await store.perform(.toggleTalking)
        #expect(!store.state.talking)
        #expect(store.state.problem == "Mac Remote no tiene permiso para usar el micrófono.")
        // The next try clears it.
        audio.talkingError = nil
        await store.perform(.toggleTalking)
        #expect(store.state.problem == nil)
        #expect(store.state.talking)
    }

    @Test func aFailureToTurnOffIsQuiet() async {
        let store = makeStore()
        await store.perform(.toggleHearing)
        audio.hearingError = FakeError("Sin conexión")
        await store.perform(.toggleHearing)
        #expect(!store.state.hearing)
        #expect(store.state.problem == nil)
    }

    @Test func theMacCanStopItsSound() async {
        let store = makeStore()
        await store.perform(.toggleHearing)
        store.send(.start)
        #expect(await eventually { mac.isListening })
        mac.push(.macSoundStopped(reason: "El Mac dejó de enviar el sonido."))
        #expect(await eventually { !store.state.hearing })
        #expect(store.state.problem == "El Mac dejó de enviar el sonido.")
        store.cancelAll()
    }
}
