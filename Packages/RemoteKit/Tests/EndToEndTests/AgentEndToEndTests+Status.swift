import Foundation
@testable import RemoteKit
@testable import RemoteKitRTC
import Testing

// Status reports and the quick actions (scripts on the Mac).
extension AgentEndToEndTests {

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
         {"id":"empty-trash","title":"Vaciar","symbol":"trash",
          "command":"osascript -e 'tell application \\"Finder\\" to empty trash'","confirm":true},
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
        let trash = E2E.folder.appendingPathComponent("Trash", isDirectory: true)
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
            QuickAction(id: "b", title: "b", symbol: "terminal", confirm: true)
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
            action("path", "command -v zsh")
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
}
