import AVFoundation
import CoreAudio
import Foundation
import RemoteKit
import RemoteKitRTC
import os

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "microphone")

/// El micrófono del iPhone hecho micrófono del Mac: lo que llega se reproduce en el
/// dispositivo virtual «Mac Remote (iPhone)», que las apps (Teams, Zoom…) ven como micrófono.
@MainActor
final class MicrophoneBridge {
    static let deviceUID = "MacRemoteMic_UID"
    static let installedPath = "/Library/Audio/Plug-Ins/HAL/MacRemoteMic.driver"
    static let notInstalled = "Falta instalar el micrófono virtual en el Mac: Ajustes de Mac Remote → Micrófono del iPhone → Instalar. Es una vez."

    private var playback: AudioPlayback?
    private weak var lane: AudioLane?
    private(set) var user: String?
    private var receivedFirst = false

    /// El dispositivo, si coreaudiod lo ha cargado.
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

    func start(for phoneID: String, lane: AudioLane) throws {
        guard Self.isInstalled else { throw Self.error(Self.notInstalled) }
        // Un solo iPhone a la vez: el último que lo pide.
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

    // MARK: - Instalar

    /// Copia el controlador a /Library/Audio/Plug-Ins/HAL y reinicia el audio del Mac.
    /// macOS pide la contraseña de administrador (la escribe la persona, no la app).
    static func install() async throws {
        guard let bundled = Bundle.main.url(forResource: "MacRemoteMic", withExtension: "driver") else {
            throw error("Esta copia de Mac Remote no lleva el micrófono virtual.")
        }
        let script = """
        set -e
        rm -rf '\(installedPath)'
        /usr/bin/ditto '\(bundled.path)' '\(installedPath)'
        /usr/sbin/chown -R root:wheel '\(installedPath)'
        /usr/bin/killall coreaudiod || true
        """
        try await runAsAdministrator(script, prompt: "Mac Remote quiere instalar el micrófono «Mac Remote (iPhone)».")
        // coreaudiod tarda un momento en volver y cargar el controlador.
        for _ in 0..<20 where deviceID == nil {
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard deviceID != nil else {
            throw error("Se instaló, pero macOS no ha cargado el micrófono. Reinicia el Mac y vuelve a probar.")
        }
    }

    static func uninstall() async throws {
        let script = """
        rm -rf '\(installedPath)'
        /usr/bin/killall coreaudiod || true
        """
        try await runAsAdministrator(script, prompt: "Mac Remote quiere quitar el micrófono «Mac Remote (iPhone)».")
    }

    private static func runAsAdministrator(_ script: String, prompt: String) async throws {
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with prompt \"\(prompt)\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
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
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if message.contains("-128") { throw error("Cancelado.") }
            throw error("No se pudo: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "MicrophoneBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
