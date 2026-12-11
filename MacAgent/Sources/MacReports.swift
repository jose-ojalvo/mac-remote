import Darwin
import Foundation
import IOKit
import IOKit.ps
import RemoteKit

/// Fichas de disco, CPU, memoria y batería que calcula el propio agente. Salen como «Clave: valor» para
/// que el iPhone las enseñe como lista de datos (los valores que acaban en % llevan barra).
enum MacReports {
    static func run(_ tool: MacTool) async -> ActionResult {
        let started = Date()
        let text: String
        switch tool {
        case .memory: text = memory()
        case .cpu: text = await cpu()
        case .diskDetails: text = await Task.detached { disk() }.value
        case .battery: text = await Task.detached { battery() }.value
        default: text = "Herramienta no disponible."
        }
        return ActionResult(
            actionID: "tool.\(tool.rawValue)", exitCode: 0, output: text,
            truncated: false, duration: Date().timeIntervalSince(started)
        )
    }

    // MARK: - CPU

    static func cpu() async -> String {
        // El uso se mide como diferencia entre dos lecturas separadas medio segundo.
        let first = cpuTicks()
        try? await Task.sleep(for: .milliseconds(500))
        let second = cpuTicks()
        var lines: [String] = []
        if let brand = sysctlString("machdep.cpu.brand_string") { lines.append("Procesador: \(brand)") }
        if let first, let second {
            let total = Double(second.total &- first.total)
            if total > 0 {
                let user = Double(second.user &- first.user) / total
                let system = Double(second.system &- first.system) / total
                lines.append("Uso: \(percent(user + system))")
                lines.append("De apps: \(spaced(percent(user)))")
                lines.append("Del sistema: \(spaced(percent(system)))")
                lines.append("Sin usar: \(spaced(percent(max(0, 1 - user - system))))")
            }
        }
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 {
            let text = loads.map { String(format: "%.2f", $0).replacingOccurrences(of: ".", with: ",") }
            lines.append("Carga media (1, 5, 15 min): \(text[0]) · \(text[1]) · \(text[2])")
        }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        if let performance = sysctlInt("hw.perflevel0.physicalcpu"), let efficiency = sysctlInt("hw.perflevel1.physicalcpu") {
            lines.append("Núcleos: \(cores) (\(performance) de rendimiento y \(efficiency) de eficiencia)")
        } else {
            lines.append("Núcleos: \(cores)")
        }
        lines.append("Estado térmico: \(thermalName(ProcessInfo.processInfo.thermalState))")
        lines.append("Procesos: \(processCount().formatted())")
        return lines.joined(separator: "\n")
    }

    private struct CPUTicks { var user: UInt64; var system: UInt64; var total: UInt64 }

