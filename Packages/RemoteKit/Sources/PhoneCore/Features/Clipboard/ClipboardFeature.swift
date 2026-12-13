import Foundation
import RemoteKit

/// The clipboard history. Owned by the session, so it keeps recording what's copied on the Mac
/// while the screen is open, and is there again the next time it opens.
public struct ClipboardState: Equatable {
    public var history: ClipboardHistory
    /// The history sheet is showing.
    public var showing = false
    /// Why the last paste on the Mac failed.
    public var problem: String?

    public init(history: ClipboardHistory = ClipboardHistory()) {
        self.history = history
    }
}

public enum ClipboardIntent: Equatable {
    case start
    case update(MacUpdate)
    /// The iPhone's clipboard was pasted on the Mac (the paste button).
    case pastedFromPhone([String])
    case show(Bool)
    /// Pastes an item at the Mac's cursor (it moves to the top, like any new copy).
    case pasteOnMac(UUID)
    case pasteFailed(String)
    /// Puts an item on the iPhone's clipboard.
    case copyToPhone(UUID)
    case togglePin(UUID)
    case remove(UUID)
    /// Clears everything except the pinned items.
    case clear
}

public struct ClipboardFeature {
    let mac: MacControlling
    let screen: ScreenControlling
    let storage: ClipboardHistoryStoring
    let phone: PhoneClipboard
    let now: @Sendable () -> Date

    public init(
        mac: MacControlling, screen: ScreenControlling, storage: ClipboardHistoryStoring, phone: PhoneClipboard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.mac = mac
        self.screen = screen
        self.storage = storage
        self.phone = phone
        self.now = now
    }

    public func reduce(_ state: inout ClipboardState, _ intent: ClipboardIntent) -> Effect<ClipboardIntent> {
        switch intent {
        case .start:
            return .run(id: "updates") { [mac] send in
                for await update in mac.updates() {
                    send.start(.update(update))
                }
            }
        case .update(.copiedFromMac(let text)):
            return add(text, from: .mac, to: &state)
        case .update:
            return .none
        case .pastedFromPhone(let strings):
            guard let text = strings.first else { return .none }
            return add(text, from: .iPhone, to: &state)
        case .show(let showing):
            state.showing = showing
            state.problem = nil
        case .pasteOnMac(let id):
            return paste(id, in: &state)
        case .pasteFailed(let message):
            state.showing = true
            state.problem = message
        case .copyToPhone(let id):
            guard let item = state.history.item(id) else { return .none }
            return .merge(.immediate { [phone] in phone.copy(item.text) }, add(item.text, from: item.origin, to: &state))
        default:
            return edit(&state, intent)
        }
        return .none
    }

    private func edit(_ state: inout ClipboardState, _ intent: ClipboardIntent) -> Effect<ClipboardIntent> {
        switch intent {
        case .togglePin(let id):
            state.history.togglePin(id)
        case .remove(let id):
            state.history.remove(id)
        case .clear:
            state.history.clear()
        default:
            return .none
        }
        return save(state.history)
    }

    private func paste(_ id: UUID, in state: inout ClipboardState) -> Effect<ClipboardIntent> {
        guard let item = state.history.item(id) else { return .none }
        state.showing = false
        state.problem = nil
        let text = item.text
        return .merge(
            add(text, from: item.origin, to: &state),
            .run { [screen] send in
                do {
                    try await screen.pasteOnMac(text)
                } catch {
                    await send(.pasteFailed(error.localizedDescription))
                }
            }
        )
    }

    private func add(_ text: String, from origin: ClipboardItem.Origin, to state: inout ClipboardState) -> Effect<ClipboardIntent> {
        guard state.history.add(text, from: origin, at: now()) else { return .none }
        return save(state.history)
    }

    private func save(_ history: ClipboardHistory) -> Effect<ClipboardIntent> {
        .immediate { [storage] in storage.save(history.items) }
    }
}
