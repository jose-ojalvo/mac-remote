import Foundation

/// When the Mac's screen floats (Picture in Picture) and when the Mac stops sharing it.
///
/// - Only while the screen view is open (the video is coming) iOS may float the screen, when the
///   app leaves: home, another app, the lock. Sound and microphone don't matter.
/// - Closing the screen view inside the app stops the video (sound and microphone go on).
/// - Back in the app, the floating window closes and the screen view opens again.
/// - Closing the floating window stops the video.
extension AudioFeature {
    func reducePictureInPicture(_ state: inout AudioState, _ intent: AudioIntent) -> Effect<AudioIntent> {
        switch intent {
        case .screenOpened:
            state.screenOpen = true
            state.screenStreaming = true
            state.reopenScreen = false
            state.returnToScreen = false
            let floating = state.pictureInPicture != .off
            return .immediate { [self] in
                self.floating.setAutomatic(true)
                if floating { self.floating.stop() }
            }
        case .screenClosed:
            state.screenOpen = false
            // Closed by the app leaving (the lock): the screen may be floating already, or about to.
            guard state.appActive else { return .none }
            return .merge(.immediate { [floating] in floating.setAutomatic(false) }, stopScreen(&state))
        case .appActive(let active):
            return appActive(active, &state)
        case .pictureInPicture(.started):
            state.pictureInPicture = .on
        case .pictureInPicture(.failed), .pictureInPicture(.stopped):
            state.pictureInPicture = .off
            return stopScreen(&state)
        case .pictureInPicture(.restore):
            if !state.screenOpen { state.reopenScreen = true }
        default:
            break
        }
        return .none
    }

    /// Leaving remembers whether the screen view was open; coming back closes the floating
    /// window (without waiting for iOS to say so) and shows the screen view again.
    private func appActive(_ active: Bool, _ state: inout AudioState) -> Effect<AudioIntent> {
        state.appActive = active
        guard active else {
            state.returnToScreen = state.screenOpen
            return .none
        }
        let floating = state.pictureInPicture != .off
        if floating || state.returnToScreen, !state.screenOpen { state.reopenScreen = true }
        state.returnToScreen = false
        state.pictureInPicture = .off
        guard floating else { return .none }
        return .immediate { [self] in self.floating.stop() }
    }

    /// After a reconnection the Mac doesn't remember it was sharing: ask again if it's floating.
    func resumeFloatingScreen(_ state: AudioState) -> Effect<AudioIntent> {
        guard state.pictureInPicture == .on, !state.screenOpen else { return .none }
        return .run { [screen] _ in _ = try? await screen.startScreen(displayID: nil) }
    }

    func listenToPictureInPicture() -> Effect<AudioIntent> {
        .run(id: "pictureInPicture") { [floating] send in
            for await event in floating.events() {
                send.start(.pictureInPicture(event))
            }
        }
    }

    /// Nobody is looking at the screen any more (no view, no floating window, none on its way back).
    private func stopScreen(_ state: inout AudioState) -> Effect<AudioIntent> {
        guard state.screenStreaming, !state.screenOpen, !state.reopenScreen else { return .none }
        state.screenStreaming = false
        return .immediate { [screen] in screen.stopScreen() }
    }
}