    private static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0) + UInt64(info.cpu_ticks.3)
        let system = UInt64(info.cpu_ticks.1)
        return CPUTicks(user: user, system: system, total: user + system + UInt64(info.cpu_ticks.2))
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Templado"
        case .serious: "Caliente (va más lento)"
        case .critical: "Crítico"
        @unknown default: "Desconocido"
        }
    }

    private static func processCount() -> Int {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return 0 }
        // El núcleo deja margen de sobra en el tamaño que pide; esta es la cuenta real.
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 16)
        size = processes.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &processes, &size, nil, 0) == 0 else { return 0 }
        return size / MemoryLayout<kinfo_proc>.stride
    }

    /// Solo la cifra principal lleva barra: las demás, con espacio, se quedan en texto.
    private static func spaced(_ value: String) -> String {
        value.replacingOccurrences(of: "%", with: " %")
    }

    // MARK: - Disco

    static func disk() -> String {
        let root = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedFormatDescriptionKey,
        ]
        guard let values = try? root.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity.map(UInt64.init), total > 0 else {
            return "No se pudo leer el disco del Mac."
        }
        // «Disponible» cuenta lo que macOS puede liberar solo (cachés, copias de iCloud…).
        let available = UInt64(max(values.volumeAvailableCapacityForImportantUsage ?? 0, 0))
        let free = UInt64(max(values.volumeAvailableCapacity ?? 0, 0))
        let used = total > available ? total - available : 0
        var lines: [String] = []
        if let name = values.volumeLocalizedName { lines.append("Volumen: \(name)") }
        lines.append("Capacidad: \(fileSize(total))")
        lines.append("Usado: \(fileSize(used))")
        lines.append("Ocupación: \(percent(Double(used) / Double(total)))")
        lines.append("Libre: \(fileSize(available))")
        if available > free + 1_000_000_000 {
            lines.append("Liberable por macOS: \(fileSize(available - free))")
        }
        if let trash = trashSize() { lines.append("Papelera: \(trash == 0 ? "Vacía" : fileSize(trash))") }
        let info = diskutilInfo()
        if let format = values.volumeLocalizedFormatDescription ?? info["File System Personality"] { lines.append("Formato: \(format)") }
        if info["Solid State"] == "Yes" { lines.append("Tipo: SSD\(info["Device Location"] == "Internal" ? " interno" : "")") }
        if let smart = info["SMART Status"] { lines.append("Estado SMART: \(smartName(smart))") }
        for volume in otherVolumes() { lines.append(volume) }
        return lines.joined(separator: "\n")
    }

    static func smartName(_ status: String) -> String {
        switch status {
        case "Verified": "Correcto"
        case "Failing": "Fallando: haz copia ya"
        case "Not Supported": "No disponible"
        default: status
        }
    }

    /// Lo que ocupa la papelera. nil si macOS no deja leerla (falta Acceso total al disco).
    private static func trashSize() -> UInt64? {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        guard let enumerator = FileManager.default.enumerator(
            at: trash, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [], errorHandler: { _, _ in false }
        ) else { return nil }
        guard (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) != nil else { return nil }
        var total: UInt64 = 0
        var files = 0
        for case let url as URL in enumerator {
            total += UInt64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
            files += 1
            if files > 50_000 { break }
        }
        return total
    }

    private static func diskutilInfo() -> [String: String] {
        let output = runTool("/usr/sbin/diskutil", ["info", "/"])
        var info: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            info[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return info
    }

    /// Discos externos y otros volúmenes visibles: «Nombre: 12 GB libres de 64 GB».
    private static func otherVolumes() -> [String] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsRootFileSystemKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsRootFileSystem != true,
                  let name = values.volumeLocalizedName, !name.contains(":"), !name.contains("="),
                  let total = values.volumeTotalCapacity, total > 0 else { return nil }
            let free = values.volumeAvailableCapacity ?? 0
            return "\(name): \(fileSize(UInt64(free))) libres de \(fileSize(UInt64(total)))"
        }
    }

    static func fileSize(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func runTool(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        guard (try? process.run()) != nil else { return "" }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    // MARK: - Memoria

    /// Las mismas cuentas que el Monitor de Actividad.
    struct Memory: Equatable {
        var total: UInt64
        var app: UInt64
        var wired: UInt64
        var compressed: UInt64
        var cached: UInt64
        var free: UInt64
        var used: UInt64 { app + wired + compressed }

        static func current() -> Memory? {
            var stats = vm_statistics64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
            let result = withUnsafeMutablePointer(to: &stats) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return nil }
            let page = UInt64(vm_kernel_page_size)
            let anonymous = UInt64(stats.internal_page_count), purgeable = UInt64(stats.purgeable_count)
            return Memory(
                total: ProcessInfo.processInfo.physicalMemory,
                app: (anonymous > purgeable ? anonymous - purgeable : 0) * page,
                wired: UInt64(stats.wire_count) * page,
                compressed: UInt64(stats.compressor_page_count) * page,
                cached: (UInt64(stats.external_page_count) + purgeable) * page,
                free: UInt64(stats.free_count) * page
            )
        }
    }

    static func memory() -> String {
        guard let memory = Memory.current() else { return "No se pudo leer la memoria del Mac." }
        var lines: [String] = []
        if let pressure = sysctlInt("kern.memorystatus_vm_pressure_level") {
            lines.append("Presión de memoria: \(pressureName(pressure))")
        }
        lines.append("Usada: \(size(memory.used)) de \(size(memory.total))")
        lines.append("Ocupación: \(percent(Double(memory.used) / Double(max(memory.total, 1))))")
        lines.append("Memoria de apps: \(size(memory.app))")
        lines.append("Memoria fija: \(size(memory.wired))")
        lines.append("Comprimida: \(size(memory.compressed))")
        lines.append("Archivos en caché: \(size(memory.cached))")
        lines.append("Libre: \(size(memory.free))")
        if let swap = swapUsage(), swap.total > 0 {
            lines.append("Swap usado: \(size(swap.used)) de \(size(swap.total))")
        } else {
            lines.append("Swap usado: Nada")
        }
        return lines.joined(separator: "\n")
    }

    /// 1 normal, 2 aviso (amarilla en el Monitor de Actividad), 4 crítica (roja).
    static func pressureName(_ level: Int) -> String {
        switch level {
        case 1: "Normal"
        case 2: "Alta"
        case 4: "Crítica"
        default: "Desconocida"
        }
    }

    private static func swapUsage() -> (used: UInt64, total: UInt64)? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return (usage.xsu_used, usage.xsu_total)
    }

    // MARK: - Batería

    static func battery() -> String {
        guard let summary = powerSource() else { return "Este Mac no tiene batería." }
        let registry = smartBattery() ?? [:]
        let data = registry["BatteryData"] as? [String: Any] ?? [:]
        let profiler = systemProfilerHealth()
        return BatteryFacts(summary: summary, registry: registry, data: data, profiler: profiler).lines().joined(separator: "\n")
    }

    struct PowerSummary {
        var level: Int
        var isCharging: Bool
        var onAC: Bool
        var fullyCharged: Bool
        var minutesToEmpty: Int?
        var minutesToFull: Int?
    }

    /// Junta lo que dicen IOPowerSources, el registro de la batería y system_profiler.
    struct BatteryFacts {
        var summary: PowerSummary
        var registry: [String: Any]
        var data: [String: Any]
        var profiler: (health: String?, maximum: String?)

        func lines() -> [String] {
            var lines: [String] = []
            lines.append("Estado: \(state)")
            lines.append("Carga: \(summary.level) %\(summary.fullyCharged ? " (completa)" : "")")
            if let time = timeText { lines.append(time) }

            if let maximum = profiler.maximum ?? estimatedMaximum {
                lines.append("Salud: \(maximum.replacingOccurrences(of: "\u{a0}", with: " ")) de la capacidad original")
            }
            if let health = profiler.health { lines.append("Condición: \(conditionName(health))") }
            if let cycles = int("CycleCount") {
                let design = int("DesignCycleCount9C")
                lines.append("Ciclos: \(cycles.formatted())" + (design.map { " de \($0.formatted()) previstos" } ?? ""))
            }
            if let full = int("NominalChargeCapacity", in: data) ?? int("AppleRawMaxCapacity"),
               let design = int("DesignCapacity", in: data) ?? int("DesignCapacity") {
                lines.append("Capacidad: \(full.formatted()) mAh de \(design.formatted()) mAh")
            }
            if let remaining = int("AppleRawCurrentCapacity") ?? int("RemainingCapacity", in: data) {
                lines.append("Carga actual: \(remaining.formatted()) mAh")
            }

            if let watts = systemWatts { lines.append("Consumo del Mac: \(watts)") }
            if let battery = batteryFlow { lines.append(battery) }
            if let millivolts = int("Voltage") {
                lines.append("Voltaje: \(String(format: "%.2f", Double(millivolts) / 1000).replacingOccurrences(of: ".", with: ",")) V")
            }
            if let temperature = int("Temperature") ?? int("Temperature", in: data) ?? int("VirtualTemperature", in: data) {
                lines.append("Temperatura: \(String(format: "%.1f", Double(temperature) / 100).replacingOccurrences(of: ".", with: ",")) °C")
            }
            if let adapter = registry["AdapterDetails"] as? [String: Any], summary.onAC {
                let watts = (adapter["Watts"] as? NSNumber)?.intValue
                if let watts, watts > 0 { lines.append("Cargador: \(watts) W") }
            }
            return lines
        }

        private var state: String {
            if summary.isCharging { return "Cargando" }
            if summary.onAC { return summary.fullyCharged ? "Enchufado, cargada" : "Enchufado, sin cargar" }
            return "Con batería"
        }

        private var timeText: String? {
            if summary.isCharging, let minutes = summary.minutesToFull { return "Hasta cargarse: \(duration(minutes))" }
            if !summary.onAC, let minutes = summary.minutesToEmpty { return "Tiempo restante: \(duration(minutes))" }
            return nil
        }

        /// Si system_profiler no responde: capacidad real frente a la de fábrica.
        private var estimatedMaximum: String? {
            guard let full = int("NominalChargeCapacity", in: data), let design = int("DesignCapacity", in: data), design > 0 else { return nil }
            return "\(Int((Double(full) / Double(design) * 100).rounded())) %"
        }

        /// Lo que gasta el Mac entero ahora mismo (sale del cargador, de la batería o de ambos).
        private var systemWatts: String? {
            let telemetry = registry["PowerTelemetryData"] as? [String: Any] ?? [:]
            guard let milliwatts = int("SystemLoad", in: telemetry), milliwatts > 0 else { return nil }
            return watts(Double(milliwatts) / 1000)
        }

        /// Lo que entra o sale de la batería: corriente en mA y potencia.
        private var batteryFlow: String? {
            guard let amperage = int("InstantAmperage") ?? int("Amperage"), let millivolts = int("Voltage") else { return nil }
            if amperage == 0 { return "Corriente: ni entra ni sale" }
            let power = watts(abs(Double(amperage) * Double(millivolts)) / 1_000_000)
            return amperage > 0
                ? "Corriente: entran \(amperage.formatted()) mA (\(power))"
                : "Corriente: salen \(abs(amperage).formatted()) mA (\(power))"
        }

        private func int(_ key: String, in dictionary: [String: Any]? = nil) -> Int? {
            let value = (dictionary ?? registry)[key]
            guard let number = value as? NSNumber else { return nil }
            // Los valores con signo (Amperage) llegan como enteros sin signo de 64 bits.
            return Int(truncatingIfNeeded: number.int64Value)
        }

        private func watts(_ value: Double) -> String {
            String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",") + " W"
        }

        private func duration(_ minutes: Int) -> String {
            minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
        }

        private func conditionName(_ health: String) -> String {
            switch health.lowercased() {
            case "good", "normal": "Normal"
            case "fair", "check battery": "Revisar"
            case "poor", "service battery", "service recommended": "Se recomienda revisión"
            default: health
            }
        }
    }

    private static func powerSource() -> PowerSummary? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let toEmpty = description[kIOPSTimeToEmptyKey] as? Int ?? -1
            let toFull = description[kIOPSTimeToFullChargeKey] as? Int ?? -1
            return PowerSummary(
                level: max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current,
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                onAC: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                fullyCharged: description[kIOPSIsChargedKey] as? Bool ?? false,
                minutesToEmpty: toEmpty > 0 ? toEmpty : nil,
                minutesToFull: toFull > 0 ? toFull : nil
            )
        }
        return nil
    }

    private static func smartBattery() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }

    /// La salud y la capacidad máxima, tal como las enseña Ajustes del Sistema.
    private static func systemProfilerHealth() -> (health: String?, maximum: String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPPowerDataType", "-json"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        guard (try? process.run()) != nil else { return (nil, nil) }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["SPPowerDataType"] as? [[String: Any]],
              let health = items.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return (nil, nil) }
        return (health["sppower_battery_health"] as? String, health["sppower_battery_health_maximum_capacity"] as? String)
    }

    // MARK: - Formato

    static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    static func percent(_ fraction: Double) -> String {
        // Sin espacio: así el iPhone lo reconoce como porcentaje y le pone barra.
        "\(Int((fraction * 100).rounded()))%"
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
