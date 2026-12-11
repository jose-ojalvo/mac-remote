import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

// Power commands and the connection's life cycle.
extension AgentEndToEndTests {

    // MARK: Power

    @Test func powerCommandsReachTheMac() async throws {
        let phone = try await pairedPhone()
        let before = E2E.powerCommands().count
        #expect(try await phone.request(.lockScreen) == .ok)
        #expect(try await phone.request(.sleepDisplay) == .ok)
        #expect(try await phone.request(.restart) == .ok)
        try await waitUntil(timeout: .seconds(4)) { E2E.powerCommands().count == before + 3 }
        #expect(Array(E2E.powerCommands().suffix(3)) == ["lockScreen", "sleepDisplay", "restart"])
        phone.leave()
    }

    @Test func aRestartMacOSRefusesIsReportedAndTheAgentKeepsAnswering() async throws {
        let phone = try await pairedPhone()
        let marker = E2E.folder.appendingPathComponent("restart-fails")
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        let before = E2E.powerCommands().count

        let restart = Task { try await phone.request(.restart) }
        // While macOS "isn't answering", the agent keeps responding.
        try await Task.sleep(for: .milliseconds(300))
        let started = Date()
        guard case .status = try await phone.request(.status) else { Issue.record("No status"); return }
        #expect(Date().timeIntervalSince(started) < 1)

        await #expect(throws: RemoteError.self) { _ = try await restart.value }
        #expect(E2E.powerCommands().count == before)
        phone.leave()
    }

    @Test func keepAwakeCreatesAndReleasesARealAssertion() async throws {
        let phone = try await pairedPhone()
        guard case .status(let on) = try await phone.request(.setKeepAwake(true)) else { Issue.record("No status"); return }
        #expect(on.keepAwake)
        #expect(pmsetAssertions().contains("Mac Remote mantiene"))
        guard case .status(let off) = try await phone.request(.setKeepAwake(false)) else { return }
        #expect(!off.keepAwake)
        #expect(!pmsetAssertions().contains("Mac Remote mantiene"))
        // Asking for the same thing twice doesn't break anything.
        _ = try await phone.request(.setKeepAwake(false))
        phone.leave()
    }

    @Test func lidClosedModeNeedsThePermissionOnTheMac() async throws {
        let phone = try await pairedPhone()
        try? FileManager.default.removeItem(at: E2E.lidClosedMarker)
        guard case .status(let before) = try await phone.request(.status) else { Issue.record("No status"); return }
        #expect(before.lidClosed == .unavailable)
        await #expect(throws: RemoteError.self) { _ = try await phone.request(.setLidClosedMode(true)) }

        // With the permission installed (in tests, the lid-closed-available file) it turns on and off.
        try Data().write(to: E2E.lidClosedMarker)
        defer { try? FileManager.default.removeItem(at: E2E.lidClosedMarker) }
        let logged = E2E.powerCommands().count
        guard case .status(let on) = try await phone.request(.setLidClosedMode(true)) else { Issue.record("No status"); return }
        #expect(on.lidClosed == .on)
        guard case .status(let off) = try await phone.request(.setLidClosedMode(false)) else { return }
        #expect(off.lidClosed == .off)
        #expect(Array(E2E.powerCommands().dropFirst(logged)) == ["lidClosed on", "lidClosed off"])
        phone.leave()
    }

    // MARK: Connection

    @Test func reconnectingReplacesTheSession() async throws {
        let phone = try await pairedPhone()
        for _ in 0..<3 {
            #expect(try await phone.connect())
            guard case .status = try await phone.request(.status) else { Issue.record("No status"); return }
        }
        phone.leave()
    }

    @Test func twoPhonesAtOnce() async throws {
        let first = try await pairedPhone(name: "Uno")
        let second = try await pairedPhone(name: "Dos")
        async let a = first.request(.status)
        async let b = second.request(.status)
        let (ra, rb) = try await (a, b)
        if case .status = ra, case .status = rb {} else { Issue.record("One of them didn't respond") }
        first.leave()
        second.leave()
    }

    @Test func aSignalingDropDoesNotCutAnOpenSession() async throws {
        let phone = try await pairedPhone()
        // The iPhone loses the signaling server (flaky 4G) but the direct connection stays up.
        phone.leaveSignalingOnly()
        try await Task.sleep(for: .seconds(2))
        guard case .status = try await phone.request(.status) else { Issue.record("The session dropped"); return }
        phone.leave()
    }
}
