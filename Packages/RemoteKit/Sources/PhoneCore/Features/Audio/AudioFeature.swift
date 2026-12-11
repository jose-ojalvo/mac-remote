import Foundation
import RemoteKit

/// Hearing the Mac and talking through it. Owned by the session (not by a view), so it survives
/// the dashboard, the screen view or the app going to the background.
public struct AudioState: Equatable {
    public var hearing = false
    public var talking = false
    /// A switch is on its way: both buttons wait.
    public var busy = false
    /// Why the audio dropped or didn't start.
    public var problem: String?
    /// Where the audio goes (speaker, AirPods…), refreshed with every change.
    public var route = ""

    public init() {}

    public var isActive: Bool { hearing || talking }
}

public enum AudioIntent: Equatable {
    case start
    case update(MacUpdate)
    case toggleHearing
    case toggleTalking
    case hearingChanged(Bool, problem: String?, route: String)
    case talkingChanged(Bool, problem: String?, route: String)
}

public struct AudioFeature {
    let mac: MacControlling
    let audio: MacAudio

    public init(mac: MacControlling, audio: MacAudio) {
        self.mac = mac
        self.audio = audio
    }

    public func reduce(_ state: inout AudioState, _ intent: AudioIntent) -> Effect<AudioIntent> {
        switch intent {
        case .start:
            return .run(id: "updates") { [mac] send in
                for await update in mac.updates() {
                    send.start(.update(update))
                }
            }
        case .update(.macSoundStopped(let reason)):
            state.hearing = false
            state.problem = reason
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
}
