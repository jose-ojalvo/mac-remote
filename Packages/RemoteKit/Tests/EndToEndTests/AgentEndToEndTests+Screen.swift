import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

// Screen sharing, input, clipboard and audio.
extension AgentEndToEndTests {

    // MARK: Screen

    func startScreen(_ phone: TestPhone) async throws -> ScreenInfo {
        guard case .screen(let info) = try await phone.request(.startScreen()) else {
            throw RemoteError.remote("No empezó a compartir")
        }
        return info
    }

    func waitForInput(_ line: String) async throws {
        try await waitUntil(timeout: .seconds(5)) { E2E.inputLines().contains(line) }
    }

    @Test func theMacScreenArrivesAsVideo() async throws {
        E2E.clearInputLog()
        let phone = try await pairedPhone()
        let counter = try #require(phone.watchScreen())
        let info = try await startScreen(phone)
        #expect(info.width == 1280 && info.height == 800 && info.canControl)
        #expect(info.displayID == 1)
        #expect(info.displays.map(\.name) == ["Pantalla integrada", "Monitor externo"])
        try await waitUntil(timeout: .seconds(15)) { counter.count >= 3 }
        #expect(counter.lastSize == CGSize(width: 1280, height: 800))
        #expect(E2E.inputLines().first == "screen start 1")
        #expect(try await phone.request(.stopScreen) == .ok)
        try await waitForInput("screen stop 1")
        phone.leave()
    }

    @Test func theClipboardIsSharedWhileWatchingTheScreen() async throws {
        E2E.clearInputLog()
        let file = E2E.folder.appendingPathComponent("clipboard.txt")
        try? FileManager.default.removeItem(at: file)
        let phone = try await pairedPhone()

        // Without watching the screen, nothing is pasted and nothing arrives.
        do {
            _ = try await phone.request(.setClipboard("hola", paste: true))
            Issue.record("Pasted without watching the screen")
        } catch {}

        _ = try await startScreen(phone)
        // Copying on the Mac: it reaches the iPhone.
        try await Task.sleep(for: .milliseconds(200))
        try "copiado en el Mac ñ".write(to: file, atomically: true, encoding: .utf8)
        try await waitUntil(timeout: .seconds(5)) { phone.events.contains(.clipboardChanged("copiado en el Mac ñ")) }

        // Pasting from the iPhone: goes to the Mac's clipboard and ⌘V is pressed, without bouncing back.
        let before = phone.events.count
        #expect(try await phone.request(.setClipboard("desde el iPhone", paste: true)) == .ok)
        try await waitForInput("key v command")
        #expect(try String(contentsOf: file, encoding: .utf8) == "desde el iPhone")
        try await Task.sleep(for: .seconds(1))
        #expect(!phone.events.dropFirst(before).contains(.clipboardChanged("desde el iPhone")))

        // Closing the screen stops sharing.
        #expect(try await phone.request(.stopScreen) == .ok)
        try "ya no".write(to: file, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .seconds(1))
        #expect(!phone.events.contains(.clipboardChanged("ya no")))
        phone.leave()
    }

    @Test func thePhoneHearsTheMac() async throws {
        E2E.clearInputLog()
        let phone = try await pairedPhone()
        let meter = try #require(phone.listen())
        #expect(try await phone.request(.setMacSound(true)) == .ok)
        // 20 ms per packet: about 75 arrive in a second and a half.
        try await waitUntil(timeout: .seconds(10)) { meter.loudPackets >= 50 }
        try await waitForInput("sound start")

        #expect(try await phone.request(.setMacSound(false)) == .ok)
        try await waitForInput("sound stop")
        let after = meter.packets
        try await Task.sleep(for: .milliseconds(300))
        #expect(meter.packets - after <= 3, "Sound kept arriving")
        phone.leave()
    }

