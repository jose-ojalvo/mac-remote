import AppKit
import CoreMedia
import Foundation
import RemoteKit
import RemoteKitRTC
@preconcurrency import ScreenCaptureKit
import os

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "screen")

/// Captures the Mac's displays and distributes the frames to the iPhones viewing them.
///
/// Each iPhone picks which display it views. One capture per display even if several are watching.
/// If the display doesn't change, ScreenCaptureKit sends nothing: we repeat the last frame every
/// half second so an iPhone that just joined (or lost a packet) isn't left with a black screen.
@MainActor
final class ScreenStreamer {
    /// Reports when a capture stops on its own (permission revoked, display disconnected…),
    /// with the iPhones that were viewing it.
    var onStopped: ((String, Set<String>) -> Void)?
    /// A display's capture stopped because the display is gone: whoever was viewing it must be moved.
    var onDisplaysChanged: (() -> Void)?

    private var captures: [UInt32: Capture] = [:]
    private var starting: [UInt32: Task<Capture, Error>] = [:]
    private var viewerDisplay: [String: UInt32] = [:]
    private var viewerSinks: [String: ScreenFrameSink] = [:]

    /// With no display on there's nothing to capture (lid closed with no monitor).
    nonisolated static var noDisplay: String { L("El Mac no tiene ninguna pantalla encendida. Con la tapa cerrada, macOS apaga la pantalla integrada: para verlo así, conecta un monitor o un adaptador HDMI de pantalla virtual. Lo demás (acciones, estado, reiniciar) sigue funcionando.") }

    nonisolated static var missingPermission: String { L("Falta el permiso de Grabación de pantalla en el Mac. Concédelo delante del Mac en Ajustes de Mac Remote → Permisos.") }

    static var hasCapturePermission: Bool { TestMode.isActive ? !TestMode.lacks("screen") : CGPreflightScreenCaptureAccess() }

    /// Test mode: two fake displays of different sizes.
    static let testDisplays = [
        DisplayInfo(id: 1, name: "Pantalla integrada", width: 1280, height: 800, isMain: true),
        DisplayInfo(id: 2, name: "Monitor externo", width: 1920, height: 1080, isMain: false),
    ]

    /// Rectangle (global coordinates, origin at top left) of the display this iPhone is viewing.
    func displayFrame(for viewer: String) -> CGRect? {
        viewerDisplay[viewer].flatMap { captures[$0]?.frame }
    }

    /// Starts sending `viewer` the requested display (or the one it was already viewing, or the main one).
    /// If it was viewing another one, it switches.
    func start(for viewer: String, sink: ScreenFrameSink, displayID requested: UInt32?) async throws -> ScreenInfo {
        guard Self.hasCapturePermission else { throw Self.error(Self.missingPermission) }
        let available = try await displays()
        guard let display = available.first(where: { $0.id == (requested ?? viewerDisplay[viewer]) })
            ?? available.first(where: \.isMain) ?? available.first else {
            throw Self.error(Self.noDisplay)
        }
        if let current = viewerDisplay[viewer], current != display.id { detach(viewer) }

        let capture = try await capture(for: display)
        capture.fanout.add(viewer, sink: sink)
        viewerDisplay[viewer] = display.id
        viewerSinks[viewer] = sink
        capture.fanout.repeatLastFrame()
        return ScreenInfo(
            width: capture.size.width, height: capture.size.height, canControl: InputInjector.canControl,
            displayID: display.id, displays: available
        )
    }

    func stop(for viewer: String) {
        detach(viewer)
        viewerSinks[viewer] = nil
    }

    /// What happens to each iPhone when the Mac's displays change.
    enum DisplayChange {
        /// Stays on the same display; only the list changed.
        case listChanged(ScreenInfo)
        /// Its display disappeared and it moves to another.
        case moved(ScreenInfo, from: String)
        /// No displays left.
        case stopped(String)
    }

    /// After a display is connected or disconnected (when closing the lid, for example): whoever was viewing
    /// one that's gone moves to the main one; the others get the new list.
    func displaysChanged() async -> [String: DisplayChange] {
        guard !viewerDisplay.isEmpty else { return [:] }
        let available = (try? await displays()) ?? []
        var result: [String: DisplayChange] = [:]
        for (viewer, id) in viewerDisplay {
            guard let sink = viewerSinks[viewer] else { continue }
            if available.contains(where: { $0.id == id }), let capture = captures[id] {
                result[viewer] = .listChanged(ScreenInfo(
                    width: capture.size.width, height: capture.size.height, canControl: InputInjector.canControl,
                    displayID: id, displays: available
                ))
                continue
            }
            let lostName = Self.lastKnownNames[id] ?? L("La pantalla")
            detach(viewer)
            if available.isEmpty {
                viewerSinks[viewer] = nil
                result[viewer] = .stopped(Self.noDisplay)
                continue
            }
            do {
                let info = try await start(for: viewer, sink: sink, displayID: nil)
                result[viewer] = .moved(info, from: lostName)
            } catch {
                viewerSinks[viewer] = nil
                result[viewer] = .stopped(error.localizedDescription)
            }
        }
        // If the display disappeared without ScreenCaptureKit noticing, its capture is no longer valid.
        for id in captures.keys where !available.contains(where: { $0.id == id }) { stopCapture(id) }
        return result
    }

