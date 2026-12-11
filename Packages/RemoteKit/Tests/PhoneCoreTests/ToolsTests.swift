@testable import PhoneCore
import RemoteKit
import Testing

@MainActor
@Suite("Status card details")
struct ToolsTests {
    let mac = FakeMac()
    let startup = Trash(volume: "/", title: "Macintosh HD (arranque)", bytes: 2_000_000)
    let external = Trash(volume: "/Volumes/Datos", title: "Datos", bytes: 0)

    func makeStore(_ kind: ToolSheet) -> Store<ToolsState, ToolsIntent> {
        Store(ToolsState(kind: kind), reduce: ToolsFeature(mac: mac).reduce)
    }

    @Test func loadsEveryPartInOrder() async {
        let store = makeStore(.processes)
        let loading = store.send(.load)
        #expect(store.state.loading)
        await loading.value
        #expect(mac.ranTools == [.cpu, .processes])
        #expect(store.state.results == [.cpu: .done("cpu"), .processes: .done("processes")])
        #expect(!store.state.loading)
        #expect(store.state.trashes.isEmpty)
    }

    @Test func theDiskAlsoListsItsTrashes() async {
        mac.trashList = .success([startup, external, Trash(volume: "/Volumes/Otro", title: "Datos", bytes: 5)])
        let store = makeStore(.disk)
        await store.perform(.load)
        #expect(mac.ranTools == [.diskDetails])
        #expect(store.state.trashes == ["Macintosh HD (arranque)": startup, "Datos": external])
    }

    @Test func theDiskStillShowsIfTheTrashesCantBeListed() async {
        mac.trashList = .failure(FakeError("Sin permiso"))
        let store = makeStore(.disk)
        await store.perform(.load)
        #expect(store.state.results[.diskDetails] != nil)
        #expect(store.state.trashes.isEmpty)
        #expect(store.state.problem == nil)
    }

    @Test func aProblemOnlyShowsWithoutResults() async {
        mac.toolError = FakeError("No hay conexión con el Mac.")
        let store = makeStore(.memory)
        await store.perform(.load)
        #expect(store.state.problem == "No hay conexión con el Mac.")
        #expect(!store.state.loading)

        mac.toolError = nil
        await store.perform(.load)
        #expect(store.state.problem == nil)
        mac.toolError = FakeError("Otra vez")
        await store.perform(.load)
        #expect(store.state.problem == nil)
        #expect(store.state.results.count == 2)
    }

    @Test func emptyingATrashFreesSpaceAndReloads() async {
        mac.trashList = .success([startup])
        mac.emptyResult = .success(TrashEmptied(freed: 2_000_000, remainingItems: 0))
        let store = makeStore(.disk)
        await store.perform(.load)
        store.send(.askToEmpty(startup))
        #expect(store.state.confirming == startup)
        let emptying = store.send(.empty(startup))
        #expect(store.state.confirming == nil)
        #expect(store.state.emptying == "Macintosh HD (arranque)")
        await emptying.value
        #expect(mac.emptied == ["/"])
        #expect(store.state.emptying == nil)
        #expect(store.state.emptied["Macintosh HD (arranque)"] == TrashEmptied(freed: 2_000_000, remainingItems: 0))
        // The sheet and the dashboard were reloaded.
        #expect(mac.ranTools == [.diskDetails, .diskDetails])
        #expect(mac.refreshes == 1)
    }

    @Test func aTrashThatCantBeEmptiedSaysWhy() async {
        mac.emptyResult = .failure(FakeError("Ese disco ya no está conectado al Mac."))
        let store = makeStore(.disk)
        await store.perform(.empty(external))
        #expect(store.state.trashProblems["Datos"] == "Ese disco ya no está conectado al Mac.")
        #expect(store.state.emptied["Datos"] == nil)
        #expect(store.state.emptying == nil)
        #expect(mac.refreshes == 0)
        store.send(.askToEmpty(nil))
        #expect(store.state.confirming == nil)
    }

    @Test func eachCardHasItsParts() {
        #expect(ToolSheet.disk.parts.map(\.tool) == [.diskDetails])
        #expect(ToolSheet.battery.parts == [ToolSheet.Part(tool: .battery, heading: nil)])
        #expect(ToolSheet.memory.parts.last?.heading == "Lo que más memoria usa")
        #expect(ToolSheet.processes.parts.last?.heading == "Lo que más CPU usa")
        #expect(ToolSheet.allTitles == ["Disco", "CPU", "Memoria", "Batería"])
        #expect(ToolSheet.battery.note == nil)
        #expect(ToolSheet.disk.note?.hasPrefix("«Libre»") == true)
        #expect(ToolSheet.memory.note != nil)
        #expect(ToolSheet.processes.note != nil)
        #expect(ToolSheet.disk.id == "disk")
    }
}

extension ToolSheet {
    static var allTitles: [String] { [ToolSheet.disk, .processes, .memory, .battery].map(\.title) }
}
