import Darwin
import Foundation
import RemoteKit

/// Acciones rápidas definidas en el Mac (actions.json). El iPhone solo puede lanzar
/// las que aparecen aquí, por su id: nunca manda el comando.
struct ActionDefinition: Codable, Equatable {
    var id: String
    var title: String
    var symbol: String
    var command: String
    var confirm: Bool?
    /// Segundos máximos de ejecución (por defecto 60, como mucho `ActionRunner.maxTimeout`).
    var timeout: Double?

    var quickAction: QuickAction {
        QuickAction(id: id, title: title, symbol: symbol, confirm: confirm ?? false)
    }
}

enum ActionRunner {
    static let maxOutputBytes = 16 * 1024
    /// El iPhone espera 90 s la respuesta: la acción tiene que acabar antes.
    static let maxTimeout: Double = 80
    static let defaultTimeout: Double = 60

    /// El volumen de datos (en APFS, «/» solo es el sistema y casi no ocupa).
    static let diskCommand = #"df -h /System/Volumes/Data | awk 'NR==2 {print "Tamaño: " $2; print "Usado: " $3; print "Libre: " $4; print "Ocupado: " $5}'"#
    /// Los procesos que más CPU usan, con el nombre de la app y no la ruta entera.
    static let processesCommand = #"ps -Aco pcpu=CPU,pmem=Memoria,comm=Proceso -r | head -11 | awk 'NR==1 {print; next} {cpu=$1; mem=$2; $1=""; $2=""; sub(/^ +/, ""); printf "%s%% %s%% %s\n", cpu, mem, $0}'"#
    /// Las apps que más memoria usan (RSS), con el tamaño ya legible.
    static let memoryProcessesCommand = #"ps -Aco rss=,comm= -m | head -10 | awk 'BEGIN {print "Memoria Proceso"} {kb=$1; $1=""; sub(/^ +/, ""); if (kb >= 1048576) {size=sprintf("%.1fGB", kb/1048576); sub(/\./, ",", size)} else size=sprintf("%dMB", kb/1024); print size, $0}'"#
    static let emptyTrashCommand = #"osascript -e 'tell application "Finder" to empty trash' && echo "Papelera vaciada""#

    /// Las herramientas fijas que son órdenes de terminal (no se pueden editar ni borrar desde
    /// actions.json). nil para las que el agente calcula él mismo (memoria, batería).
    static func tool(_ tool: MacTool) -> ActionDefinition? {
        switch tool {
        case .memory, .battery:
            nil
        case .memoryProcesses:
            ActionDefinition(id: "tool.memory-processes", title: "Memoria por app", symbol: "memorychip", command: memoryProcessesCommand)
        case .diskDetails:
            ActionDefinition(id: "tool.disk", title: "Disco", symbol: "internaldrive", command: diskCommand)
        case .processes:
            ActionDefinition(id: "tool.processes", title: "Procesos", symbol: "cpu", command: processesCommand)
        case .emptyTrash:
            // En las pruebas no se toca la papelera de verdad.
            ActionDefinition(
                id: "tool.empty-trash", title: "Vaciar la papelera", symbol: "trash",
                command: TestMode.isActive ? #"echo "Papelera vaciada""# : emptyTrashCommand, confirm: true
            )
        }
    }

    /// Comandos de versiones anteriores que se actualizan solos si nadie los ha tocado.
    static let replacedDefaults = ["df -h / | tail -1": diskCommand]

    /// Las acciones que venían de ejemplo en versiones anteriores. Ahora el disco, los procesos
    /// y la papelera están en las tarjetas del iPhone: si siguen tal cual, se quitan.
    static let retiredDefaults: [String: Set<String>] = [
        "disk": [diskCommand, "df -h / | tail -1"],
        "top-cpu": ["ps -Ao pcpu,comm -r | head -8"],
        "open-claude": ["open -a Claude"],
        "empty-trash": [#"osascript -e 'tell application "Finder" to empty trash'"#],
    ]

    /// Sin acciones de ejemplo: las útiles ya están en las tarjetas del iPhone. Las tuyas, en actions.json.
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
        // Un id repetido haría ambiguo qué se ejecuta: nos quedamos con el primero.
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

    /// Ejecuta la acción con zsh de login (para que tenga tu PATH) fuera del hilo principal.
    static func run(_ action: ActionDefinition) async -> ActionResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runBlocking(action))
            }
        }
    }

    // MARK: - Ejecución

    /// Lanza el comando en su propio grupo de procesos: al vencer el plazo se mata el grupo
    /// entero (también lo que haya lanzado con tuberías o en segundo plano).
    private static func runBlocking(_ action: ActionDefinition) -> ActionResult {
        let start = Date()
        let timeout = effectiveTimeout(action.timeout)

        func failure(_ message: String) -> ActionResult {
            ActionResult(actionID: action.id, exitCode: -1, output: message, truncated: false,
                         duration: Date().timeIntervalSince(start))
        }

        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return failure("No se pudo preparar la ejecución.") }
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
        // CLOEXEC_DEFAULT: el comando no hereda los sockets ni ficheros abiertos del agente.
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
                kill(-pid, SIGKILL) // lo que quede del grupo
                break
            }
            usleep(20_000)
        }

        // Si el comando dejó algo en segundo plano con la salida abierta, no lo esperamos.
        let (data, truncated) = reader.finish(grace: 0.5)
        var text = String(decoding: data, as: UTF8.self)
        if timedOut { text += (text.isEmpty ? "" : "\n") + "[Cancelada: superó \(Int(timeout)) s]" }

        let exited = status & 0x7f == 0
        let exitCode = exited ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return ActionResult(
            actionID: action.id, exitCode: exitCode, output: text, truncated: truncated,
            duration: Date().timeIntervalSince(start)
        )
    }
}

/// Lee la salida del comando en un hilo aparte, hasta `limit` bytes.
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

    /// Espera a que se cierre la salida como mucho `grace` segundos.
    func finish(grace: TimeInterval) -> (Data, Bool) {
        if done.wait(timeout: .now() + grace) == .timedOut {
            lock.lock(); stop = true; lock.unlock()
            done.wait()
        }
        lock.lock(); defer { lock.unlock() }
        return (data, truncated)
    }
}
