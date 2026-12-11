import AgentCore
import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Reads the facts behind the CPU, memory, disk and battery reports (the core formats them).
struct SystemReader: SystemReading {
    let trash: TrashBin

    // MARK: - CPU

    func cpuFacts() async -> CPUFacts {
        // Usage is measured as the difference between two readings half a second apart.
        let first = Self.cpuTicks()
        try? await Task.sleep(for: .milliseconds(500))
        let second = Self.cpuTicks()
        var facts = CPUFacts(cores: ProcessInfo.processInfo.activeProcessorCount)
        facts.brand = Sysctl.string("machdep.cpu.brand_string")
        if let first, let second { facts.ticks = (first, second) }
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) == 3 { facts.loadAverages = loads }
        facts.performanceCores = Sysctl.int("hw.perflevel0.physicalcpu")
        facts.efficiencyCores = Sysctl.int("hw.perflevel1.physicalcpu")
        facts.temperature = Thermals.cpu()
        facts.thermalState = ProcessInfo.processInfo.thermalState
        facts.processes = Self.processCount()
        return facts
    }

    static func cpuTicks() -> CPUTicks? {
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

    // MARK: - Memory

    func memoryFacts() -> MemoryFacts {
        guard let memory = Self.memory() else { return MemoryFacts(memory: nil) }
        return MemoryFacts(memory: memory, pressure: Sysctl.int("kern.memorystatus_vm_pressure_level"), swap: Self.swapUsage())
    }

    /// The same figures as Activity Monitor.
    static func memory() -> Memory? {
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

    private static func swapUsage() -> SwapUsage? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return SwapUsage(used: usage.xsu_used, total: usage.xsu_total)
    }

    // MARK: - Disk

    /// One entry per volume, starting with the boot volume.
    func diskFacts() -> [VolumeFacts] {
        trash.volumes().compactMap(volumeFacts)
    }

    private func volumeFacts(_ volume: MountedVolume) -> VolumeFacts? {
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeLocalizedFormatDescriptionKey, .volumeIsLocalKey, .volumeIsInternalKey
        ]
        guard let values = try? volume.url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity.map(UInt64.init), total > 0 else { return nil }
        var facts = VolumeFacts(volume: volume, total: total)
        facts.free = UInt64(max(values.volumeAvailableCapacity ?? 0, 0))
        facts.important = values.volumeAvailableCapacityForImportantUsage.map { UInt64(max($0, 0)) } ?? 0
        facts.trashBytes = trash.trashSize(of: volume)
        facts.format = values.volumeLocalizedFormatDescription
        facts.isLocal = values.volumeIsLocal ?? true
        facts.isInternal = values.volumeIsInternal ?? false
        if facts.isLocal { facts.diskInfo = Self.diskutilInfo(volume.url.path) }
        if volume.isBoot { facts.temperature = Thermals.internalSSD() }
        return facts
    }

    private static func diskutilInfo(_ path: String) -> [String: String] {
        // swiftlint:disable:next optional_data_string_conversion
        let output = String(decoding: Self.runTool("/usr/sbin/diskutil", ["info", path]), as: UTF8.self)
        var info: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            info[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return info
    }

    // MARK: - Battery

    func batteryFacts() -> BatteryFacts? {
        guard let summary = Self.powerSource() else { return nil }
        let registry = Self.smartBattery() ?? [:]
        let data = registry["BatteryData"] as? [String: Any] ?? [:]
        return BatteryFacts(summary: summary, registry: registry, data: data, profiler: Self.systemProfilerHealth())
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
            var summary = PowerSummary(level: max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current)
            summary.isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            summary.onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            summary.fullyCharged = description[kIOPSIsChargedKey] as? Bool ?? false
            summary.minutesToEmpty = toEmpty > 0 ? toEmpty : nil
            summary.minutesToFull = toFull > 0 ? toFull : nil
            return summary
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
        let output = runTool("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"])
        guard let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              let items = json["SPPowerDataType"] as? [[String: Any]],
              let health = items.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return (nil, nil) }
        return (health["sppower_battery_health"] as? String, health["sppower_battery_health_maximum_capacity"] as? String)
    }

    // MARK: - Helpers

    /// Standard output of a command (empty if it can't run).
    static func runTool(_ path: String, _ arguments: [String]) -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        guard (try? process.run()) != nil else { return Data() }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return data
    }
}

/// sysctl values by name.
enum Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    static func int(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
