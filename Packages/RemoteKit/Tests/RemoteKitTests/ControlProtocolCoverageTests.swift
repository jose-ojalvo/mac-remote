import Foundation
@testable import RemoteKit
import Testing

// Every control message round-trips, and statuses from older agents still decode.

@Suite struct ControlProtocolCoverageTests {
    static let status = MacStatus(
        hostName: "Mac", model: "Mac15,6", osVersion: "27.0", uptime: 99,
        battery: .init(level: 50, isCharging: false, onACPower: true, minutesRemaining: nil),
        cpuUsage: 0.5, memoryUsed: 8, memoryTotal: 16, diskFree: 1, diskTotal: 2,
        localAddresses: [], keepAwake: true, sampledAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    @Test func everyRequestResponseAndEventRoundTrips() throws {
        let requests: [ControlRequest] = [
            .status, .listActions, .runAction(id: "x"), .lockScreen, .sleepDisplay,
            .setKeepAwake(true), .setKeepAwake(false), .setLidClosedMode(true), .setLidClosedMode(false), .restart
        ]
        var full = Self.status
        full.fileVault = true
        full.lidClosed = .on
        let responses: [ControlResponse] = [
            .status(Self.status), .status(full), .actions([QuickAction(id: "a", title: "A", symbol: "cpu", confirm: true)]),
            .actionResult(ActionResult(actionID: "a", exitCode: 3, output: "ñ\n", truncated: true, duration: 1)),
            .ok, .failure("mal")
        ]
        for (index, request) in requests.enumerated() {
            let frame = ControlFrame.request(id: index, request)
            #expect(try ControlFrame(data: frame.encoded()) == frame)
        }
        for (index, response) in responses.enumerated() {
            let frame = ControlFrame.response(id: index, response)
            #expect(try ControlFrame(data: frame.encoded()) == frame)
        }
        let event = ControlFrame.event(.statusChanged(Self.status))
        #expect(try ControlFrame(data: event.encoded()) == event)
    }

    @Test func rejectsUnknownFrames() {
        for text in ["{}", "[]", "nada", #"{"request":{"id":1,"_1":{"formatDisk":{}}}}"#] {
            #expect(throws: (any Error).self) { try ControlFrame(data: Data(text.utf8)) }
        }
    }

    @Test func actionResultSuccessIsExitCodeZero() {
        #expect(ActionResult(actionID: "a", exitCode: 0, output: "", truncated: false, duration: 0).succeeded)
        #expect(!ActionResult(actionID: "a", exitCode: 1, output: "", truncated: false, duration: 0).succeeded)
        #expect(!ActionResult(actionID: "a", exitCode: -1, output: "", truncated: false, duration: 0).succeeded)
    }
}

/// A fake "Mac" that answers whatever arrives over the channel.

@Suite struct StatusCompatibilityTests {
    @Test func aStatusFromAnOlderAgentStillDecodes() throws {
        // No fileVault or lidClosed, as the previous agent version sent it.
        let json = #"""
        {"hostName":"Mac","model":"Mac15,6","osVersion":"27","uptime":1,"cpuUsage":0.1,"memoryUsed":1,"memoryTotal":2,
         "diskFree":1,"diskTotal":2,"localAddresses":[],"keepAwake":false,"sampledAt":0}
        """#
        let status = try ControlCoding.decoder.decode(MacStatus.self, from: Data(json.utf8))
        #expect(status.fileVault == nil && status.lidClosed == nil)
    }

    @Test(arguments: [
        (nil, false), (MacStatus.Battery(level: 15, isCharging: false, onACPower: true, minutesRemaining: nil), false),
        (MacStatus.Battery(level: 21, isCharging: false, onACPower: false, minutesRemaining: 90), false),
        (MacStatus.Battery(level: 20, isCharging: false, onACPower: false, minutesRemaining: 60), true),
        (MacStatus.Battery(level: 3, isCharging: false, onACPower: false, minutesRemaining: 5), true)
    ] as [(MacStatus.Battery?, Bool)])
    func lidClosedTurnsOffOnLowBatteryWithoutCharger(battery: MacStatus.Battery?, turnsOff: Bool) {
        #expect(LidClosedPolicy.shouldTurnOff(battery: battery) == turnsOff)
    }
}
