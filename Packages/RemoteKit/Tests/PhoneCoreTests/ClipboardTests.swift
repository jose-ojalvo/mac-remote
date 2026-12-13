import Foundation
@testable import PhoneCore
import RemoteKit
import Testing

@MainActor
final class FakeHistoryStorage: ClipboardHistoryStoring {
    var stored: [ClipboardItem] = []
    var saves = 0

    func load() -> [ClipboardItem] { stored }

    func save(_ items: [ClipboardItem]) {
        stored = items
        saves += 1
    }
}

@MainActor
final class FakePhoneClipboard: PhoneClipboard {
    var copied: [String] = []
    func copy(_ text: String) { copied.append(text) }
}

@Suite("Clipboard history rules")
struct ClipboardHistoryTests {
    let date = Date(timeIntervalSince1970: 1000)

    @Test func newestFirstAndRepeatsMoveToTheTop() {
        var history = ClipboardHistory()
        let added = [
            history.add("uno", from: .mac, at: date),
            history.add("dos", from: .iPhone, at: date)
        ]
        let firstID = history.items[1].id
        let moved = history.add("uno", from: .iPhone, at: date.addingTimeInterval(5))
        #expect(added == [true, true] && moved)
        #expect(history.items.map(\.text) == ["uno", "dos"])
        // The same entry, moved up, keeping its id; origin and date are the latest copy's.
        #expect(history.items[0].id == firstID)
        #expect(history.items[0].origin == .iPhone)
        #expect(history.items[0].date == date.addingTimeInterval(5))
    }

    @Test func ignoresEmptyAndTooBigTexts() {
        var history = ClipboardHistory()
        let added = [
            history.add("", from: .mac, at: date),
            history.add("  \n ", from: .mac, at: date),
            history.add(String(repeating: "a", count: Clipboard.maxBytes + 1), from: .mac, at: date)
        ]
        #expect(added == [false, false, false])
        #expect(history.isEmpty)
    }

    @Test func keepsOnlyTheMostRecentUnpinned() {
        var history = ClipboardHistory()
        history.add("fijado", from: .mac, at: date)
        history.togglePin(history.items[0].id)
        for index in 0 ..< ClipboardHistory.limit + 5 {
            history.add("texto \(index)", from: .mac, at: date)
        }
        #expect(history.recent.count == ClipboardHistory.limit)
        #expect(history.recent.first?.text == "texto \(ClipboardHistory.limit + 4)")
        #expect(history.recent.last?.text == "texto 5")
        #expect(history.pinned.map(\.text) == ["fijado"])
    }

    @Test func unpinningTrimsAgain() {
        let items = (0 ..< ClipboardHistory.limit + 1).map { index in
            ClipboardItem(text: "\(index)", origin: .mac, date: date, pinned: index == ClipboardHistory.limit)
        }
        var history = ClipboardHistory(items)
        #expect(history.items.count == ClipboardHistory.limit + 1)
        history.togglePin(history.items[ClipboardHistory.limit].id)
        #expect(history.items.count == ClipboardHistory.limit)
        #expect(history.pinned.isEmpty)
    }

    @Test func clearKeepsThePinned() {
        var history = ClipboardHistory()
        history.add("a", from: .mac, at: date)
        history.add("b", from: .mac, at: date)
        let pinned = history.items[1].id
        history.togglePin(pinned)
        history.togglePin(UUID())
        history.clear()
        #expect(history.items.map(\.text) == ["a"])
        history.remove(pinned)
        #expect(history.isEmpty)
        #expect(history.item(pinned) == nil)
    }

    @Test func itemsSurviveEncoding() throws {
        var history = ClipboardHistory()
        history.add("hola", from: .iPhone, at: date)
        history.togglePin(history.items[0].id)
        let data = try JSONEncoder().encode(history.items)
        #expect(try JSONDecoder().decode([ClipboardItem].self, from: data) == history.items)
    }
}