    @Test func soundStopsWhenThePhoneLeaves() async throws {
        E2E.clearInputLog()
        let phone = try await pairedPhone()
        _ = phone.listen()
        #expect(try await phone.request(.setMacSound(true)) == .ok)
        try await waitForInput("sound start")
        phone.leave()
        try await waitUntil(timeout: .seconds(15)) { E2E.inputLines().contains("sound stop") }
    }

    @Test func thePhoneMicrophoneReachesTheMac() async throws {
        E2E.clearInputLog()
        let missing = E2E.folder.appendingPathComponent("test-missing-permissions")
        defer { try? FileManager.default.removeItem(at: missing) }
        let phone = try await pairedPhone()

        // Without the virtual microphone installed, the Mac says so clearly.
        try "microphone".write(to: missing, atomically: true, encoding: .utf8)
        do {
            _ = try await phone.request(.setPhoneMicrophone(true))
            Issue.record("Accepted the microphone without it being installed")
        } catch {
            #expect("\(error)".contains("Instalar"))
        }
        try FileManager.default.removeItem(at: missing)

        #expect(try await phone.request(.setPhoneMicrophone(true)) == .ok)
        try await waitForInput("microphone start")
        await phone.speak(seconds: 0.5)
        try await waitForInput("microphone receiving")
        #expect(try await phone.request(.setPhoneMicrophone(false)) == .ok)
        try await waitForInput("microphone stop")
        phone.leave()
    }

    @Test func missingPermissionsAreReportedAndTheAssistantOpens() async throws {
        E2E.clearInputLog()
        let missing = E2E.folder.appendingPathComponent("test-missing-permissions")
        defer { try? FileManager.default.removeItem(at: missing) }
        let phone = try await pairedPhone()
        #expect(try await phone.request(.screenPermissions) == .permissions(.init(screenRecording: true, accessibility: true)))

        try "screen\naccessibility".write(to: missing, atomically: true, encoding: .utf8)
        #expect(try await phone.request(.screenPermissions) == .permissions(.init(screenRecording: false, accessibility: false)))
        // Without Screen Recording you can't watch, and the assistant opens on its own on the Mac.
        do {
            _ = try await phone.request(.startScreen())
            Issue.record("Started sharing without permission")
        } catch {
            #expect("\(error)".contains("Grabación de pantalla"))
        }
        try await waitForInput("permissions assistant")

        // With only Accessibility pending you can watch, but not control.
        E2E.clearInputLog()
        try "accessibility".write(to: missing, atomically: true, encoding: .utf8)
        let info = try await startScreen(phone)
        #expect(!info.canControl)
        try await waitForInput("permissions assistant")
        #expect(try await phone.request(.stopScreen) == .ok)

        // And the iPhone can open the assistant whenever it wants.
        E2E.clearInputLog()
        #expect(try await phone.request(.showPermissionsAssistant) == .ok)
        try await waitForInput("permissions assistant")
        phone.leave()
    }

    @Test func choosingAnotherDisplaySwitchesTheVideo() async throws {
        E2E.clearInputLog()
        let phone = try await pairedPhone()
        let counter = try #require(phone.watchScreen())
        _ = try await startScreen(phone)
        guard case .screen(let info) = try await phone.request(.startScreen(displayID: 2)) else {
            Issue.record("Didn't switch displays")
            return
        }
        #expect(info.displayID == 2)
        #expect(info.width == 1920 && info.height == 1080)
        try await waitUntil(timeout: .seconds(15)) { counter.lastSize == CGSize(width: 1920, height: 1080) }
        // The first capture is released: nobody is watching it anymore.
        try await waitForInput("screen stop 1")
        #expect(E2E.inputLines().contains("screen start 2"))
        // And the mouse goes to the display being watched.
        try phone.send(.click(.left, x: 0.5, y: 0.5, count: 1))
        try await waitForInput("click left 0.50 0.50 x1")
        #expect(try await phone.request(.stopScreen) == .ok)
        try await waitForInput("screen stop 2")
        phone.leave()
    }

