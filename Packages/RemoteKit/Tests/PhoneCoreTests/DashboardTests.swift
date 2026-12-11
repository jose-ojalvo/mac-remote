@testable import PhoneCore
import RemoteKit
import Testing

@MainActor
@Suite("Dashboard")
struct DashboardTests {
    let mac = FakeMac()
    let action = QuickAction(id: "backup", title: "Copia", symbol: "externaldrive", confirm: false)
    let risky = QuickAction(id: "purge", title: "Purgar", symbol: "trash", confirm: true)

    func makeStore(sleep: @escaping Sleep = noWait) -> Store<DashboardState, DashboardIntent> {
        Store(DashboardState(mac: .sample), reduce: DashboardFeature(mac: mac, sleep: sleep).reduce)
    }

    @Test func followsTheConnection() async {
        let store = makeStore()
        #expect(store.state.title == "MacBook de Ana")
        store.send(.start)
        #expect(await eventually { store.state.phase == .connected })
        mac.push(.phase(.macOffline))
        mac.push(.status(.sample()))
        mac.push(.actions([action]))
        mac.push(.link(generation: 2))
        #expect(await eventually { store.state.actions == [action] })
        #expect(store.state.phase == .macOffline)
        #expect(!store.state.isConnected)
        #expect(store.state.title == "ana-mbp")
        mac.finishUpdates()
        await store.settle()
    }

    @Test func refreshAsksTheMac() async {
        let store = makeStore()
        await store.perform(.refresh)
        #expect(mac.refreshes == 1)
    }

    @Test func runningAnActionShowsItsResult() async {
        let store = makeStore()
        store.send(.update(.actions([action])))
        let running = store.send(.actionTapped(action))
        #expect(store.state.runningAction == "backup")
        await running.value
        #expect(mac.ran == ["backup"])
        #expect(store.state.runningAction == nil)
        #expect(store.state.result == .done("a"))
        #expect(store.state.resultTitle == nil)
        store.send(.dismissResult)
        #expect(store.state.result == nil)
        #expect(store.state.resultTitle == nil)
    }

    @Test func resultTitleComesFromTheAction() async {
        let store = makeStore()
        mac.actionResult = .success(.done("backup"))
        store.send(.update(.actions([action])))
        await store.perform(.run(action))
        #expect(store.state.resultTitle == "Copia")
    }

    @Test func aFailedActionExplainsWhy() async {
        mac.actionResult = .failure(FakeError("Sin conexión"))
        let store = makeStore()
        await store.perform(.run(action))
        #expect(store.state.runningAction == nil)
        #expect(store.state.errorMessage == "Sin conexión")
        store.send(.dismissError)
        #expect(store.state.errorMessage == nil)
    }

    @Test func actionsThatAskFirst() async {
        let store = makeStore()
        store.send(.actionTapped(risky))
        let confirmation = store.state.confirmation
        #expect(confirmation?.source == "action.purge")
        #expect(confirmation?.title == "Purgar")
        #expect(confirmation?.message == "Se ejecutará en el Mac.")
        #expect(confirmation?.buttonTitle == "Ejecutar")
        #expect(mac.ran.isEmpty)
        store.send(.dismissConfirmation)
        #expect(store.state.confirmation == nil)

        store.send(.actionTapped(risky))
        guard let pending = store.state.confirmation else { return }
        await store.perform(.confirmed(pending))
        #expect(store.state.confirmation == nil)
        #expect(mac.ran == ["purge"])
    }

    @Test func restartAsksWithTheFileVaultWarning() async {
        let store = makeStore()
        store.send(.update(.status(.sample(fileVault: true))))
        store.send(.restartTapped)
        #expect(store.state.confirmation?.source == "system.restart")
        #expect(store.state.confirmation?.message == DashboardText.restartWarning(fileVault: true))
        guard let pending = store.state.confirmation else { return }
        await store.perform(.confirmed(pending))
        #expect(mac.commands == [.restart])
        // The notice went away after its few seconds.
        #expect(store.state.notice == nil)
    }

    @Test func systemCommandsShowANotice() {
        var state = DashboardState(mac: .sample)
        let feature = DashboardFeature(mac: mac, sleep: noWait)
        _ = feature.reduce(&state, .performed(nil, done: "Pantalla bloqueada"))
        #expect(state.notice == "Pantalla bloqueada")
        _ = feature.reduce(&state, .noticeExpired("otra"))
        #expect(state.notice == "Pantalla bloqueada")
        _ = feature.reduce(&state, .noticeExpired("Pantalla bloqueada"))
        #expect(state.notice == nil)
        _ = feature.reduce(&state, .performed(.sample(keepAwake: true), done: nil))
        #expect(state.status?.keepAwake == true)
        #expect(state.notice == nil)
    }

    @Test func systemCommandsReachTheMac() async {
        let store = makeStore()
        await store.perform(.lockScreen)
        await store.perform(.sleepDisplay)
        await store.perform(.setKeepAwake(true))
        await store.perform(.setLidClosedMode(false))
        #expect(mac.commands == [.lockScreen, .sleepDisplay, .keepAwake(true), .lidClosedMode(false)])
        #expect(PowerCommand.lockScreen.request == .lockScreen)
        #expect(PowerCommand.sleepDisplay.request == .sleepDisplay)
        #expect(PowerCommand.restart.request == .restart)
        #expect(PowerCommand.keepAwake(true).request == .setKeepAwake(true))
        #expect(PowerCommand.lidClosedMode(false).request == .setLidClosedMode(false))
    }

    @Test func lidClosedModeAsksBeforeTurningOn() async {
        let store = makeStore()
        store.send(.setLidClosedMode(true))
        #expect(store.state.confirmation?.source == "lidClosed")
        #expect(store.state.confirmation?.buttonTitle == "Activar")
        #expect(mac.commands.isEmpty)
        guard let pending = store.state.confirmation else { return }
        await store.perform(.confirmed(pending))
        #expect(mac.commands == [.lidClosedMode(true)])
    }

    @Test func aFailedCommandShowsTheError() async {
        mac.commandError = FakeError("El Mac no ha respondido a tiempo.")
        let store = makeStore()
        await store.perform(.lockScreen)
        #expect(store.state.errorMessage == "El Mac no ha respondido a tiempo.")
        #expect(store.state.notice == nil)
    }

    @Test func navigation() {
        let store = makeStore()
        store.send(.openTool(.disk))
        #expect(store.state.toolSheet == .disk)
        store.send(.openTool(nil))
        #expect(store.state.toolSheet == nil)
        store.send(.showScreen(true))
        #expect(store.state.showingScreen)
        store.send(.askToForget(true))
        #expect(store.state.confirmingForget)
        store.send(.askToForget(false))
        #expect(!store.state.confirmingForget)
    }
}
