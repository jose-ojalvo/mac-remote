import Foundation
import RemoteKit

/// The remote desktop's rules: the screen session, displays, permissions and notices.
/// Touch and keyboard are in `ScreenFeature+Input.swift`.
public struct ScreenFeature {
    let mac: MacControlling
    let screen: ScreenControlling
    let sleep: Sleep

    public init(mac: MacControlling, screen: ScreenControlling, sleep: @escaping Sleep = Clock.live) {
        self.mac = mac
        self.screen = screen
        self.sleep = sleep
    }

    public func reduce(_ state: inout ScreenState, _ intent: ScreenIntent) -> Effect<ScreenIntent> {
        switch intent {
        case .start:
            return .merge(listen(), after(.seconds(5), send: .hintExpired, id: "hint"))
        case .update(let update):
            return apply(update, to: &state)
        case .startSession(let hasVideo):
            return startSession(&state, hasVideo: hasVideo)
        case .started(let info):
            state.apply(info)
            state.missingPermissions = !info.canControl
            if !info.canControl { offerPermissions(&state) }
        case .startFailed(let message):
            state.errorMessage = message
        case .screenRecordingMissing:
            state.missingPermissions = true
            offerPermissions(&state)
        case .firstFrame:
            state.hasFrame = true
        case .hintExpired:
            state.showHint = false
        case .disappeared:
            return .immediate { [screen] in screen.stopScreen() }
        case .showNotice(let text):
            return show(notice: text, in: &state)
        case .noticeExpired(let text):
            if state.notice == text { state.notice = nil }
        case .copiedExpired(let text):
            if state.copied == text { state.copied = nil }
        default:
            return reduceDisplays(&state, intent)
        }
        return .none
    }

    private func reduceDisplays(_ state: inout ScreenState, _ intent: ScreenIntent) -> Effect<ScreenIntent> {
        switch intent {
        case .chooseDisplay(let display):
            // Switches display without rebuilding the connection: the Mac sends the other one over the same track.
            guard display.id != state.info?.displayID, !state.switching else { return .none }
            state.switching = true
            return .run { [screen] send in
                do {
                    await send(.displaySwitched(try await screen.startScreen(displayID: display.id)))
                } catch {
                    await send(.switchFailed(error.localizedDescription))
                }
            }
        case .displaySwitched(let info):
            state.switching = false
            state.apply(info)
        case .switchFailed(let message):
            state.switching = false
            state.errorMessage = message
        case .showPermissions(let showing):
            state.showingPermissions = showing
        case .permissionsReady:
            state.missingPermissions = false
        default:
            return reduceInput(&state, intent)
        }
        return .none
    }

    private func apply(_ update: MacUpdate, to state: inout ScreenState) -> Effect<ScreenIntent> {
        switch update {
        case .phase(let phase):
            state.phase = phase
        case .link(let generation):
            state.linkGeneration = generation
        case .screenStopped(let reason):
            state.errorMessage = reason
        case .copiedFromMac(let text):
            let preview = ScreenState.preview(of: text)
            state.copied = preview
            return after(.seconds(3), send: .copiedExpired(preview), id: "copied")
        case .screenChanged(let info, let note):
            state.apply(info)
            if let note { return show(notice: note, in: &state) }
        default:
            break
        }
        return .none
    }

    /// Starts the stream on the display chosen before (or the main one). If it can't, checks
    /// whether it's the screen recording permission, to offer the guide.
    private func startSession(_ state: inout ScreenState, hasVideo: Bool) -> Effect<ScreenIntent> {
        state.hasFrame = false
        guard state.isConnected else { return .cancel(id: "session") }
        state.errorMessage = nil
        guard hasVideo else { return .cancel(id: "session") }
        let display = state.chosenDisplay
        return .run(id: "session") { [screen] send in
            do {
                await send(.started(try await screen.startScreen(displayID: display)))
            } catch {
                await send(.startFailed(error.localizedDescription))
                if let permissions = try? await screen.screenPermissions(), !permissions.screenRecording {
                    await send(.screenRecordingMissing)
                }
            }
        }
    }

    private func offerPermissions(_ state: inout ScreenState) {
        guard !state.offeredPermissions else { return }
        state.offeredPermissions = true
        state.showingPermissions = true
    }

    func show(notice text: String, in state: inout ScreenState) -> Effect<ScreenIntent> {
        state.notice = text
        return after(.seconds(6), send: .noticeExpired(text), id: "notice")
    }

    private func after(_ delay: Duration, send intent: ScreenIntent, id: String) -> Effect<ScreenIntent> {
        .run(id: id) { [sleep] send in
            await sleep(delay)
            await send(intent)
        }
    }

    private func listen() -> Effect<ScreenIntent> {
        .run(id: "updates") { [mac] send in
            for await update in mac.updates() {
                send.start(.update(update))
            }
        }
    }
}
