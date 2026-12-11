@testable import AgentCore
import Foundation
import RemoteKit
import Testing

/// Report text in Spanish (the source texts) and with Spanish or English numbers.
private func spanish<T>(_ work: () throws -> T) rethrows -> T {
    try Localization.$requestLanguage.withValue(.es, operation: work)
}

private func english<T>(_ work: () throws -> T) rethrows -> T {
    try Localization.$requestLanguage.withValue(.en, operation: work)
}

@Suite("Report formatting")
struct ReportTests {

    // MARK: - Numbers

    @Test func numbersFollowTheIPhonesLanguage() {
        #expect(spanish { ReportFormat.decimal(1.25, digits: 2) } == "1,25")
        #expect(english { ReportFormat.decimal(1.25, digits: 2) } == "1.25")
        #expect(spanish { ReportFormat.number(12_345) } == "12.345")
        #expect(english { ReportFormat.number(12_345) } == "12,345")
        #expect(spanish { ReportFormat.fileSize(1_500_000_000) }.hasPrefix("1,5"))
        #expect(english { ReportFormat.fileSize(1_500_000_000) }.hasPrefix("1.5"))
        #expect(english { ReportFormat.size(2_147_483_648) }.hasPrefix("2"))
        #expect(ReportFormat.percent(0.856) == "86%")
        #expect(ReportFormat.spaced("12%") == "12 %")
        #expect(ReportFormat.temperature(41.6) == "42 °C")
    }

    // MARK: - Battery

    @Test func aMacWithoutBattery() {
        #expect(BatteryReport.text(nil) == "Este Mac no tiene batería.")
    }

