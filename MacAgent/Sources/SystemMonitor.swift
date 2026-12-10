import Darwin
import Foundation
import IOKit.ps
import RemoteKit

/// Lee el estado del Mac: batería, CPU, memoria, disco y red.
@MainActor
final class SystemMonitor {
    private var previousTicks: (busy: UInt64, total: UInt64)?
    /// Si FileVault está activado (tras reiniciar, nadie puede volver a entrar en remoto
    /// hasta que se escriba la contraseña delante del Mac). nil hasta saberlo.
    private(set) var fileVault: Bool?

    init() {
        // Lectura de referencia: el uso de CPU se mide como diferencia con la anterior.
        _ = cpuUsage()
        Task { [weak self] in
            let active = await Task.detached { Self.fileVaultIsActive() }.value
            self?.fileVault = active
        }
    }

    /// `fdesetup isactive` sale con 0 si está activado y con 1 si no. No necesita permisos.
    private nonisolated static func fileVaultIsActive() -> Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/fdesetup")
        process.arguments = ["isactive"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        switch process.terminationStatus {
        case 0: return true
        case 1: return false
        default: return nil
        }
    }

    func snapshot(keepAwake: Bool, lidClosed: LidClosedMode) -> MacStatus {
        let disk = diskSpace()
        return MacStatus(
            hostName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            model: sysctlString("hw.model") ?? "Mac",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            uptime: ProcessInfo.processInfo.systemUptime,
            battery: battery(),
            cpuUsage: cpuUsage(),
            memoryUsed: memoryUsed(),
            memoryTotal: ProcessInfo.processInfo.physicalMemory,
            diskFree: disk.free,
            diskTotal: disk.total,
            localAddresses: localIPv4Addresses(),
            keepAwake: keepAwake,
            fileVault: fileVault,
            lidClosed: lidClosed
        )
    }

    // MARK: - Batería

    func battery() -> MacStatus.Battery? {
        guard
            let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }

            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let minutes = description[kIOPSTimeToEmptyKey] as? Int
            return MacStatus.Battery(
                level: max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current,
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                onACPower: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                minutesRemaining: (minutes ?? -1) > 0 ? minutes : nil
            )
        }
        return nil
    }

    // MARK: - CPU (uso medio desde la lectura anterior)

    private func cpuUsage() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle
        defer { previousTicks = (busy, total) }

        // Sin lectura anterior, o si los contadores de 32 bits han dado la vuelta, no hay
        // diferencia fiable que calcular.
        guard let previous = previousTicks, total > previous.total, busy >= previous.busy else { return 0 }
        return Double(busy - previous.busy) / Double(total - previous.total)
    }

    // MARK: - Memoria (activa + wired + comprimida, como el Monitor de Actividad)

    private func memoryUsed() -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pageSize = UInt64(vm_kernel_page_size)
        let pages = UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return pages * pageSize
    }

    // MARK: - Disco

    private func diskSpace() -> (free: UInt64, total: UInt64) {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey,
        ])
        return (UInt64(values?.volumeAvailableCapacityForImportantUsage ?? 0), UInt64(values?.volumeTotalCapacity ?? 0))
    }

    // MARK: - Red

    private func localIPv4Addresses() -> [String] {
        var addresses: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0
            else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: host))
            }
        }
        return addresses
    }

    private func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
