import Foundation
import RemoteKit

/// The Mac's status card data, sampled every few seconds.
@MainActor
public protocol StatusReading: AnyObject {
    func snapshot(keepAwake: Bool, lidClosed: LidClosedMode) -> MacStatus
    func battery() -> MacStatus.Battery?
}

/// Raw facts for the detail reports. Reading may be slow (system_profiler, diskutil): callers run it off the main actor.
public protocol SystemReading: Sendable {
    /// Two processor readings half a second apart, plus the rest of the CPU facts.
    func cpuFacts() async -> CPUFacts
    func memoryFacts() -> MemoryFacts
    /// One entry per visible volume, boot volume first (volumes whose size can't be read are left out).
    func diskFacts() -> [VolumeFacts]
    /// nil on a Mac without a battery.
    func batteryFacts() -> BatteryFacts?
}