    /// So we can tell which display went off once it's no longer in the list.
    private static var lastKnownNames: [UInt32: String] = [:]

    func stopAll() {
        for id in Array(captures.keys) { stopCapture(id) }
        viewerDisplay.removeAll()
        viewerSinks.removeAll()
    }

    /// The displays connected right now, main one first.
    func displays() async throws -> [DisplayInfo] {
        let list = try await currentDisplays()
        for display in list { Self.lastKnownNames[display.id] = display.name }
        return list
    }

    private func currentDisplays() async throws -> [DisplayInfo] {
        if TestMode.isActive {
            // In tests, the test-displays file says which ones are connected («2» = lid closed with a monitor).
            guard let text = try? String(contentsOf: AgentPaths.directory.appendingPathComponent("test-displays"), encoding: .utf8) else {
                return Self.testDisplays
            }
            let ids = Set(text.split(whereSeparator: { !$0.isNumber }).compactMap { UInt32($0) })
            let list = Self.testDisplays.filter { ids.contains($0.id) }
            // As in macOS: if the main one disappears, another one takes over.
            guard !list.contains(where: \.isMain), let first = list.first else { return list }
            return [DisplayInfo(id: first.id, name: first.name, width: first.width, height: first.height, isMain: true)] + list.dropFirst()
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Self.error(Self.missingPermission)
        }
        let mainID = CGMainDisplayID()
        return content.displays.map { display in
            DisplayInfo(
                id: display.displayID, name: Self.name(of: display.displayID),
                width: display.width, height: display.height, isMain: display.displayID == mainID
            )
        }
        .sorted { $0.isMain && !$1.isMain }
    }

    private static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    private static func name(of id: CGDirectDisplayID) -> String {
        if let name = screen(for: id)?.localizedName, !name.isEmpty { return name }
        return CGDisplayIsBuiltin(id) != 0 ? L("Pantalla integrada") : L("Pantalla \(Int(id))")
    }

    // MARK: - Captures

    private func detach(_ viewer: String) {
        guard let id = viewerDisplay.removeValue(forKey: viewer), let capture = captures[id] else { return }
        capture.fanout.remove(viewer)
        if capture.fanout.isEmpty { stopCapture(id) }
    }

    private func capture(for display: DisplayInfo) async throws -> Capture {
        if let capture = captures[display.id] { return capture }
        if let task = starting[display.id] { return try await task.value }
        let task = Task { try await TestMode.isActive ? startTestFrames(display) : startCapture(display) }
        starting[display.id] = task
        defer { starting[display.id] = nil }
        let capture = try await task.value
        captures[display.id] = capture
        record("screen start \(display.id)")
        return capture
    }

