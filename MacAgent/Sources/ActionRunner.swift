import Darwin
import Foundation
import RemoteKit

/// Quick actions defined on the Mac (actions.json). The iPhone can only run
/// the ones listed here, by id: it never sends the command itself.
struct ActionDefinition: Codable, Equatable {
    var id: String
    var title: String
    var symbol: String
    var command: String
    var confirm: Bool?
    /// Maximum run time in seconds (60 by default, at most `ActionRunner.maxTimeout`).
    var timeout: Double?

    var quickAction: QuickAction {
        QuickAction(id: id, title: title, symbol: symbol, confirm: confirm ?? false)
    }
}

enum ActionRunner {
    static let maxOutputBytes = 16 * 1024
    /// The iPhone waits 90 s for the reply: the action has to finish before then.
    static let maxTimeout: Double = 80
    static let defaultTimeout: Double = 60

    /// The data volume (on APFS, «/» is just the system and takes up almost nothing).
    static let diskCommand = #"df -h /System/Volumes/Data | awk 'NR==2 {print "Tamaño: " $2; print "Usado: " $3; print "Libre: " $4; print "Ocupado: " $5}'"#
    /// The processes using the most CPU, with the app name rather than the full path.
    static let processesCommand = #"ps -Aco pcpu=CPU,pmem=Memoria,comm=Proceso -r | head -11 | awk 'NR==1 {print; next} {cpu=$1; mem=$2; $1=""; $2=""; sub(/^ +/, ""); printf "%s%% %s%% %s\n", cpu, mem, $0}'"#
    /// The apps using the most memory (RSS), with the size already human-readable.
    static let memoryProcessesCommand = #"ps -Aco rss=,comm= -m | head -10 | awk 'BEGIN {print "Memoria Proceso"} {kb=$1; $1=""; sub(/^ +/, ""); if (kb >= 1048576) {size=sprintf("%.1fGB", kb/1048576); sub(/\./, ",", size)} else size=sprintf("%dMB", kb/1024); print size, $0}'"#

    /// The built-in tools that are terminal commands (they can't be edited or deleted from
    /// actions.json). nil for the ones the agent computes itself (memory, battery).
    static func tool(_ tool: MacTool) -> ActionDefinition? {
        switch tool {
        case .memory, .battery, .diskDetails, .cpu:
            nil
        case .memoryProcesses:
            ActionDefinition(id: "tool.memory-processes", title: L("Memoria por app"), symbol: "memorychip", command: memoryProcessesCommand)
        case .processes:
            ActionDefinition(id: "tool.processes", title: L("Procesos"), symbol: "cpu", command: processesCommand)
        }
    }

    /// Commands from earlier versions that update themselves if nobody has touched them.
    static let replacedDefaults = ["df -h / | tail -1": diskCommand]

    /// The sample actions shipped in earlier versions. Disk, processes and trash now live
    /// in the iPhone's cards: if they're still unchanged, they're removed.
    static let retiredDefaults: [String: Set<String>] = [
        "disk": [diskCommand, "df -h / | tail -1"],
        "top-cpu": ["ps -Ao pcpu,comm -r | head -8"],
        "open-claude": ["open -a Claude"],
        "empty-trash": [#"osascript -e 'tell application "Finder" to empty trash'"#],
    ]

    /// No sample actions: the useful ones are already in the iPhone's cards. Yours go in actions.json.
    static let defaults: [ActionDefinition] = []

    static func load() -> [ActionDefinition] {
        let url = AgentPaths.actions
        if !FileManager.default.fileExists(atPath: url.path) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try? encoder.encode(defaults).write(to: url, options: [.atomic])
        }
        guard let data = try? Data(contentsOf: url),
              var actions = try? JSONDecoder().decode([ActionDefinition].self, from: data)
        else { return [] }
        let kept = actions.filter { action in retiredDefaults[action.id]?.contains(action.command) != true }
        if kept.count != actions.count {
            actions = kept
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try? encoder.encode(actions).write(to: url, options: [.atomic])
        }
        // A duplicate id would make it ambiguous what runs: we keep the first one.
        var seen = Set<String>()
        return actions.filter { seen.insert($0.id).inserted }.map { action in
            var action = action
            if let updated = replacedDefaults[action.command] { action.command = updated }
            return action
        }
    }

    static func effectiveTimeout(_ requested: Double?) -> Double {
        guard let requested, requested.isFinite else { return defaultTimeout }
        return min(max(requested, 1), maxTimeout)
    }

