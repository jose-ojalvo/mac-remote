import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

/// The real Mac agent (test mode) + the local signaling server + a test iPhone that uses
/// the same code as the app. scripts/test-all.sh starts all of it.
@MainActor
@Suite(.serialized, .enabled(if: E2E.isConfigured, "Requires scripts/test-all.sh"))
struct AgentEndToEndTests {

    // MARK: Helpers

    private func pairedPhone(name: String = "iPhone de pruebas", connect: Bool = true) async throws -> TestPhone {
        let phone = TestPhone(name: name)
        let invite = try await E2E.nextInvite(after: nil)
        let outcome = try await phone.pair(with: invite)
        #expect(outcome == .accepted(invite.macName))
        if connect { #expect(try await phone.connect()) }
        return phone
    }

    private func run(_ phone: TestPhone, _ id: String, timeout: Duration = .seconds(90)) async throws -> ActionResult {
        guard case .actionResult(let result) = try await phone.request(.runAction(id: id), timeout: timeout) else {
            throw RemoteError.remote("Respuesta inesperada")
        }
        return result
    }

    private func action(_ id: String, _ command: String, timeout: Double? = nil, confirm: Bool = false) -> [String: Any] {
        var action: [String: Any] = ["id": id, "title": id, "symbol": "terminal", "command": command, "confirm": confirm]
        if let timeout { action["timeout"] = timeout }
        return action
    }

    // MARK: Pairing

    @Test func pairingWithTheQRWorksAndIsRemembered() async throws {
        let phone = TestPhone(name: "iPhone 16 de José")
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        #expect(E2E.trustedIDs().contains(phone.identity.deviceID))
        // The Mac showed the same code the iPhone shows.
        #expect(phone.codeShownOnMac == phone.code(for: invite))
        phone.leave()
    }

    @Test func rejectingOnTheMacRejectsAndBurnsTheLink() async throws {
        let phone = TestPhone(name: "Intruso")
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite, decision: .deny) == .rejected("Se rechazó en el Mac."))
        #expect(!E2E.trustedIDs().contains(phone.identity.deviceID))
        // That link can't even get into the room anymore.
        let retry = TestPhone()
        #expect(try await retry.pair(with: invite) == .refusedByServer)
        phone.leave()
        retry.leave()
    }

    @Test func nobodyAnsweringOnTheMacRejects() async throws {
        let phone = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite, decision: nil) == .rejected("No se confirmó en el Mac a tiempo."))
        #expect(!E2E.trustedIDs().contains(phone.identity.deviceID))
        phone.leave()
    }

    @Test func aSecondPhoneWhileTheMacIsConfirmingIsTurnedAway() async throws {
        let invite = try await E2E.nextInvite(after: nil)
        let first = TestPhone(name: "Primero")
        let pending = Task { try await first.pair(with: invite, decision: nil) }
        try await waitUntil(timeout: .seconds(10)) { E2E.pairingRequest()?["phone"] == first.identity.deviceID }

        let second = TestPhone(name: "Segundo")
        guard case .rejected(let reason) = try await second.pair(with: invite, decision: nil) else {
            Issue.record("The second one wasn't rejected")
            return
        }
        #expect(reason.contains("otro emparejamiento"))
        // The request shown on the Mac is still the first one's.
        #expect(E2E.pairingRequest()?["phone"] == first.identity.deviceID)
        try E2E.decide(true)
        #expect(try await pending.value == .accepted(invite.macName))
        #expect(!E2E.trustedIDs().contains(second.identity.deviceID))
        first.leave()
        second.leave()
    }

    @Test func aPhoneWithItsClockTenMinutesOffStillPairsAndConnects() async throws {
        let phone = TestPhone(clockSkew: 600)
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        #expect(abs((phone.clockOffset ?? 0) + 600) < 5)
        #expect(try await phone.connect())
        guard case .status = try await phone.request(.status) else { Issue.record("No status"); return }
        phone.leave()
    }

    @Test func aWrongTokenIsRejected() async throws {
        let phone = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        let outcome = try await phone.pair(with: invite, token: RandomBytes.make(16))
        #expect(outcome == .rejected("Código de emparejamiento incorrecto."))
        #expect(!E2E.trustedIDs().contains(phone.identity.deviceID))
        phone.leave()
    }

    @Test func aUsedInviteCannotBeUsedAgain() async throws {
        let first = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await first.pair(with: invite) == .accepted(invite.macName))
        // The invite closes once used: the server no longer lets anyone in with it.
        let second = TestPhone()
        #expect(try await second.pair(with: invite) == .refusedByServer)
        #expect(!E2E.trustedIDs().contains(second.identity.deviceID))
        first.leave()
        second.leave()
    }

    @Test func aStrangerWhoKnowsTheMacCannotEvenEnterItsRoom() async throws {
        let stranger = TestPhone()
        stranger.know(try await E2E.nextInvite(after: nil))
        try await stranger.joinRoom(server: E2E.server!)
        #expect(stranger.notPaired)
    }

    @Test func anUnpairedPhoneWithTheLinkCannotOpenASession() async throws {
        // It joins the room with the QR password but hasn't paired: the Mac won't negotiate.
        let stranger = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        stranger.know(invite)
        try await stranger.joinRoom(server: E2E.server!, pass: invite.roomPass)
        #expect(!stranger.notPaired)
        #expect(try await stranger.connect(timeout: .seconds(4)) == false)
        #expect(!stranger.signalsFromMac.contains { if case .answer = $0 { true } else { false } })
        #expect(stranger.signalsFromMac.contains { if case .pairRejected = $0 { true } else { false } })
        stranger.leave()
    }

    @Test func repeatingTheSamePairingIsAccepted() async throws {
        // The Mac's reply got lost and the iPhone sends the same token again.
        let phone = TestPhone()
        let invite = try await E2E.nextInvite(after: nil)
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        #expect(try await phone.pair(with: invite) == .accepted(invite.macName))
        // Another iPhone with that link still can't.
        let other = TestPhone()
        #expect(try await other.pair(with: invite) == .refusedByServer)
        phone.leave()
        other.leave()
    }

    @Test func unpairRemovesTheTrust() async throws {
        let phone = try await pairedPhone()
        try phone.sendSignal(.unpair)
        try await waitUntil(timeout: .seconds(5)) { !E2E.trustedIDs().contains(phone.identity.deviceID) }
        // The server kicks it out of the room and the open session drops.
        try await waitUntil(timeout: .seconds(5)) { phone.notPaired }
        try await waitUntil(timeout: .seconds(20)) { phone.linkState != .connected }
        phone.leave()
        try await phone.joinRoom(server: E2E.server!)
        #expect(phone.notPaired)
    }

    // MARK: Status

    @Test func statusHasRealData() async throws {
        let phone = try await pairedPhone()
        guard case .status(let status) = try await phone.request(.status) else { Issue.record("No status"); return }
        #expect(!status.hostName.isEmpty)
        #expect(status.model.hasPrefix("Mac"))
        #expect(status.memoryTotal == ProcessInfo.processInfo.physicalMemory)
        #expect(status.memoryUsed > 0 && status.memoryUsed <= status.memoryTotal)
        #expect(status.diskTotal > 0 && status.diskFree <= status.diskTotal)
        #expect((0...1).contains(status.cpuUsage))
        #expect(abs(status.uptime - ProcessInfo.processInfo.systemUptime) < 60)
        #expect(abs(status.sampledAt.timeIntervalSinceNow) < 10)
        if let battery = status.battery { #expect((0...100).contains(battery.level)) }
        // FileVault is actually detected (fdesetup), so the iPhone warns correctly before restarting.
        let fileVault = shell("/usr/bin/fdesetup", ["isactive"]).hasPrefix("true")
        guard case .status(let later) = try await phone.request(.status) else { return }
        #expect(later.fileVault == fileVault)
        #expect(later.lidClosed != nil)
        phone.leave()
    }

    @Test func theMacPushesStatusWhileConnected() async throws {
        let phone = try await pairedPhone()
        try await waitUntil(timeout: .seconds(8)) { !phone.events.isEmpty }
        phone.leave()
    }

    @Test func junkOnTheChannelIsIgnored() async throws {
        let phone = try await pairedPhone()
        try phone.sendRaw(Data("basura".utf8))
        try phone.sendRaw(try ControlFrame.response(id: 1, .ok).encoded())
        try phone.sendRaw(Data(#"{"request":{"id":7,"_1":{"formatDisk":{}}}}"#.utf8))
        guard case .status = try await phone.request(.status) else { Issue.record("No response"); return }
        phone.leave()
    }

    // MARK: Quick actions

    @Test func noExampleActionsAndOldOnesAreRetired() async throws {
        let phone = try await pairedPhone()
        try? FileManager.default.removeItem(at: E2E.actionsFile)
        guard case .actions(let none) = try await phone.request(.listActions) else { Issue.record("No actions"); return }
        #expect(none.isEmpty)

        // The old examples are removed if nobody touched them; your own (and edited ones) stay.
        let old = """
        [{"id":"disk","title":"Espacio en disco","symbol":"internaldrive","command":"df -h / | tail -1"},
         {"id":"top-cpu","title":"Procesos","symbol":"cpu","command":"ps -Ao pcpu,comm -r | head -8"},
         {"id":"open-claude","title":"Abrir Claude","symbol":"sparkle","command":"open -a Claude"},
         {"id":"empty-trash","title":"Vaciar","symbol":"trash","command":"osascript -e 'tell application \\"Finder\\" to empty trash'","confirm":true},
         {"id":"mine","title":"Mía","symbol":"star","command":"echo mía"}]
        """
        try Data(old.utf8).write(to: E2E.actionsFile)
        guard case .actions(let kept) = try await phone.request(.listActions) else { return }
        #expect(kept.map(\.id) == ["mine"])
        phone.leave()
    }

    @Test func diskProcessesAndTrashFromTheCards() async throws {
        let phone = try await pairedPhone()
        guard case .actionResult(let disk) = try await phone.request(.macTool(.diskDetails)) else { Issue.record("No disk"); return }
        guard case .sections(let volumes) = ActionOutput(disk.output) else {
            Issue.record("Disk output isn't split by volume: \(disk.output)"); return
        }
        // Boot volume first; each volume gets its own block with the same fields.
        #expect(volumes.first?.title.hasSuffix("(arranque)") == true)
        #expect(volumes.filter { $0.title.hasSuffix("(arranque)") }.count == 1)
        for volume in volumes {
            let keys = volume.pairs.map(\.key)
            for key in ["Capacidad", "Usado", "Ocupación", "Libre", "Liberable por macOS", "Tipo"] {
                #expect(keys.contains(key), "Missing '\(key)' in \(volume.title)")
            }
            #expect(volume.pairs.first { $0.key == "Ocupación" }.flatMap { ActionOutput.percentage($0.value) } != nil)
        }

        guard case .actionResult(let cpu) = try await phone.request(.macTool(.cpu)) else { return }
        guard case .keyValues(let cpuFacts) = ActionOutput(cpu.output) else {
            Issue.record("CPU output isn't a key-value list: \(cpu.output)"); return
        }
        for key in ["Procesador", "Uso", "De apps", "Carga media (1, 5, 15 min)", "Núcleos", "Temperatura", "Estado térmico", "Procesos"] {
            #expect(cpuFacts.contains { $0.key == key }, "Missing '\(key)' in CPU")
        }
        // Only total usage gets a bar.
        #expect(cpuFacts.filter { ActionOutput.percentage($0.value) != nil }.map(\.key) == ["Uso"])
        guard case .actionResult(let processes) = try await phone.request(.macTool(.processes)) else { return }
        #expect(processes.succeeded)
        guard case .table(let table) = ActionOutput(processes.output) else {
            Issue.record("Processes output isn't a table: \(processes.output)"); return
        }
        #expect(table.headers == ["CPU", "Memoria", "Proceso"])
        #expect(table.rows.count == 10)
        phone.leave()
    }

    @Test func eachVolumeEmptiesItsOwnTrash() async throws {
        // In tests, the boot disk's trash is a folder inside the test directory.
        let trash = E2E.home!.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data(count: 3 * 1_048_576).write(to: trash.appendingPathComponent("grande.bin"))
        try FileManager.default.createDirectory(at: trash.appendingPathComponent("carpeta"), withIntermediateDirectories: true)
        try Data(count: 1_048_576).write(to: trash.appendingPathComponent("carpeta/dentro.bin"))

        let phone = try await pairedPhone()
        guard case .trashes(let trashes) = try await phone.request(.trashes) else { Issue.record("No trashes"); return }
        // Only the test one: trashes on your real disks aren't touched by the tests.
        #expect(trashes.count == 1)
        let boot = try #require(trashes.first)
        #expect(boot.volume == "/" && boot.title.hasSuffix("(arranque)"))
        #expect(boot.bytes >= 4 * 1_048_576)

        // The disk details say the same in that volume's block.
        guard case .actionResult(let disk) = try await phone.request(.macTool(.diskDetails)),
              case .sections(let volumes) = ActionOutput(disk.output) else { Issue.record("No disk"); return }
        #expect(volumes.first { $0.title == boot.title }?.pairs.first { $0.key == "Papelera" }?.value != "Vacía")

        // A volume the Mac doesn't have mounted is rejected.
        await #expect(throws: (any Error).self) { try await phone.request(.emptyTrash(volume: "/Volumes/NoExiste")) }
        guard case .trashEmptied(let result) = try await phone.request(.emptyTrash(volume: boot.volume)) else {
            Issue.record("Not emptied"); return
        }
        #expect(result.freed == boot.bytes)
        #expect(result.remainingItems == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        guard case .trashes(let after) = try await phone.request(.trashes) else { return }
        #expect(after.first?.bytes == 0)
        phone.leave()
    }

    @Test("The Mac answers each iPhone in that iPhone's language")
    func reportsComeInThePhonesLanguage() async throws {
        let phone = try await pairedPhone()
        #expect(try await phone.request(.setLanguage("en")) == .ok)
        guard case .actionResult(let memory) = try await phone.request(.macTool(.memory)),
              case .keyValues(let pairs) = ActionOutput(memory.output) else { Issue.record("No memory list"); return }
        #expect(pairs.map(\.key).contains("Memory pressure"), "Not in English: \(memory.output)")
        guard case .actionResult(let apps) = try await phone.request(.macTool(.memoryProcesses)),
              case .table(let table) = ActionOutput(apps.output) else { Issue.record("No table"); return }
        #expect(table.headers == ["Memory", "Process"])
        // English decimals use a point.
        #expect(!table.rows.contains { $0[0].contains(",") }, "\(table.rows)")

        // Back to Spanish on the same connection.
        #expect(try await phone.request(.setLanguage("es")) == .ok)
        guard case .actionResult(let again) = try await phone.request(.macTool(.memory)) else { return }
        #expect(again.output.contains("Presión de memoria"))
    }

    @Test func memoryAndBatteryFromTheCards() async throws {
        let phone = try await pairedPhone()
        guard case .actionResult(let memory) = try await phone.request(.macTool(.memory)) else { Issue.record("No memory"); return }
        guard case .keyValues(let pairs) = ActionOutput(memory.output) else {
            Issue.record("Memory output isn't a key-value list: \(memory.output)"); return
        }
        let keys = pairs.map(\.key)
        for key in ["Presión de memoria", "Usada", "Ocupación", "Memoria de apps", "Comprimida", "Swap usado"] {
            #expect(keys.contains(key), "Missing '\(key)' in \(keys)")
        }
        // Usage gets a bar.
        #expect(pairs.first { $0.key == "Ocupación" }.flatMap { ActionOutput.percentage($0.value) } != nil)

        guard case .actionResult(let apps) = try await phone.request(.macTool(.memoryProcesses)) else { return }
        guard case .table(let table) = ActionOutput(apps.output) else {
            Issue.record("Apps output isn't a table: \(apps.output)"); return
        }
        #expect(table.headers == ["Memoria", "Proceso"])
        #expect(table.rows.count == 10)
        #expect(table.numericColumns.contains(0))

        guard case .actionResult(let battery) = try await phone.request(.macTool(.battery)) else { return }
        #expect(battery.succeeded)
        if battery.output.contains("no tiene batería") {
            #expect(ActionOutput(battery.output) == .message("Este Mac no tiene batería."))
        } else {
            guard case .keyValues(let facts) = ActionOutput(battery.output) else {
                Issue.record("Battery output isn't a key-value list: \(battery.output)"); return
            }
            let names = facts.map(\.key)
            for key in ["Estado", "Carga", "Salud", "Ciclos", "Capacidad"] {
                #expect(names.contains(key), "Missing '\(key)' in \(names)")
            }
            // Charge doesn't get a "used" bar (100% would be red).
            #expect(facts.first { $0.key == "Carga" }.flatMap { ActionOutput.percentage($0.value) } == nil)
        }
        phone.leave()
    }

    @Test func editedActionsApplyWithoutRestarting() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([action("a", "echo a"), action("b", "echo b", confirm: true), action("a", "echo repetida")])
        guard case .actions(let actions) = try await phone.request(.listActions) else { Issue.record("No actions"); return }
        #expect(actions == [
            QuickAction(id: "a", title: "a", symbol: "terminal", confirm: false),
            QuickAction(id: "b", title: "b", symbol: "terminal", confirm: true),
        ])
        #expect(try await run(phone, "a").output == "a\n")

        // A broken actions.json leaves the list empty instead of crashing the agent.
        try Data("{roto".utf8).write(to: E2E.actionsFile)
        guard case .actions(let none) = try await phone.request(.listActions) else { return }
        #expect(none.isEmpty)
        phone.leave()
    }

    @Test func actionsReportExitCodesStderrAndUnicode() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([
            action("ok", "printf 'hola ñ 😀'"),
            action("fail", "echo fallo >&2; exit 3"),
            action("path", "command -v zsh"),
        ])
        let ok = try await run(phone, "ok")
        #expect(ok.succeeded && ok.output == "hola ñ 😀" && !ok.truncated)
        let fail = try await run(phone, "fail")
        #expect(fail.exitCode == 3 && fail.output == "fallo\n")
        #expect(try await run(phone, "path").succeeded)
        phone.leave()
    }

    @Test func unknownActionsAreRefused() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([action("ok", "true")])
        await #expect(throws: RemoteError.remote("Esa acción ya no existe en el Mac.")) {
            _ = try await phone.request(.runAction(id: "rm -rf ~"))
        }
        phone.leave()
    }

    @Test func outputIsCappedAt16KB() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([action("big", "yes x | head -c 40000")])
        let result = try await run(phone, "big")
        #expect(result.truncated)
        #expect(result.output.utf8.count == 16 * 1024)
        phone.leave()
    }

    @Test func timeoutKillsTheWholePipeline() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([action("slow", "sleep 31.25 | cat", timeout: 1)])
        let started = Date()
        let result = try await run(phone, "slow")
        #expect(Date().timeIntervalSince(started) < 6)
        #expect(!result.succeeded)
        #expect(result.output.contains("Cancelada"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(pgrep("sleep 31.25").isEmpty, "An orphaned process was left behind")
        phone.leave()
    }

    @Test func backgroundChildrenDoNotBlockTheAnswer() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([action("bg", "(sleep 32.25 &); echo lanzado")])
        let started = Date()
        let result = try await run(phone, "bg")
        #expect(Date().timeIntervalSince(started) < 4)
        #expect(result.succeeded && result.output.hasPrefix("lanzado"))
        for pid in pgrep("sleep 32.25") { kill(pid, SIGKILL) }
        phone.leave()
    }

    @Test func absurdTimeoutsAreClampedBelowThePhoneTimeout() async throws {
        let phone = try await pairedPhone()
        // 0 → at least 1 s. (The maximum, 80 s, stays below the iPhone's 90 s.)
        try E2E.writeActions([action("zero", "sleep 3; echo tarde", timeout: 0)])
        let result = try await run(phone, "zero")
        #expect(result.output.contains("Cancelada") && result.duration < 5)
        phone.leave()
    }

    @Test func actionsRunInParallel() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([action("one", "sleep 1; echo 1"), action("two", "sleep 1; echo 2")])
        let started = Date()
        async let first = run(phone, "one")
        async let second = run(phone, "two")
        let (a, b) = try await (first, second)
        #expect(a.output == "1\n" && b.output == "2\n")
        #expect(Date().timeIntervalSince(started) < 2.5)
        phone.leave()
    }

    @Test func actionsCannotReadTheAgentsStdin() async throws {
        let phone = try await pairedPhone()
        try E2E.writeActions([action("stdin", "cat; echo fin")])
        let result = try await run(phone, "stdin", timeout: .seconds(10))
        #expect(result.output == "fin\n")
        phone.leave()
    }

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
        let marker = E2E.home!.appendingPathComponent("restart-fails")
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

    // MARK: Screen

    private func startScreen(_ phone: TestPhone) async throws -> ScreenInfo {
        guard case .screen(let info) = try await phone.request(.startScreen()) else {
            throw RemoteError.remote("No empezó a compartir")
        }
        return info
    }

    private func waitForInput(_ line: String) async throws {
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
        let file = E2E.home!.appendingPathComponent("clipboard.txt")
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
        let missing = E2E.home!.appendingPathComponent("test-missing-permissions")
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
        let missing = E2E.home!.appendingPathComponent("test-missing-permissions")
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
        let displays = E2E.home!.appendingPathComponent("test-displays")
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
        guard case .screenStopped(let reason)? = phone.events.last(where: { if case .screenStopped = $0 { true } else { false } }) else { return }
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
            "scroll 0.00 40.00",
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

private func pgrep(_ pattern: String) -> [pid_t] {
    let output = shell("/usr/bin/pgrep", ["-f", pattern])
    return output.split(separator: "\n").compactMap { pid_t($0) }
}

private func pmsetAssertions() -> String {
    shell("/usr/bin/pmset", ["-g", "assertions"])
}

func shell(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    try? process.run()
    process.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}
