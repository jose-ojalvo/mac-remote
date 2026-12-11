import Foundation

/// When the Mac's screen floats (Picture in Picture) and when the Mac stops sharing it.
///
/// - While sound or microphone are on, iOS may float the screen by itself when the app goes to
///   the background, from any view. If the Mac wasn't sending its screen, it's asked to.
/// - Leaving the screen view with sound or microphone on floats the screen; with both off the
///   Mac stops sharing it.
/// - Closing the floating window stops the screen; its «back to the app» button opens the view again.
/// - Turning the audio off closes the floating window.
extension AudioFeature {
    func reducePictureInPicture(_ state: inout AudioState, _ intent: AudioIntent) -> Effect<AudioIntent> {
        switch intent {
        case .screenOpened:
            state.screenOpen = true
            state.screenStreaming = true
            state.reopenScreen = false
            state.askedForPictureInPicture = false
            // Back in the screen view: the floating window isn't needed.
            guard state.pictureInPicture != .off else { return .none }
            return .immediate { [floating] in floating.stop() }
        case .screenClosed:
            state.screenOpen = false
            if state.pictureInPicture != .off { return .none }
            guard state.isActive else { return stopScreen(&state) }
            state.pictureInPicture = .starting
            state.askedForPictureInPicture = true
            return .immediate { [floating] in floating.start() }
        case .pictureInPicture(.started):
            state.pictureInPicture = .on
            return startScreen(&state)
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

    /// Sound or microphone changed: iOS may float the screen only while there's audio, and the
    /// floating window closes when the audio ends.
    func followAudio(_ state: AudioState) -> Effect<AudioIntent> {
        let isActive = state.isActive
        let floating = state.pictureInPicture != .off
        return .immediate { [self] in
            self.floating.setAutomatic(isActive)
            if floating, !isActive { self.floating.stop() }
        }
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

    /// iOS floated the screen from outside the screen view (the dashboard, say): the Mac starts
    /// sending it (the display shown last, or the main one).
    private func startScreen(_ state: inout AudioState) -> Effect<AudioIntent> {
        guard !state.screenStreaming else { return .none }
        state.screenStreaming = true
        return .run { [screen] _ in _ = try? await screen.startScreen(displayID: nil) }
    }

    /// Nobody is looking at the screen any more (no view, no floating window, none on its way back).
    private func stopScreen(_ state: inout AudioState) -> Effect<AudioIntent> {
        guard state.screenStreaming, !state.screenOpen, !state.reopenScreen else { return .none }
        state.screenStreaming = false
        return .immediate { [screen] in screen.stopScreen() }
    }
}
