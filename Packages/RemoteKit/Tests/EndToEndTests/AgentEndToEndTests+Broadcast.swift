import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

// The iPhone's screen, shown on the Mac (what the ReplayKit extension does).
extension AgentEndToEndTests {
    /// Pushes a portrait «iPhone screen» into the broadcast until cancelled.
    private func feed(_ caster: ScreenCaster) -> Task<Void, Never> {
        Task {
            var frame: Int64 = 0
            while !Task.isCancelled {
                if let buffer = ScreenFrameSink.solidFrame(width: 390, height: 844, luma: UInt8(frame % 200 + 20)) {
                    caster.push(buffer, timestampNs: frame * 33_333_333, rotation: 0)
                }
                frame += 1
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    @Test func theIPhoneScreenIsShownOnTheMac() async throws {
        E2E.clearInputLog()
        let phone = try await pairedPhone()
        let server = try #require(E2E.server)
        let macKey = try #require(phone.macKey)
        let broadcast = DeviceIdentity()
        #expect(try await phone.request(.registerScreenCaster(publicKey: broadcast.publicKey)) == .ok)

        let caster = ScreenCaster(server: server, macKey: macKey, identity: broadcast)
        caster.start()
        let pusher = feed(caster)
        defer { pusher.cancel() }
        try await waitUntil(timeout: .seconds(20)) { caster.state == .live }
        do {
            try await waitUntil(timeout: .seconds(15)) { E2E.inputLines().contains("phone screen 390x844") }
        } catch {
            Issue.record("The Mac didn't show the iPhone's screen: \(E2E.inputLines())")
            throw error
        }
        #expect(E2E.inputLines().contains("phone screen on"))

        // Ending the broadcast closes the Mac's window.
        caster.stop()
        try await waitUntil(timeout: .seconds(10)) { E2E.inputLines().contains("phone screen off") }
        phone.leave()
    }

    @Test func anUnregisteredBroadcastIsRefused() async throws {
        let phone = try await pairedPhone()
        let server = try #require(E2E.server)
        let macKey = try #require(phone.macKey)
        // A key the Mac never saw can't even enter the room.
        let caster = ScreenCaster(server: server, macKey: macKey, identity: DeviceIdentity())
        caster.start()
        try await waitUntil(timeout: .seconds(15)) { caster.state == .refused }
        // Nor can a broadcast's key be one of the paired devices'.
        await #expect(throws: RemoteError.remote("El Mac no aceptó la emisión de pantalla de este iPhone.")) {
            try await phone.request(.registerScreenCaster(publicKey: macKey))
        }
        phone.leave()
    }
}
