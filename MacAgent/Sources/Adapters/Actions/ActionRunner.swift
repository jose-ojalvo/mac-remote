import AgentCore
import Darwin
import Foundation
import RemoteKit

/// Runs the quick actions in actions.json with a login zsh, and keeps that file tidy.
struct ActionRunner: ActionRunning {
    static let maxOutputBytes = 16 * 1024

    func load() -> [ActionDefinition] {
        let url = AgentPaths.actions
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if !FileManager.default.fileExists(atPath: url.path) {
            try? encoder.encode(ActionCatalog.defaults).write(to: url, options: [.atomic])
        }
        guard let data = try? Data(contentsOf: url),
              let actions = try? JSONDecoder().decode([ActionDefinition].self, from: data)
        else { return [] }
        let kept = ActionCatalog.withoutRetired(actions)
        if kept.count != actions.count {
            try? encoder.encode(kept).write(to: url, options: [.atomic])
        }
        return ActionCatalog.runnable(kept)
    }

    /// Runs the action off the main thread.
    func run(_ action: ActionDefinition) async -> ActionResult {
        // The global queue doesn't carry the language of the iPhone being answered: it goes along by hand.
        let language = Localization.requestLanguage
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                Localization.$requestLanguage.withValue(language) {
                    continuation.resume(returning: Self.runBlocking(action))
                }
            }
        }
    }

    // MARK: - Execution

    /// Starts the command in its own process group: when the timeout expires the whole group
    /// is killed (including anything it spawned through pipes or in the background).
    private static func runBlocking(_ action: ActionDefinition) -> ActionResult {
        let start = Date()
        let timeout = action.effectiveTimeout

        func failure(_ message: String) -> ActionResult {
            ActionResult(actionID: action.id, exitCode: -1, output: message, truncated: false,
                         duration: Date().timeIntervalSince(start))
        }

        let process: (pid: pid_t, output: Int32)
        switch spawn(action.command) {
        case .success(let spawned): process = spawned
        case .failure(let error): return failure(error.message)
        }

        let reader = OutputReader(fd: process.output, limit: maxOutputBytes)
        reader.start()
        let (status, timedOut) = wait(for: process.pid, until: start.addingTimeInterval(timeout))

        // If the command left something in the background with the output still open, we don't wait for it.
        let (data, truncated) = reader.finish(grace: 0.5)
        // Lenient on purpose: output cut at the byte limit may end in half a character.
        // swiftlint:disable:next optional_data_string_conversion
        var text = String(decoding: data, as: UTF8.self)
        if timedOut { text += (text.isEmpty ? "" : "\n") + L("[Cancelada: superó \(Int(timeout)) s]") }

        let exited = status & 0x7f == 0
        let exitCode = exited ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return ActionResult(
            actionID: action.id, exitCode: exitCode, output: text, truncated: truncated,
            duration: Date().timeIntervalSince(start)
        )
    }

    private struct SpawnError: Error { var message: String }

    /// Starts `/bin/zsh -lc command` with stdin from /dev/null and stdout+stderr into a pipe.
    private static func spawn(_ command: String) -> Result<(pid: pid_t, output: Int32), SpawnError> {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return .failure(SpawnError(message: L("No se pudo preparar la ejecución."))) }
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

        let arguments = ["/bin/zsh", "-lc", command].map { strdup($0) }
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/zsh", &fileActions, &attributes, arguments + [nil], environ)
        close(writeFD)
        guard spawned == 0 else {
            close(readFD)
            return .failure(SpawnError(message: String(cString: strerror(spawned))))
        }
        return .success((pid, readFD))
    }

    /// Waits for the process; past the deadline, the whole group gets SIGTERM and, 2 s later, SIGKILL.
    private static func wait(for pid: pid_t, until deadline: Date) -> (status: Int32, timedOut: Bool) {
        var status: Int32 = 0
        while waitpid(pid, &status, WNOHANG) == 0 {
            if Date() >= deadline {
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
                return (status, true)
            }
            usleep(20_000)
        }
        return (status, false)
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