@MainActor
@Suite("Clipboard history")
struct ClipboardTests {
    let mac = FakeMac()
    let screen = FakeScreen()
    let storage = FakeHistoryStorage()
    let phone = FakePhoneClipboard()
    let date = Date(timeIntervalSince1970: 1000)

    func makeStore(_ items: [ClipboardItem] = []) -> Store<ClipboardState, ClipboardIntent> {
        let date = date
        let feature = ClipboardFeature(mac: mac, screen: screen, storage: storage, phone: phone) { date }
        return Store(ClipboardState(history: ClipboardHistory(items)), reduce: feature.reduce)
    }

    @Test func recordsWhatIsCopiedOnTheMac() async {
        let store = makeStore()
        store.send(.start)
        while !mac.isListening { await Task.yield() }
        mac.push(.copiedFromMac("del Mac"))
        mac.push(.phase(.connected))
        while store.state.history.isEmpty { await Task.yield() }
        #expect(store.state.history.items.map(\.text) == ["del Mac"])
        #expect(store.state.history.items[0].origin == .mac)
        #expect(store.state.history.items[0].date == date)
        #expect(storage.stored == store.state.history.items)
        store.cancelAll()
    }

    @Test func recordsWhatTheIPhonePastes() {
        let store = makeStore()
        store.send(.pastedFromPhone(["del iPhone", "otro"]))
        store.send(.pastedFromPhone([]))
        store.send(.pastedFromPhone([" "]))
        #expect(store.state.history.items.map(\.text) == ["del iPhone"])
        #expect(store.state.history.items[0].origin == .iPhone)
        #expect(storage.saves == 1)
    }

    @Test func pastingAnItemPastesOnTheMacAndMovesItUp() async {
        let items = [
            ClipboardItem(text: "nuevo", origin: .iPhone, date: date),
            ClipboardItem(text: "viejo", origin: .mac, date: date.addingTimeInterval(-60))
        ]
        let store = makeStore(items)
        store.send(.show(true))
        await store.perform(.pasteOnMac(items[1].id))
        #expect(screen.pasted == ["viejo"])
        #expect(!store.state.showing)
        #expect(store.state.history.items.map(\.text) == ["viejo", "nuevo"])
        #expect(store.state.history.items[0].origin == .mac)
        await store.perform(.pasteOnMac(UUID()))
        #expect(screen.pasted == ["viejo"])
    }

    @Test func aFailedPasteReopensTheHistoryWithTheReason() async {
        let item = ClipboardItem(text: "texto", origin: .mac, date: date)
        let store = makeStore([item])
        screen.pasteError = FakeError("Abre la pantalla del Mac para pegar en él.")
        await store.perform(.pasteOnMac(item.id))
        #expect(store.state.showing)
        #expect(store.state.problem == "Abre la pantalla del Mac para pegar en él.")
        store.send(.show(false))
        #expect(store.state.problem == nil)
    }

    @Test func copiesAnItemToTheIPhone() {
        let items = [
            ClipboardItem(text: "a", origin: .mac, date: date),
            ClipboardItem(text: "b", origin: .mac, date: date)
        ]
        let store = makeStore(items)
        store.send(.copyToPhone(items[1].id))
        store.send(.copyToPhone(UUID()))
        #expect(phone.copied == ["b"])
        #expect(store.state.history.items.map(\.text) == ["b", "a"])
    }

    @Test func pinRemoveAndClearAreSaved() {
        let items = [
            ClipboardItem(text: "a", origin: .mac, date: date),
            ClipboardItem(text: "b", origin: .mac, date: date),
            ClipboardItem(text: "c", origin: .mac, date: date)
        ]
        let store = makeStore(items)
        store.send(.togglePin(items[0].id))
        #expect(storage.stored.first?.pinned == true)
        store.send(.remove(items[1].id))
        #expect(storage.stored.map(\.text) == ["a", "c"])
        store.send(.clear)
        #expect(storage.stored.map(\.text) == ["a"])
        #expect(store.state.history.pinned.map(\.text) == ["a"])
        #expect(storage.saves == 3)
    }
}