    @Test func batteryOnBattery() {
        var summary = PowerSummary(level: 76)
        summary.minutesToEmpty = 135
        let registry: [String: Any] = [
            "CycleCount": NSNumber(value: 312), "DesignCycleCount9C": NSNumber(value: 1_000),
            "AppleRawCurrentCapacity": NSNumber(value: 3_456), "Voltage": NSNumber(value: 12_340),
            // Signed values arrive as unsigned 64-bit integers.
            "InstantAmperage": NSNumber(value: UInt64(bitPattern: -1_500)), "Temperature": NSNumber(value: 3_050),
            "PowerTelemetryData": ["SystemLoad": NSNumber(value: 18_500)]
        ]
        let data: [String: Any] = ["NominalChargeCapacity": NSNumber(value: 4_500), "DesignCapacity": NSNumber(value: 5_000)]
        let facts = BatteryFacts(summary: summary, registry: registry, data: data, profiler: (health: "Good", maximum: nil))
        let text = spanish { BatteryReport.text(facts) }
        #expect(text == """
        Estado: Con batería
        Carga: 76 %
        Tiempo restante: 2 h 15 min
        Salud: 90 % de la capacidad original
        Condición: Normal
        Ciclos: 312 de 1000 previstos
        Capacidad: 4500 mAh de 5000 mAh
        Carga actual: 3456 mAh
        Consumo del Mac: 18,5 W
        Corriente: salen 1500 mA (18,5 W)
        Voltaje: 12,34 V
        Temperatura: 30,5 °C
        """)
    }

    @Test func batteryCharging() {
        var summary = PowerSummary(level: 100)
        summary.onAC = true
        summary.isCharging = true
        summary.minutesToFull = 40
        let registry: [String: Any] = [
            "AdapterDetails": ["Watts": NSNumber(value: 96)], "Amperage": NSNumber(value: 2_000), "Voltage": NSNumber(value: 12_000),
            "CycleCount": NSNumber(value: 10)
        ]
        let lines = english {
            BatteryFacts(summary: summary, registry: registry, profiler: (health: "Service Recommended", maximum: "87\u{a0}%")).lines()
        }
        #expect(lines == [
            "Estado: Cargando", "Carga: 100 %", "Hasta cargarse: 40 min", "Salud: 87 % de la capacidad original",
            "Condición: Se recomienda revisión", "Ciclos: 10", "Corriente: entran 2,000 mA (24.0 W)", "Voltaje: 12.00 V", "Cargador: 96 W"
        ])
    }

    @Test func batteryPluggedIn() {
        var summary = PowerSummary(level: 80)
        summary.onAC = true
        let registry: [String: Any] = ["Amperage": NSNumber(value: 0), "Voltage": NSNumber(value: 1)]
        let notCharging = spanish { BatteryFacts(summary: summary, registry: registry, profiler: (health: "Fair", maximum: nil)).lines() }
        #expect(notCharging == [
            "Estado: Enchufado, sin cargar", "Carga: 80 %", "Condición: Revisar", "Corriente: ni entra ni sale", "Voltaje: 0,00 V"
        ])
        summary.fullyCharged = true
        let full = BatteryFacts(summary: summary, profiler: (health: "Unknown", maximum: nil)).lines()
        #expect(full == ["Estado: Enchufado, cargada", "Carga: 80 % (completa)", "Condición: Unknown"])
    }

    // MARK: - Memory

    @Test func memoryPressureNames() {
        #expect(MemoryReport.pressureName(1) == "Normal")
        #expect(MemoryReport.pressureName(2) == "Alta")
        #expect(MemoryReport.pressureName(4) == "Crítica")
        #expect(MemoryReport.pressureName(3) == "Desconocida")
    }

    @Test func memoryCard() {
        let gib: UInt64 = 1_073_741_824
        let memory = Memory(total: 16 * gib, app: 6 * gib, wired: 2 * gib, compressed: gib, cached: 3 * gib, free: gib)
        #expect(memory.used == 9 * gib)
        let text = english { MemoryReport.text(MemoryFacts(memory: memory, pressure: 2, swap: SwapUsage(used: gib, total: 2 * gib))) }
        let lines = text.components(separatedBy: "\n")
        #expect(lines.first == "Presión de memoria: Alta")
        #expect(lines.contains("Ocupación: 56%"))
        #expect(lines.count == 9)
        #expect(lines.last?.hasPrefix("Swap usado: 1") == true)
        let noSwap = MemoryReport.text(MemoryFacts(memory: memory, swap: SwapUsage(used: 0, total: 0)))
        #expect(noSwap.hasSuffix("Swap usado: Nada"))
        #expect(!noSwap.contains("Presión"))
        #expect(MemoryReport.text(MemoryFacts(memory: nil)) == "No se pudo leer la memoria del Mac.")
    }

    // MARK: - CPU

    @Test func cpuCard() {
        var facts = CPUFacts(cores: 10)
        facts.brand = "Apple M2 Pro"
        facts.ticks = (CPUTicks(user: 100, system: 50, total: 1_000), CPUTicks(user: 400, system: 150, total: 2_000))
        facts.loadAverages = [1.5, 2.25, 3]
        facts.performanceCores = 6
        facts.efficiencyCores = 4
        facts.temperature = ChipTemperature(average: 45.4, maximum: 58.6)
        facts.thermalState = .serious
        facts.processes = 1_234
        #expect(english { CPUReport.text(facts) } == """
        Procesador: Apple M2 Pro
        Uso: 40%
        De apps: 30 %
        Del sistema: 10 %
        Sin usar: 60 %
        Carga media (1, 5, 15 min): 1.50 · 2.25 · 3.00
        Núcleos: 10 (6 de rendimiento y 4 de eficiencia)
        Temperatura: 45 °C (máx. 59 °C)
        Estado térmico: Caliente (va más lento)
        Procesos: 1,234
        """)
    }

    @Test func cpuWithoutReadings() {
        var facts = CPUFacts(cores: 8)
        // Counters that didn't move give no usage.
        facts.ticks = (CPUTicks(user: 1, system: 1, total: 5), CPUTicks(user: 1, system: 1, total: 5))
        #expect(CPUReport.text(facts) == "Núcleos: 8\nEstado térmico: Normal\nProcesos: 0")
        #expect(CPUReport.thermalName(.fair) == "Templado")
        #expect(CPUReport.thermalName(.critical) == "Crítico")
    }

    // MARK: - Disk

    private let boot = MountedVolume(url: URL(fileURLWithPath: "/"), name: "Macintosh HD", isBoot: true)
    private let external = MountedVolume(url: URL(fileURLWithPath: "/Volumes/Datos"), name: "Datos", isBoot: false)

    @Test func theBootVolumeSaysSo() {
        #expect(boot.title == "Macintosh HD (arranque)")
        #expect(external.title == "Datos")
    }

    @Test func diskSections() {
        var ssd = VolumeFacts(volume: boot, total: 1_000_000_000_000)
        ssd.free = 100_000_000_000
        ssd.important = 300_000_000_000
        ssd.trashBytes = 0
        ssd.format = "APFS"
        ssd.isInternal = true
        ssd.diskInfo = ["Solid State": "Yes", "SMART Status": "Verified"]
        ssd.temperature = 38
        var usb = VolumeFacts(volume: external, total: 500_000_000_000)
        usb.free = 250_000_000_000
        usb.trashBytes = 1_000_000_000
        usb.diskInfo = ["Solid State": "No", "Device Location": "External", "Protocol": "USB"]
        let text = english { DiskReport.text([ssd, usb, VolumeFacts(volume: external, total: 0)]) }
        let sections = text.components(separatedBy: "\n\n")
        #expect(sections.count == 2)
        #expect(sections[0].hasPrefix(
            "## Macintosh HD (arranque)\nCapacidad: 1 TB\nUsado: 700 GB\nOcupación: 70%\nLibre: 300 GB\nLiberable por macOS: 200 GB"
        ))
        #expect(sections[0].hasSuffix("Papelera: Vacía\nFormato: APFS\nTipo: SSD interno\nEstado SMART: Correcto\nTemperatura: 38 °C"))
        #expect(sections[1] == """
        ## Datos
        Capacidad: 500 GB
        Usado: 250 GB
        Ocupación: 50%
        Libre: 250 GB
        Liberable por macOS: Nada
        Papelera: 1 GB
        Tipo: Disco duro externo (USB)
        Estado SMART: No disponible
        """)
        #expect(spanish { DiskReport.section(usb) }.contains("Capacidad: 500 GB"))
        #expect(DiskReport.text([]) == "No se pudo leer el disco del Mac.")
    }

    @Test func diskKinds() {
        #expect(DiskReport.kind(info: [:], isLocal: false, isInternal: false) == "En red")
        #expect(DiskReport.kind(info: ["Solid State": "Yes"], isLocal: true, isInternal: false) == "SSD externo")
        #expect(DiskReport.kind(info: ["Solid State": "No"], isLocal: true, isInternal: true) == "Disco duro interno")
        let image = DiskReport.kind(info: ["Virtual": "Yes", "Protocol": "Disk Image"], isLocal: true, isInternal: false)
        #expect(image == "Imagen de disco externo")
        #expect(DiskReport.kind(info: ["Virtual": "Yes"], isLocal: true, isInternal: true) == "Imagen de disco interno")
        #expect(DiskReport.kind(info: ["Device Location": "Internal"], isLocal: true, isInternal: false) == "Disco interno")
        #expect(DiskReport.kind(info: ["Protocol": "Thunderbolt"], isLocal: true, isInternal: false) == "Disco externo (Thunderbolt)")
        #expect(DiskReport.smartName("Failing") == "Fallando: haz copia ya")
        #expect(DiskReport.smartName("Raro") == "Raro")
    }

    // MARK: - Tools

    @Test func reportsComeOutAsToolResults() async {
        let reader = FakeSystemReader()
        reader.cpu.brand = "M4"
        reader.disks = [VolumeFacts(volume: boot, total: 0)]
        let clock = FixedClock()
        let tools = ToolsUseCase(reader: reader, actions: ActionsUseCase(runner: FakeActions()), clock: clock)
        let cpu = await tools.report(.cpu)
        #expect(cpu.actionID == "tool.cpu" && cpu.exitCode == 0 && cpu.output.hasPrefix("Procesador: M4"))
        #expect(await tools.report(.diskDetails).output == "No se pudo leer el disco del Mac.")
        #expect(await tools.report(.battery).output == "Este Mac no tiene batería.")
        #expect(await tools.report(.processes).output == "Herramienta no disponible.")
    }
}

@Suite("Built-in tools and actions")
struct ActionTests {
    @Test func toolHeadersAndDecimalsAreTranslatedAfterwards() {
        let output = "Memoria Proceso\n1,5GB Safari\n800MB Mail"
        let result = ActionResult(actionID: "tool.memory-processes", exitCode: 0, output: output, truncated: false, duration: 0)
        let english = Localization.$requestLanguage.withValue(.en) {
            BuiltInTools.localizeOutput(result, command: BuiltInTools.memoryProcessesCommand)
        }
        #expect(english.output == "Memoria Proceso\n1.5GB Safari\n800MB Mail")
        let spanish = Localization.$requestLanguage.withValue(.es) {
            BuiltInTools.localizeOutput(result, command: BuiltInTools.memoryProcessesCommand)
        }
        #expect(spanish.output == result.output)
        // Anything else is left alone.
        #expect(BuiltInTools.localizeOutput(result, command: "echo hola") == result)
        let empty = ActionResult(actionID: "x", exitCode: 0, output: "", truncated: false, duration: 0)
        #expect(BuiltInTools.localizeOutput(empty, command: BuiltInTools.processesCommand) == empty)
    }

    @Test func builtInToolDefinitions() {
        #expect(BuiltInTools.definition(.memory) == nil)
        #expect(BuiltInTools.definition(.processes)?.command == BuiltInTools.processesCommand)
        #expect(BuiltInTools.definition(.memoryProcesses)?.id == "tool.memory-processes")
    }

    @Test func timeoutsAreClamped() {
        var action = ActionDefinition(id: "a", title: "A", symbol: "bolt", command: "true")
        #expect(action.effectiveTimeout == ActionDefinition.defaultTimeout)
        action.timeout = 0
        #expect(action.effectiveTimeout == 1)
        action.timeout = 500
        #expect(action.effectiveTimeout == ActionDefinition.maxTimeout)
        action.timeout = .infinity
        #expect(action.effectiveTimeout == ActionDefinition.defaultTimeout)
        #expect(action.quickAction.confirm == false)
    }

    @Test func retiredSamplesAndDuplicatesAreDropped() throws {
        let json = Data(#"""
        [{"id": "disk", "title": "Disco", "symbol": "internaldrive", "command": "df -h / | tail -1"},
         {"id": "mine", "title": "Mío", "symbol": "bolt", "command": "df -h / | tail -1", "confirm": true},
         {"id": "mine", "title": "Repetida", "symbol": "bolt", "command": "echo 2"}]
        """#.utf8)
        let actions = try JSONDecoder().decode([ActionDefinition].self, from: json)
        let kept = ActionCatalog.withoutRetired(actions)
        #expect(kept.map(\.title) == ["Mío", "Repetida"])
        let runnable = ActionCatalog.runnable(kept)
        #expect(runnable.count == 1)
        // An untouched old default command is updated.
        #expect(runnable.first?.command == BuiltInTools.diskCommand)
        #expect(runnable.first?.quickAction.confirm == true)
    }
}

@Suite("Emptying the trash")
struct TrashTests {
    private let boot = MountedVolume(url: URL(fileURLWithPath: "/"), name: "Macintosh HD", isBoot: true)
    private let external = MountedVolume(url: URL(fileURLWithPath: "/Volumes/Datos"), name: "Datos", isBoot: false)

    @Test func anUnknownVolumeIsRejected() {
        let store = FakeTrash()
        store.mounted = [boot]
        #expect(throws: AgentError("Ese disco ya no está conectado al Mac.")) {
            try TrashUseCase.empty(volume: "/etc", in: store)
        }
        // Nor one whose trash the agent doesn't know.
        store.withoutTrash = ["/"]
        #expect(throws: AgentError("Ese disco ya no está conectado al Mac.")) {
            try TrashUseCase.empty(volume: "/", in: store)
        }
        #expect(store.emptied.isEmpty)
    }

    @Test func anUnreadableTrashIsExplained() throws {
        let store = FakeTrash()
        store.mounted = [boot, external]
        let error = #expect(throws: AgentError.self) { try TrashUseCase.empty(volume: "/Volumes/Datos", in: store) }
        #expect(error?.message.hasPrefix("macOS no deja a Mac Remote abrir la papelera de Datos.") == true)
    }

    @Test func emptyingReportsWhatWasFreed() throws {
        let store = FakeTrash()
        store.mounted = [boot, external]
        store.sizes = ["/": 5_000, "/Volumes/Datos": 0]
        store.failures = 2
        #expect(try TrashUseCase.empty(volume: "/", in: store) == TrashEmptied(freed: 4_980, remainingItems: 2))
        #expect(TrashUseCase.trashes(in: store) == [
            Trash(volume: "/", title: "Macintosh HD (arranque)", bytes: 20), Trash(volume: "/Volumes/Datos", title: "Datos", bytes: 0)
        ])
    }
}
