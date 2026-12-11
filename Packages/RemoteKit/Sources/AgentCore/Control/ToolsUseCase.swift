import Foundation
import RemoteKit

/// The status cards' detail views: built-in commands or reports the agent computes itself.
public struct ToolsUseCase: Sendable {
    private let reader: SystemReading
    private let actions: ActionsUseCase
    private let clock: WallClock

    public init(reader: SystemReading, actions: ActionsUseCase, clock: WallClock) {
        self.reader = reader
        self.actions = actions
        self.clock = clock
    }

    func run(_ tool: MacTool) async -> ActionResult {
        if let definition = BuiltInTools.definition(tool) { return await actions.run(definition) }
        return await report(tool)
    }

    /// Disk, CPU, memory and battery cards. They come out as «Key: value» so the iPhone shows them
    /// as a data list (values ending in % get a bar).
    public func report(_ tool: MacTool) async -> ActionResult {
        let started = clock.now
        let reader = reader
        let text: String
        switch tool {
        case .memory: text = MemoryReport.text(reader.memoryFacts())
        case .cpu: text = CPUReport.text(await reader.cpuFacts())
        case .diskDetails: text = await Self.detached { DiskReport.text(reader.diskFacts()) }
        case .battery: text = await Self.detached { BatteryReport.text(reader.batteryFacts()) }
        default: text = L("Herramienta no disponible.")
        }
        return ActionResult(
            actionID: "tool.\(tool.rawValue)", exitCode: 0, output: text,
            truncated: false, duration: clock.now.timeIntervalSince(started)
        )
    }

    /// Runs off the main thread, keeping the language of the iPhone being answered.
    static func detached<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let language = Localization.requestLanguage
        return await Task.detached { Localization.$requestLanguage.withValue(language) { work() } }.value
    }

    /// The same, for work that can fail.
    static func detached<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let language = Localization.requestLanguage
        return try await Task.detached { try Localization.$requestLanguage.withValue(language) { try work() } }.value
    }
}