    @Test func closingTheLidMovesToTheDisplayThatIsLeft() async throws {
        E2E.clearInputLog()
        let displays = E2E.folder.appendingPathComponent("test-displays")
        defer { try? FileManager.default.removeItem(at: displays) }
        let phone = try await pairedPhone()
        _ = try await startScreen(phone)

        // Lid closed with a monitor: the built-in display goes away and the iPhone switches to the monitor.
        try "2".write(to: displays, atomically: true, encoding: .utf8)
        try await waitUntil(timeout: .seconds(10)) {
            phone.events.contains { if case .screenChanged(let info, _) = $0 { info.displayID == 2 } else { false } }
        }
        let note = phone.events.compactMap { if case .screenChanged(_, let note) = $0 { note } else { nil } }.last
        #expect(note?.contains("Pantalla integrada") == true)
        try await waitForInput("screen start 2")

        // No display at all (lid closed, no monitor): it stops and explains why.
        try "".write(to: displays, atomically: true, encoding: .utf8)
        try await waitUntil(timeout: .seconds(10)) {
            phone.events.contains { if case .screenStopped = $0 { true } else { false } }
        }
        let stopped = phone.events.last { if case .screenStopped = $0 { true } else { false } }
        guard case .screenStopped(let reason)? = stopped else { return }
        #expect(reason.contains("tapa cerrada"))
        try await waitForInput("screen stop 2")
        phone.leave()
    }

    @Test func mouseAndKeyboardOnlyWhileWatching() async throws {
        E2E.clearInputLog()
        let phone = try await pairedPhone()
        // Before the screen is requested, the Mac ignores the mouse.
        try phone.send(.click(.left, x: 0.1, y: 0.1, count: 1))
        try await Task.sleep(for: .milliseconds(500))
        #expect(E2E.inputLines().isEmpty)

        _ = try await startScreen(phone)
        try phone.send(.click(.left, x: 0.25, y: 0.75, count: 2))
        try phone.send(.move(x: 5, y: -1)) // off screen: gets clamped
        try phone.send(.text("Hola ñ 👋"))
        try phone.send(.key(.character("c"), modifiers: [.command]))
        try phone.send(.scroll(dx: 0, dy: 40, x: 0.5, y: 0.5))
        try await waitForInput("scroll 0.00 40.00")
        #expect(E2E.inputLines() == [
            "screen start 1",
            "click left 0.25 0.75 x2",
            "move 1.00 0.00",
            "text Hola ñ 👋",
            "key c command",
            "scroll 0.00 40.00"
        ])

        #expect(try await phone.request(.stopScreen) == .ok)
        try await waitForInput("screen stop 1")
        try phone.send(.text("ya no"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!E2E.inputLines().contains("text ya no"))
        phone.leave()
    }

    @Test func closingTheConnectionStopsSharing() async throws {
        E2E.clearInputLog()
        let phone = try await pairedPhone()
        _ = try await startScreen(phone)
        phone.closeLink()
        try await waitUntil(timeout: .seconds(15)) { E2E.inputLines().contains("screen stop 1") }
        phone.leave()
    }

    @Test func twoViewersShareOneCapture() async throws {
        E2E.clearInputLog()
        let first = try await pairedPhone(name: "Uno")
        let second = try await pairedPhone(name: "Dos")
        let firstFrames = try #require(first.watchScreen())
        let secondFrames = try #require(second.watchScreen())
        _ = try await startScreen(first)
        _ = try await startScreen(second)
        try await waitUntil(timeout: .seconds(15)) { firstFrames.count >= 2 && secondFrames.count >= 2 }
        #expect(E2E.inputLines().filter { $0 == "screen start 1" }.count == 1)

        #expect(try await first.request(.stopScreen) == .ok)
        let before = secondFrames.count
        try await waitUntil(timeout: .seconds(5)) { secondFrames.count > before + 2 }
        #expect(!E2E.inputLines().contains("screen stop 1"))

        #expect(try await second.request(.stopScreen) == .ok)
        try await waitForInput("screen stop 1")
        first.leave()
        second.leave()
    }
}