    /// Runs the action with a login zsh (so it gets your PATH) off the main thread.
    static func run(_ action: ActionDefinition) async -> ActionResult {
        // The global queue doesn't carry the language of the iPhone being answered: it goes along by hand.
        let language = Localization.requestLanguage
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                Localization.$requestLanguage.withValue(language) {
                    continuation.resume(returning: localizeToolOutput(runBlocking(action), command: action.command))
                }
            }
        }
    }

    /// The built-in tools print fixed Spanish table headers («Memoria», «Proceso») and a decimal
    /// comma: translated text never goes into a shell command, so they're adapted here, afterwards,
    /// to the language being answered in. Everything else in the output is left as it is.
    static func localizeToolOutput(_ result: ActionResult, command: String) -> ActionResult {
        guard command == processesCommand || command == memoryProcessesCommand else { return result }
        var lines = result.output.components(separatedBy: "\n")
        guard let header = lines.first, !header.isEmpty else { return result }
        // The iPhone splits the header on spaces: a translated header must stay one word.
        let headers = ["Memoria": L("Memoria"), "Proceso": L("Proceso")].mapValues {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        }
        lines[0] = header.components(separatedBy: " ").map { headers[$0] ?? $0 }.joined(separator: " ")
        // «1,5GB» → «1.5GB» in languages that use a decimal point.
        let separator = Localization.currentLocale.decimalSeparator ?? ","
        if command == memoryProcessesCommand, separator != "," {
            for index in lines.indices.dropFirst() {
                guard let space = lines[index].firstIndex(of: " ") else { continue }
                let size = lines[index][..<space]
                guard size.hasSuffix("GB"), size.contains(",") else { continue }
                lines[index] = size.replacingOccurrences(of: ",", with: separator) + lines[index][space...]
            }
        }
        var result = result
        result.output = lines.joined(separator: "\n")
        return result
    }

    // MARK: - Execution

    /// Starts the command in its own process group: when the timeout expires the whole group
    /// is killed (including anything it spawned through pipes or in the background).
    private static func runBlocking(_ action: ActionDefinition) -> ActionResult {
        let start = Date()
        let timeout = effectiveTimeout(action.timeout)

        func failure(_ message: String) -> ActionResult {
            ActionResult(actionID: action.id, exitCode: -1, output: message, truncated: false,
                         duration: Date().timeIntervalSince(start))
        }

        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return failure(L("No se pudo preparar la ejecución.")) }
        let readFD = fds[0], writeFD = fds[1]

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, 1)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, 2)
        posix_spawn_file_actions_addchdir_np(&fileActions, FileManager.default.homeDirectoryForCurrentUser.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setpgroup(&attributes, 0)
        // CLOEXEC_DEFAULT: the command doesn't inherit the agent's open sockets or files.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let arguments = ["/bin/zsh", "-lc", action.command].map { strdup($0) }
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/zsh", &fileActions, &attributes, arguments + [nil], environ)
        close(writeFD)
        guard spawned == 0 else {
            close(readFD)
            return failure(String(cString: strerror(spawned)))
        }

        let reader = OutputReader(fd: readFD, limit: maxOutputBytes)
        reader.start()

        var status: Int32 = 0
        var timedOut = false
        let deadline = start.addingTimeInterval(timeout)
        while waitpid(pid, &status, WNOHANG) == 0 {
            if Date() >= deadline {
                timedOut = true
                kill(-pid, SIGTERM)
                let hardDeadline = Date().addingTimeInterval(2)
                while waitpid(pid, &status, WNOHANG) == 0 {
                    if Date() >= hardDeadline {
                        kill(-pid, SIGKILL)
                        waitpid(pid, &status, 0)
                        break
                    }
                    usleep(20_000)
                }
                kill(-pid, SIGKILL) // whatever is left of the group
                break
            }
            usleep(20_000)
        }

        // If the command left something in the background with the output still open, we don't wait for it.
        let (data, truncated) = reader.finish(grace: 0.5)
        var text = String(decoding: data, as: UTF8.self)
        if timedOut { text += (text.isEmpty ? "" : "\n") + L("[Cancelada: superó \(Int(timeout)) s]") }

        let exited = status & 0x7f == 0
        let exitCode = exited ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return ActionResult(
            actionID: action.id, exitCode: exitCode, output: text, truncated: truncated,
            duration: Date().timeIntervalSince(start)
        )
    }
}

/// Reads the command's output on a separate thread, up to `limit` bytes.
private final class OutputReader: @unchecked Sendable {
    private let fd: Int32
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()
    private var truncated = false
    private var stop = false
    private let done = DispatchSemaphore(value: 0)

    init(fd: Int32, limit: Int) {
        self.fd = fd
        self.limit = limit
    }

    func start() {
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            while true {
                lock.lock(); let shouldStop = stop; lock.unlock()
                if shouldStop { break }
                let ready = poll(&pollFD, 1, 100)
                if ready < 0, errno == EINTR { continue }
                if ready <= 0 { continue }
                let count = read(fd, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { break }
                lock.lock()
                let room = limit - data.count
                if room > 0 { data.append(contentsOf: buffer.prefix(min(room, count))) }
                if count > room { truncated = true }
                lock.unlock()
            }
            close(fd)
            done.signal()
        }
    }

    /// Waits at most `grace` seconds for the output to close.
    func finish(grace: TimeInterval) -> (Data, Bool) {
        if done.wait(timeout: .now() + grace) == .timedOut {
            lock.lock(); stop = true; lock.unlock()
            done.wait()
        }
        lock.lock(); defer { lock.unlock() }
        return (data, truncated)
    }
}
