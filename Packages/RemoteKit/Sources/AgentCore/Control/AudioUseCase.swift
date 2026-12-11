import Foundation
import RemoteKit

/// The Mac's sound on the iPhone, and the iPhone's microphone on the Mac.
@MainActor
public final class AudioUseCase {
    private let phones: ConnectedPhones
    private let sound: SoundSharing
    private let microphone: MicrophoneSharing
    private let permissions: PermissionsGuiding

    public init(phones: ConnectedPhones, sound: SoundSharing, microphone: MicrophoneSharing, permissions: PermissionsGuiding) {
        self.phones = phones
        self.sound = sound
        self.microphone = microphone
        self.permissions = permissions
        sound.onStopped = { [weak self] reason in self?.soundStoppedByMac { reason } }
    }

    func setMacSound(_ enabled: Bool, for phoneID: String, session: PeerSession) async throws {
        guard enabled else { return stopSound(for: phoneID) }
        if !permissions.canCapture { permissions.show() }
        try await sound.start(for: phoneID, channel: session.audioChannel)
        guard phones.isCurrent(session, for: phoneID) else {
            sound.stop(for: phoneID)
            throw RemoteError.notConnected
        }
        phones.update { $0.soundListeners.insert(phoneID) }
    }

    func setPhoneMicrophone(_ enabled: Bool, for phoneID: String, session: PeerSession) throws {
        guard enabled else { return stopMicrophone(for: phoneID) }
        try microphone.start(for: phoneID, channel: session.audioChannel)
        // Only one at a time: if another iPhone had it, it loses it.
        phones.update { $0.microphoneUsers = [phoneID] }
    }

    public func stopSound(for phoneID: String) {
        guard phones.activity.soundListeners.contains(phoneID) else { return }
        phones.update { $0.soundListeners.remove(phoneID) }
        sound.stop(for: phoneID)
    }

    public func stopMicrophone(for phoneID: String) {
        guard phones.activity.microphoneUsers.contains(phoneID) else { return }
        phones.update { $0.microphoneUsers.remove(phoneID) }
        microphone.stop(for: phoneID)
    }

    /// `reason` is worked out once per iPhone, in that iPhone's language.
    func soundStoppedByMac(_ reason: () -> String) {
        let listeners = phones.activity.soundListeners
        phones.update { $0.soundListeners.removeAll() }
        sound.stopAll()
        for phoneID in listeners {
            phones.send(.macSoundStopped(reason: phones.inLanguage(of: phoneID, reason)), to: phoneID)
        }
    }

    /// From the Mac's menu: nobody keeps listening or talking.
    func stopAllFromMac() {
        soundStoppedByMac { L("Se dejó de compartir el sonido desde el Mac.") }
        for phoneID in phones.activity.microphoneUsers { stopMicrophone(for: phoneID) }
    }
}
