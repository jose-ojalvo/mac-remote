import AgentCore
import AVFoundation
import CoreAudio
import Foundation
import os
import RemoteKit
import RemoteKitRTC

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "microphone")

/// The iPhone's microphone turned into the Mac's microphone: what arrives is played on the
/// virtual device «Mac Remote (iPhone)», which apps (Teams, Zoom…) see as a microphone.
@MainActor
final class MicrophoneBridge: MicrophoneSharing {
    static let deviceUID = "MacRemoteMic_UID"
    static let installedPath = "/Library/Audio/Plug-Ins/HAL/MacRemoteMic.driver"
    nonisolated static var notInstalled: String { L("Falta instalar el micrófono virtual en el Mac: Ajustes de Mac Remote → Micrófono del iPhone → Instalar. Es una vez.") } // swiftlint:disable:this line_length

    private var playback: AudioPlayback?
    private weak var lane: AudioChannel?
    private(set) var user: String?
    private var receivedFirst = false

    /// The device, if coreaudiod has loaded it.
    static var deviceID: AudioObjectID? {
        var uid: CFString = deviceUID as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &uid) { qualifier in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static var isInstalled: Bool {
        TestMode.isActive ? !TestMode.lacks("microphone") : deviceID != nil
    }

    func start(for phoneID: String, channel lane: AudioChannel) throws {
        guard Self.isInstalled else { throw Self.error(Self.notInstalled) }
        // Only one iPhone at a time: the last one to ask.
        stop()
        user = phoneID
        self.lane = lane
        receivedFirst = false

        if TestMode.isActive {
            lane.onPacket { packet in
                guard packet.stream == .phoneMicrophone else { return }
                Task { @MainActor [weak self] in
                    guard let self, !self.receivedFirst else { return }
                    self.receivedFirst = true
                    InputInjector.recordForTests("microphone receiving")
                }
            }
            InputInjector.recordForTests("microphone start")
            return
        }

        guard let device = Self.deviceID,
              let playback = AudioPlayback(stream: .phoneMicrophone, outputDevice: device) else {
            throw Self.error(Self.notInstalled)
        }
        try playback.start()
        self.playback = playback
        lane.onPacket { packet in
            guard packet.stream == .phoneMicrophone else { return }
            playback.play(packet)
        }
        log.info("Micrófono del iPhone conectado a «Mac Remote (iPhone)»")
    }

    func stop(for phoneID: String) {
        guard user == phoneID else { return }
        stop()
    }

    func stop() {
        guard user != nil else { return }
        lane?.onPacket(nil)
        lane = nil
        playback?.stop()
        playback = nil
        user = nil
        InputInjector.recordForTests("microphone stop")
    }

    // MARK: - Install

    /// Copies the driver to /Library/Audio/Plug-Ins/HAL and restarts the Mac's audio.
    /// macOS asks for the administrator password (the person types it, not the app).
    static func install() async throws {
        guard let bundled = Bundle.main.url(forResource: "MacRemoteMic", withExtension: "driver") else {
            throw error(L("Esta copia de Mac Remote no lleva el micrófono virtual."))
        }
        let script = """
        set -e
        rm -rf '\(installedPath)'
        /usr/bin/ditto '\(bundled.path)' '\(installedPath)'
        /usr/sbin/chown -R root:wheel '\(installedPath)'
        /usr/bin/killall coreaudiod || true
        """
        try await runAsAdministrator(script, prompt: L("Mac Remote quiere instalar el micrófono «Mac Remote (iPhone)»."))
        // coreaudiod takes a moment to come back and load the driver.
        for _ in 0..<20 where deviceID == nil {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard deviceID != nil else {
            throw error(L("Se instaló, pero macOS no ha cargado el micrófono. Reinicia el Mac y vuelve a probar."))
        }
    }

    static func uninstall() async throws {
        let script = """
        rm -rf '\(installedPath)'
        /usr/bin/killall coreaudiod || true
        """
        try await runAsAdministrator(script, prompt: L("Mac Remote quiere quitar el micrófono «Mac Remote (iPhone)»."))
    }

    private static func runAsAdministrator(_ script: String, prompt: String) async throws {
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        // The prompt is translated text: it goes in as an argument, never inside the script
        // (a quote in a translation would break it).
        let source = "on run argv\ndo shell script \"\(escaped)\" with prompt (item 1 of argv) with administrator privileges\nend run"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source, prompt]
        let errors = Pipe()
        process.standardError = errors
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard process.terminationStatus == 0 else {
            let output = errors.fileHandleForReading.readDataToEndOfFile()
            let message = String(decoding: output, as: UTF8.self) // swiftlint:disable:this optional_data_string_conversion
            if message.contains("-128") { throw error(L("Cancelado.")) }
            throw error(L("No se pudo: \(message.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "MicrophoneBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