    private func startCapture(_ info: DisplayInfo) async throws -> Capture {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Self.error(Self.missingPermission)
        }
        guard let display = content.displays.first(where: { $0.displayID == info.id }) else {
            throw Self.error(L("Esa pantalla ya no está conectada al Mac."))
        }
        let scale = Self.screen(for: display.displayID)?.backingScaleFactor ?? 2
        let size = ScreenSizing.videoSize(width: Int(Double(display.width) * scale), height: Int(Double(display.height) * scale))

        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(PeerLink.screenMaxFramerate))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        configuration.showsCursor = true
        configuration.queueDepth = 5
        configuration.capturesAudio = false

        let capture = Capture(size: size, frame: CGDisplayBounds(display.displayID))
        let id = display.displayID
        let delegate = StreamDelegate { [weak self] message in
            Task { @MainActor in self?.captureStopped(id, message) }
        }
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: delegate)
        try stream.addStreamOutput(capture.fanout, type: .screen, sampleHandlerQueue: capture.fanout.queue)
        do {
            try await stream.startCapture()
        } catch {
            throw Self.error(L("No se pudo empezar a capturar la pantalla: \(error.localizedDescription)"))
        }
        capture.stream = stream
        capture.delegate = delegate
        capture.fanout.startRepeating()
        log.info("Compartiendo «\(info.name, privacy: .public)» a \(size.width)x\(size.height)")
        return capture
    }

    /// Test mode: colored frames the size of each display (no ScreenCaptureKit).
    private func startTestFrames(_ display: DisplayInfo) async throws -> Capture {
        let size = (width: display.width, height: display.height)
        let capture = Capture(size: size, frame: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let fanout = capture.fanout
        capture.testFrames = Task.detached {
            var frame = 0
            while !Task.isCancelled {
                if let buffer = ScreenFrameSink.solidFrame(width: size.width, height: size.height, luma: UInt8(40 + frame % 160)) {
                    fanout.push(buffer)
                }
                frame += 1
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
        return capture
    }

    private func stopCapture(_ id: UInt32) {
        guard let capture = captures.removeValue(forKey: id) else { return }
        capture.testFrames?.cancel()
        capture.fanout.stopRepeating()
        capture.fanout.removeAll()
        if let stream = capture.stream {
            Task { try? await stream.stopCapture() }
        }
        for (viewer, display) in viewerDisplay where display == id {
            viewerDisplay[viewer] = nil
            viewerSinks[viewer] = nil
        }
        record("screen stop \(id)")
    }

    private func captureStopped(_ id: UInt32, _ message: String) {
        guard captures[id] != nil else { return }
        log.error("La captura se paró: \(message, privacy: .public)")
        Task {
            // If the display is gone (lid closed, monitor disconnected), whoever was viewing it is moved.
            let stillThere = (try? await displays())?.contains { $0.id == id } ?? false
            guard stillThere else {
                onDisplaysChanged?()
                return
            }
            let viewers = Set(viewerDisplay.filter { $0.value == id }.keys)
            stopCapture(id)
            onStopped?(message, viewers)
        }
    }

    private func record(_ line: String) {
        InputInjector.recordForTests(line)
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "ScreenStreamer", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// A display being captured.
@MainActor
private final class Capture {
    let fanout = FrameFanout()
    let size: (width: Int, height: Int)
    let frame: CGRect
    var stream: SCStream?
    var delegate: StreamDelegate?
    var testFrames: Task<Void, Never>?

    init(size: (width: Int, height: Int), frame: CGRect) {
        self.size = size
        self.frame = frame
    }
}

// MARK: - Frame distribution (on the capture queue)

private final class FrameFanout: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.joseojalvo.macremote.screen", qos: .userInteractive)
    private let lock = NSLock()
    private var sinks: [String: ScreenFrameSink] = [:]
    private var lastFrame: CVPixelBuffer?
    private var lastPush: UInt64 = 0
    private var repeater: DispatchSourceTimer?

    var viewerIDs: [String] { lock.withLock { Array(sinks.keys) } }
    var isEmpty: Bool { lock.withLock { sinks.isEmpty } }

    func add(_ viewer: String, sink: ScreenFrameSink) { lock.withLock { sinks[viewer] = sink } }
    func remove(_ viewer: String) { lock.withLock { _ = sinks.removeValue(forKey: viewer) } }
    func removeAll() { lock.withLock { sinks.removeAll() } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, Self.isComplete(sampleBuffer),
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        push(pixelBuffer)
    }

    func push(_ pixelBuffer: CVPixelBuffer) {
        let now = DispatchTime.now().uptimeNanoseconds
        let targets = lock.withLock {
            lastFrame = pixelBuffer
            lastPush = now
            return Array(sinks.values)
        }
        for sink in targets { sink.push(pixelBuffer, timestampNs: Int64(now)) }
    }

    func repeatLastFrame() {
        queue.async { [self] in
            guard let frame = lock.withLock({ lastFrame }) else { return }
            push(frame)
        }
    }

    func startRepeating() {
        stopRepeating()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let (frame, last) = self.lock.withLock { (self.lastFrame, self.lastPush) }
            guard let frame, DispatchTime.now().uptimeNanoseconds - last > 450_000_000 else { return }
            self.push(frame)
        }
        timer.resume()
        repeater = timer
    }

    func stopRepeating() {
        repeater?.cancel()
        repeater = nil
        lock.withLock { lastFrame = nil }
    }

    /// ScreenCaptureKit also sends «unchanged» or blank samples: only complete ones count.
    private static func isComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }
}

final class StreamDelegate: NSObject, SCStreamDelegate, @unchecked Sendable {
    let onStop: (String) -> Void
    init(onStop: @escaping (String) -> Void) { self.onStop = onStop }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStop(L("El Mac dejó de compartir la pantalla: \(error.localizedDescription)"))
    }
}
