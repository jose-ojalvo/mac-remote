import Darwin
import Foundation
import IOKit
import IOKit.ps
import RemoteKit

/// Disk, CPU, memory and battery cards computed by the agent itself. They come out as «Key: value» so
/// the iPhone shows them as a data list (values ending in % get a bar).
enum MacReports {
    static func run(_ tool: MacTool) async -> ActionResult {
        let started = Date()
        let text: String
        switch tool {
        case .memory: text = memory()
        case .cpu: text = await cpu()
        case .diskDetails: text = await detached { disk() }
        case .battery: text = await detached { battery() }
        default: text = L("Herramienta no disponible.")
        }
        return ActionResult(
            actionID: "tool.\(tool.rawValue)", exitCode: 0, output: text,
            truncated: false, duration: Date().timeIntervalSince(started)
        )
    }

    /// Runs off the main thread, keeping the language of the iPhone being answered.
    private static func detached(_ work: @escaping @Sendable () -> String) async -> String {
        let language = Localization.requestLanguage
        return await Task.detached { Localization.$requestLanguage.withValue(language) { work() } }.value
    }

    // MARK: - CPU

    static func cpu() async -> String {
        // Usage is measured as the difference between two readings half a second apart.
        let first = cpuTicks()
        try? await Task.sleep(for: .milliseconds(500))
        let second = cpuTicks()
        var lines: [String] = []
        if let brand = sysctlString("machdep.cpu.brand_string") { lines.append(L("Procesador: \(brand)")) }
        if let first, let second {
            let total = Double(second.total &- first.total)
            if total > 0 {
                let user = Double(second.user &- first.user) / total
                let system = Double(second.system &- first.system) / total
                lines.append(L("Uso: \(percent(user + system))"))
                lines.append(L("De apps: \(spaced(percent(user)))"))
                lines.append(L("Del sistema: \(spaced(percent(system)))"))
                lines.append(L("Sin usar: \(spaced(percent(max(0, 1 - user - system))))"))
            }
        }
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 {
            let text = loads.map { decimal($0, digits: 2) }
            lines.append(L("Carga media (1, 5, 15 min): \(text[0]) · \(text[1]) · \(text[2])"))
        }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        if let performance = sysctlInt("hw.perflevel0.physicalcpu"), let efficiency = sysctlInt("hw.perflevel1.physicalcpu") {
            lines.append(L("Núcleos: \(cores) (\(performance) de rendimiento y \(efficiency) de eficiencia)"))
        } else {
            lines.append(L("Núcleos: \(cores)"))
        }
        if let temperature = Thermals.cpu() {
            lines.append(L("Temperatura: \(Thermals.text(temperature.average)) (máx. \(Thermals.text(temperature.maximum)))"))
        }
        lines.append(L("Estado térmico: \(thermalName(ProcessInfo.processInfo.thermalState))"))
        lines.append(L("Procesos: \(number(processCount()))"))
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
        case .nominal: L("Normal")
        case .fair: L("Templado")
        case .serious: L("Caliente (va más lento)")
        case .critical: L("Crítico")
        @unknown default: L("Desconocido")
        }
    }

    private static func processCount() -> Int {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return 0 }
        // The kernel leaves plenty of slack in the size it asks for; this is the real count.
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 16)
        size = processes.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &processes, &size, nil, 0) == 0 else { return 0 }
        return size / MemoryLayout<kinfo_proc>.stride
    }

    /// Only the main figure gets a bar: the others, with a space, stay as text.
    private static func spaced(_ value: String) -> String {
        value.replacingOccurrences(of: "%", with: " %")
    }

    // MARK: - Disk

    /// One block per volume («## Name»), all with the same data, starting with the boot volume.
    static func disk() -> String {
        let sections = TrashBin.volumes().compactMap(volume)
        return sections.isEmpty ? L("No se pudo leer el disco del Mac.") : sections.joined(separator: "\n\n")
    }

    private static func volume(_ volume: TrashBin.Volume) -> String? {
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeLocalizedFormatDescriptionKey, .volumeIsLocalKey, .volumeIsInternalKey,
        ]
        guard let values = try? volume.url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity.map(UInt64.init), total > 0 else { return nil }
        let free = UInt64(max(values.volumeAvailableCapacity ?? 0, 0))
        // «Libre» (free) counts what macOS can free up on its own (caches, iCloud copies…), like Finder.
        let important = values.volumeAvailableCapacityForImportantUsage.map { UInt64(max($0, 0)) } ?? 0
        let available = max(important, free)
        let used = total > available ? total - available : 0

        var lines = ["## \(volume.title)"]
        lines.append(L("Capacidad: \(fileSize(total))"))
        lines.append(L("Usado: \(fileSize(used))"))
        lines.append(L("Ocupación: \(percent(Double(used) / Double(total)))"))
        lines.append(L("Libre: \(fileSize(available))"))
        lines.append(available > free + 100_000_000 ? L("Liberable por macOS: \(fileSize(available - free))") : L("Liberable por macOS: Nada"))
        if let trash = TrashBin.size(of: volume) { lines.append(trash == 0 ? L("Papelera: Vacía") : L("Papelera: \(fileSize(trash))")) }
        if let format = values.volumeLocalizedFormatDescription { lines.append(L("Formato: \(format)")) }

        let isLocal = values.volumeIsLocal ?? true
        let info = isLocal ? diskutilInfo(volume.url.path) : [:]
        lines.append(L("Tipo: \(kind(info: info, isLocal: isLocal, isInternal: values.volumeIsInternal))"))
        if isLocal { lines.append(L("Estado SMART: \(smartName(info["SMART Status"] ?? "Not Supported"))")) }
        if volume.isBoot, let temperature = Thermals.internalSSD() { lines.append(L("Temperatura: \(Thermals.text(temperature))")) }
        return lines.joined(separator: "\n")
    }

    /// «SSD interno», «SSD externo (USB)», «Disco duro externo (Thunderbolt)», «En red»… (internal SSD, external SSD, external hard disk,
    /// network)
    static func kind(info: [String: String], isLocal: Bool, isInternal: Bool?) -> String {
        guard isLocal else { return L("En red") }
        let solid = info["Solid State"]
        let isInside = info["Device Location"].map { $0 == "Internal" } ?? isInternal ?? false
        // Whole phrases, so each language can order and inflect them its own way.
        var text: String
        if solid == "Yes" {
            text = isInside ? L("SSD interno") : L("SSD externo")
        } else if solid == "No" {
            text = isInside ? L("Disco duro interno") : L("Disco duro externo")
        } else if info["Virtual"] == "Yes" {
            text = isInside ? L("Imagen de disco interno") : L("Imagen de disco externo")
        } else {
            text = isInside ? L("Disco interno") : L("Disco externo")
        }
        if !isInside, let bus = info["Protocol"], !bus.isEmpty, bus != "Disk Image" { text += " (\(bus))" }
        return text
    }

    static func smartName(_ status: String) -> String {
        switch status {
        case "Verified": L("Correcto")
        case "Failing": L("Fallando: haz copia ya")
        case "Not Supported": L("No disponible")
        default: status
        }
    }

    private static func diskutilInfo(_ path: String) -> [String: String] {
        let output = runTool("/usr/sbin/diskutil", ["info", path])
        var info: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            info[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return info
    }

    static func fileSize(_ bytes: UInt64) -> String {
        Int64(bytes).formatted(.byteCount(style: .file).locale(Localization.currentLocale))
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

    // MARK: - Memory

    /// The same figures as Activity Monitor.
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
        guard let memory = Memory.current() else { return L("No se pudo leer la memoria del Mac.") }
        var lines: [String] = []
        if let pressure = sysctlInt("kern.memorystatus_vm_pressure_level") {
            lines.append(L("Presión de memoria: \(pressureName(pressure))"))
        }
        lines.append(L("Usada: \(size(memory.used)) de \(size(memory.total))"))
        lines.append(L("Ocupación: \(percent(Double(memory.used) / Double(max(memory.total, 1))))"))
        lines.append(L("Memoria de apps: \(size(memory.app))"))
        lines.append(L("Memoria fija: \(size(memory.wired))"))
        lines.append(L("Comprimida: \(size(memory.compressed))"))
        lines.append(L("Archivos en caché: \(size(memory.cached))"))
        lines.append(L("Libre: \(size(memory.free))"))
        if let swap = swapUsage(), swap.total > 0 {
            lines.append(L("Swap usado: \(size(swap.used)) de \(size(swap.total))"))
        } else {
            lines.append(L("Swap usado: Nada"))
        }
        return lines.joined(separator: "\n")
    }

    /// 1 normal, 2 warning (yellow in Activity Monitor), 4 critical (red).
    static func pressureName(_ level: Int) -> String {
        switch level {
        case 1: L("Normal")
        case 2: L("Alta")
        case 4: L("Crítica")
        default: L("Desconocida")
        }
    }

    private static func swapUsage() -> (used: UInt64, total: UInt64)? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return (usage.xsu_used, usage.xsu_total)
    }

    // MARK: - Battery

    static func battery() -> String {
        guard let summary = powerSource() else { return L("Este Mac no tiene batería.") }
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

    /// Combines what IOPowerSources, the battery registry and system_profiler report.
    struct BatteryFacts {
        var summary: PowerSummary
        var registry: [String: Any]
        var data: [String: Any]
        var profiler: (health: String?, maximum: String?)

        func lines() -> [String] {
            var lines: [String] = []
            lines.append(L("Estado: \(state)"))
            lines.append(summary.fullyCharged ? L("Carga: \(summary.level) % (completa)") : L("Carga: \(summary.level) %"))
            if let time = timeText { lines.append(time) }

            if let maximum = profiler.maximum ?? estimatedMaximum {
                let percentage = maximum.replacingOccurrences(of: "\u{a0}", with: " ")
                lines.append(L("Salud: \(percentage) de la capacidad original"))
            }
            if let health = profiler.health { lines.append(L("Condición: \(conditionName(health))")) }
            if let cycles = int("CycleCount") {
                let design = int("DesignCycleCount9C")
                lines.append(design.map { L("Ciclos: \(MacReports.number(cycles)) de \(MacReports.number($0)) previstos") } ?? L("Ciclos: \(MacReports.number(cycles))"))
            }
            if let full = int("NominalChargeCapacity", in: data) ?? int("AppleRawMaxCapacity"),
               let design = int("DesignCapacity", in: data) ?? int("DesignCapacity") {
                lines.append(L("Capacidad: \(MacReports.number(full)) mAh de \(MacReports.number(design)) mAh"))
            }
            if let remaining = int("AppleRawCurrentCapacity") ?? int("RemainingCapacity", in: data) {
                lines.append(L("Carga actual: \(MacReports.number(remaining)) mAh"))
            }

            if let watts = systemWatts { lines.append(L("Consumo del Mac: \(watts)")) }
            if let battery = batteryFlow { lines.append(battery) }
            if let millivolts = int("Voltage") {
                lines.append(L("Voltaje: \(MacReports.decimal(Double(millivolts) / 1000, digits: 2)) V"))
            }
            if let temperature = int("Temperature") ?? int("Temperature", in: data) ?? int("VirtualTemperature", in: data) {
                lines.append(L("Temperatura: \(MacReports.decimal(Double(temperature) / 100, digits: 1)) °C"))
            }
            if let adapter = registry["AdapterDetails"] as? [String: Any], summary.onAC {
                let watts = (adapter["Watts"] as? NSNumber)?.intValue
                if let watts, watts > 0 { lines.append(L("Cargador: \(watts) W")) }
            }
            return lines
        }

        private var state: String {
            if summary.isCharging { return L("Cargando") }
            if summary.onAC { return summary.fullyCharged ? L("Enchufado, cargada") : L("Enchufado, sin cargar") }
            return L("Con batería")
        }

        private var timeText: String? {
            if summary.isCharging, let minutes = summary.minutesToFull { return L("Hasta cargarse: \(duration(minutes))") }
            if !summary.onAC, let minutes = summary.minutesToEmpty { return L("Tiempo restante: \(duration(minutes))") }
            return nil
        }

        /// If system_profiler doesn't respond: actual capacity versus design capacity.
        private var estimatedMaximum: String? {
            guard let full = int("NominalChargeCapacity", in: data), let design = int("DesignCapacity", in: data), design > 0 else { return nil }
            return "\(Int((Double(full) / Double(design) * 100).rounded())) %"
        }

        /// What the whole Mac is drawing right now (from the charger, the battery or both).
        private var systemWatts: String? {
            let telemetry = registry["PowerTelemetryData"] as? [String: Any] ?? [:]
            guard let milliwatts = int("SystemLoad", in: telemetry), milliwatts > 0 else { return nil }
            return watts(Double(milliwatts) / 1000)
        }

        /// What flows into or out of the battery: current in mA and power.
        private var batteryFlow: String? {
            guard let amperage = int("InstantAmperage") ?? int("Amperage"), let millivolts = int("Voltage") else { return nil }
            if amperage == 0 { return L("Corriente: ni entra ni sale") }
            let power = watts(abs(Double(amperage) * Double(millivolts)) / 1_000_000)
            return amperage > 0
                ? L("Corriente: entran \(MacReports.number(amperage)) mA (\(power))")
                : L("Corriente: salen \(MacReports.number(abs(amperage))) mA (\(power))")
        }

        private func int(_ key: String, in dictionary: [String: Any]? = nil) -> Int? {
            let value = (dictionary ?? registry)[key]
            guard let number = value as? NSNumber else { return nil }
            // Signed values (Amperage) arrive as unsigned 64-bit integers.
            return Int(truncatingIfNeeded: number.int64Value)
        }

        private func watts(_ value: Double) -> String {
            MacReports.decimal(value, digits: 1) + " W"
        }

        private func duration(_ minutes: Int) -> String {
            minutes >= 60 ? L("\(minutes / 60) h \(minutes % 60) min") : L("\(minutes) min")
        }

        private func conditionName(_ health: String) -> String {
            switch health.lowercased() {
            case "good", "normal": L("Normal")
            case "fair", "check battery": L("Revisar")
            case "poor", "service battery", "service recommended": L("Se recomienda revisión")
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

    /// Health and maximum capacity, as shown in System Settings.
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

    // MARK: - Formatting

    static func size(_ bytes: UInt64) -> String {
        Int64(bytes).formatted(.byteCount(style: .memory).locale(Localization.currentLocale))
    }

    /// Whole numbers in the language being answered in (thousands separator included).
    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Localization.currentLocale))
    }

    /// Fixed decimals in the language being answered in («1,25» in Spanish, «1.25» in English).
    static func decimal(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(Localization.currentLocale))
    }

    static func percent(_ fraction: Double) -> String {
        // No space: that way the iPhone recognizes it as a percentage and adds a bar.
        "\(Int((fraction * 100).rounded()))%"
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
