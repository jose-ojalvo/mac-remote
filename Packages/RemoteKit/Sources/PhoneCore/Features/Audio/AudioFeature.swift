import Foundation
import RemoteKit

/// Hearing the Mac and talking through it. Owned by the session (not by a view), so it survives
/// the dashboard, the screen view or the app going to the background. It also decides what
/// happens to the Mac's screen when its view closes or the app leaves the screen: see
/// `AudioFeature+PictureInPicture.swift`.
public struct AudioState: Equatable {
    public enum PictureInPicturePhase: String, Equatable, Sendable { case off, on }

    public var hearing = false
    public var talking = false
    /// A switch is on its way: both buttons wait.
    public var busy = false
    /// Why the audio dropped or didn't start.
    public var problem: String?
    /// Where the audio goes (speaker, AirPods…), refreshed with every change.
    public var route = ""
    /// The screen view is showing.
    public var screenOpen = false
    /// The Mac is sending its screen (for the view or for the floating window).
    public var screenStreaming = false
    public var pictureInPicture = PictureInPicturePhase.off
    /// The app is in front (not in the background or locked).
    public var appActive = true
    /// The app left while the screen view was open: it comes back to it.
    public var returnToScreen = false
    /// The screen view has to open again (back to the app, or the floating window's button):
    /// the dashboard opens it.
    public var reopenScreen = false

    public init() {}

    public var isActive: Bool { hearing || talking }

    /// Locking the app must keep the connection: audio is on or the screen is (or may be) floating.
    public var needsConnection: Bool { isActive || screenStreaming || pictureInPicture != .off }

    /// The dashboard's one-line summary while something is on.
    public var summary: String {
        switch (hearing, talking) {
        case (true, true): L("Oyendo el Mac y con el micrófono")
        case (true, false): L("Oyendo el Mac")
        case (false, true): L("Micrófono encendido")
        case (false, false): ""
        }
    }
}

public enum AudioIntent: Equatable {
    case start
    case update(MacUpdate)
    case toggleHearing
    case toggleTalking
    case hearingChanged(Bool, problem: String?, route: String)
    case talkingChanged(Bool, problem: String?, route: String)
    /// The screen view opened or closed (by the user, or because the app locked).
    case screenOpened
    case screenClosed
    /// The app went to the background (or locked) or came back to the front.
    case appActive(Bool)
    case pictureInPicture(PictureInPictureEvent)
}

public struct AudioFeature {
    let mac: MacControlling
    let audio: MacAudio
    let screen: ScreenControlling
    let floating: PictureInPicture

    public init(mac: MacControlling, audio: MacAudio, screen: ScreenControlling, pictureInPicture: PictureInPicture) {
        self.mac = mac
        self.audio = audio
        self.screen = screen
        floating = pictureInPicture
    }

    public func reduce(_ state: inout AudioState, _ intent: AudioIntent) -> Effect<AudioIntent> {
        switch intent {
        case .start:
            return .merge(listen(), listenToPictureInPicture())
        case .update(.macSoundStopped(let reason)):
            state.hearing = false
            state.problem = reason
        case .update(.phase(.connected)):
            return resumeFloatingScreen(state)
        case .update:
            break
        case .toggleHearing:
            return toggle(&state, on: !state.hearing, set: audio.setHearing, done: AudioIntent.hearingChanged)
        case .toggleTalking:
            return toggle(&state, on: !state.talking, set: audio.setTalking, done: AudioIntent.talkingChanged)
        case .hearingChanged(let on, let problem, let route):
            state.hearing = on
            finish(&state, problem: problem, route: route)
        case .talkingChanged(let on, let problem, let route):
            state.talking = on
            finish(&state, problem: problem, route: route)
        default:
            return reducePictureInPicture(&state, intent)
        }
        return .none
    }

    private func toggle(
        _ state: inout AudioState, on: Bool,
        set: @escaping @MainActor (Bool) async throws -> Void,
        done: @escaping (Bool, String?, String) -> AudioIntent
    ) -> Effect<AudioIntent> {
        state.busy = true
        state.problem = nil
        return .run { [audio] send in
            do {
                try await set(on)
                await send(done(on, nil, audio.routeName))
            } catch {
                // Only a failure to turn it on is worth explaining.
                await send(done(false, on ? error.localizedDescription : nil, audio.routeName))
            }
        }
    }

    private func finish(_ state: inout AudioState, problem: String?, route: String) {
        state.busy = false
        state.problem = problem
        state.route = route
    }

    private func listen() -> Effect<AudioIntent> {
        .run(id: "updates") { [mac] send in
            for await update in mac.updates() {
                send.start(.update(update))
            }
        }
    }
}
