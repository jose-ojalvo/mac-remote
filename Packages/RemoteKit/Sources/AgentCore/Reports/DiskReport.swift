import Foundation
import RemoteKit

/// A volume the Mac sees as mounted (and visible), as the disk card and the trash list name it.
public struct MountedVolume: Equatable, Sendable {
    public var url: URL
    /// Its name in Finder.
    public var name: String
    public var isBoot: Bool

    public init(url: URL, name: String, isBoot: Bool) {
        self.url = url
        self.name = name
        self.isBoot = isBoot
    }

    /// The same title in the disk card and in the trash list (in the language being answered).
    public var title: String { name + (isBoot ? L(" (arranque)") : "") }
}

/// What the agent measures about one volume.
public struct VolumeFacts: Equatable, Sendable {
    public var volume: MountedVolume
    public var total: UInt64
    /// volumeAvailableCapacity.
    public var free: UInt64 = 0
    /// volumeAvailableCapacityForImportantUsage: also counts what macOS can free up on its own.
    public var important: UInt64 = 0
    public var format: String?
    public var isLocal = true
    /// What the volume's resource values say (diskutil's «Device Location» wins over it).
    public var isInternal = false
    /// `diskutil info` (only for local volumes).
    public var diskInfo: [String: String] = [:]
    /// Its trash: nil if macOS won't let us read it.
    public var trashBytes: UInt64?
    /// The internal SSD's temperature (only for the boot volume).
    public var temperature: Double?

    public init(volume: MountedVolume, total: UInt64) {
        self.volume = volume
        self.total = total
    }
}

/// The disk card: one block per volume («## Name»), all with the same data, starting with the boot volume.
public enum DiskReport {
    public static func text(_ volumes: [VolumeFacts]) -> String {
        let sections = volumes.filter { $0.total > 0 }.map(section)
        return sections.isEmpty ? L("No se pudo leer el disco del Mac.") : sections.joined(separator: "\n\n")
    }

    public static func section(_ facts: VolumeFacts) -> String {
        let size = ReportFormat.fileSize
        let total = facts.total, free = facts.free
        // «Libre» (free) counts what macOS can free up on its own (caches, iCloud copies…), like Finder.
        let available = max(facts.important, free)
        let used = total > available ? total - available : 0

        var lines = ["## \(facts.volume.title)"]
        lines.append(L("Capacidad: \(size(total))"))
        lines.append(L("Usado: \(size(used))"))
        lines.append(L("Ocupación: \(ReportFormat.percent(Double(used) / Double(total)))"))
        lines.append(L("Libre: \(size(available))"))
        lines.append(available > free + 100_000_000 ? L("Liberable por macOS: \(size(available - free))") : L("Liberable por macOS: Nada"))
        if let trash = facts.trashBytes { lines.append(trash == 0 ? L("Papelera: Vacía") : L("Papelera: \(size(trash))")) }
        if let format = facts.format { lines.append(L("Formato: \(format)")) }
        lines.append(L("Tipo: \(kind(info: facts.diskInfo, isLocal: facts.isLocal, isInternal: facts.isInternal))"))
        if facts.isLocal { lines.append(L("Estado SMART: \(smartName(facts.diskInfo["SMART Status"] ?? "Not Supported"))")) }
        if let temperature = facts.temperature { lines.append(L("Temperatura: \(ReportFormat.temperature(temperature))")) }
        return lines.joined(separator: "\n")
    }

    /// «SSD interno», «SSD externo (USB)», «Disco duro externo (Thunderbolt)», «En red»… (internal SSD, external SSD,
    /// external hard disk, network)
    public static func kind(info: [String: String], isLocal: Bool, isInternal: Bool) -> String {
        guard isLocal else { return L("En red") }
        let solid = info["Solid State"]
        let isInside = info["Device Location"].map { $0 == "Internal" } ?? isInternal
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

    public static func smartName(_ status: String) -> String {
        switch status {
        case "Verified": L("Correcto")
        case "Failing": L("Fallando: haz copia ya")
        case "Not Supported": L("No disponible")
        default: status
        }
    }
}
