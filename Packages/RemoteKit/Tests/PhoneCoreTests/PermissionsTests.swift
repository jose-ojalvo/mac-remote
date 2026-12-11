@testable import PhoneCore
import RemoteKit
import Testing

@MainActor
@Suite("Permissions guide")
struct PermissionsTests {
    let mac = FakeMac()
    let screen = FakeScreen()

    func makeStore() -> Store<PermissionsState, PermissionsIntent> {
        Store(PermissionsState(), reduce: PermissionsFeature(mac: mac, screen: screen, sleep: noWait).reduce)
    }

    @Test func ticksOffWhatTheMacGranted() async {
        screen.permissions = .success(ScreenPermissions(screenRecording: true, accessibility: false))
        let store = makeStore()
        #expect(store.state.title == "Prepara el Mac")
        store.send(.watch)
        #expect(await eventually { store.state.permissions != nil })
        #expect(!store.state.allGranted)
        screen.permissions = .success(ScreenPermissions(screenRecording: true, accessibility: true))
        #expect(await eventually { store.state.allGranted })
        #expect(store.state.title == "El Mac está listo")
        #expect(store.state.subtitle == "Ya puedes ver la pantalla y usar ratón y teclado.")
        store.cancelAll()
    }

    @Test func explainsAConnectionDrop() async {
        screen.permissions = .failure(FakeError("No hay conexión con el Mac."))
        let store = makeStore()
        store.send(.watch)
        #expect(await eventually { store.state.error == "No hay conexión con el Mac." })
        mac.phase = .connecting
        #expect(await eventually { store.state.error == "Esperando a que vuelva la conexión con el Mac…" })
        store.cancelAll()
        await store.settle()
    }

    @Test func opensTheAssistantOnTheMac() async {
        let store = makeStore()
        #expect(store.state.assistantButton == "Abrir el asistente en el Mac")
        #expect(store.state.assistantHint == "Se abrirá en el Mac una ventana que te guía paso a paso.")
        await store.perform(.openAssistant)
        #expect(screen.assistantShown == 1)
        #expect(store.state.assistantOpened)
        #expect(store.state.assistantButton == "Abierto en el Mac")
        #expect(store.state.assistantHint.hasPrefix("Ve al Mac"))

        screen.assistantError = FakeError("Actualiza Mac Remote en el Mac.")
        await store.perform(.openAssistant)
        #expect(store.state.error == "Actualiza Mac Remote en el Mac.")
        store.send(.setShowManual(true))
        #expect(store.state.showManual)
    }
}
