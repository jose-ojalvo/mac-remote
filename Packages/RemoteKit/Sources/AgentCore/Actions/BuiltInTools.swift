import Foundation
import RemoteKit

/// The built-in tools that are terminal commands (they can't be edited or deleted from actions.json).
public enum BuiltInTools {
    /// The data volume (on APFS, «/» is just the system and takes up almost nothing).
    public static let diskCommand = #"df -h /System/Volumes/Data | awk 'NR==2 {print "Tamaño: " $2; "#
        + #"print "Usado: " $3; print "Libre: " $4; print "Ocupado: " $5}'"#
    /// The processes using the most CPU, with the app name rather than the full path.
    public static let processesCommand = #"ps -Aco pcpu=CPU,pmem=Memoria,comm=Proceso -r | head -11 | "#
        + #"awk 'NR==1 {print; next} {cpu=$1; mem=$2; $1=""; $2=""; sub(/^ +/, ""); printf "%s%% %s%% %s\n", cpu, mem, $0}'"#
    /// The apps using the most memory (RSS), with the size already human-readable.
    public static let memoryProcessesCommand = #"ps -Aco rss=,comm= -m | head -10 | awk 'BEGIN {print "Memoria Proceso"} "#
        + #"{kb=$1; $1=""; sub(/^ +/, ""); if (kb >= 1048576) {size=sprintf("%.1fGB", kb/1048576); sub(/\./, ",", size)} "#
        + #"else size=sprintf("%dMB", kb/1024); print size, $0}'"#

    /// The command behind a tool. nil for the ones the agent computes itself (memory, battery, disk, CPU).
    public static func definition(_ tool: MacTool) -> ActionDefinition? {
        switch tool {
        case .memory, .battery, .diskDetails, .cpu:
            nil
        case .memoryProcesses:
            ActionDefinition(
                id: "tool.memory-processes", title: L("Memoria por app"), symbol: "memorychip", command: memoryProcessesCommand
            )
        case .processes:
            ActionDefinition(id: "tool.processes", title: L("Procesos"), symbol: "cpu", command: processesCommand)
        }
    }

    /// The built-in tools print fixed Spanish table headers («Memoria», «Proceso») and a decimal
    /// comma: translated text never goes into a shell command, so they're adapted here, afterwards,
    /// to the language being answered in. Everything else in the output is left as it is.
    public static func localizeOutput(_ result: ActionResult, command: String) -> ActionResult {
        guard command == processesCommand || command == memoryProcessesCommand else { return result }
        var lines = result.output.components(separatedBy: "\n")
        guard let header = lines.first, !header.isEmpty else { return result }
        // The iPhone splits the header on spaces: a translated header must stay one word.
        let headers = ["Memoria": L("Memoria"), "Proceso": L("Proceso")].mapValues {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        }
        lines[0] = header.components(separatedBy: " ").map { headers[$0] ?? $0 }.joined(separator: " ")
        // «1,5GB» → «1.5GB» in languages that use a decimal point.
        let separator = Localization.currentLocale.decimalSeparator ?? ","
        if command == memoryProcessesCommand, separator != "," {
            for index in lines.indices.dropFirst() {
                guard let space = lines[index].firstIndex(of: " ") else { continue }
                let size = lines[index][..<space]
                guard size.hasSuffix("GB"), size.contains(",") else { continue }
                lines[index] = size.replacingOccurrences(of: ",", with: separator) + lines[index][space...]
            }
        }
        var result = result
        result.output = lines.joined(separator: "\n")
        return result
    }
}

/// Keeps actions.json tidy across versions.
public enum ActionCatalog {
    /// Commands from earlier versions that update themselves if nobody has touched them.
    public static let replacedDefaults = ["df -h / | tail -1": BuiltInTools.diskCommand]

    /// The sample actions shipped in earlier versions. Disk, processes and trash now live
    /// in the iPhone's cards: if they're still unchanged, they're removed.
    public static let retiredDefaults: [String: Set<String>] = [
        "disk": [BuiltInTools.diskCommand, "df -h / | tail -1"],
        "top-cpu": ["ps -Ao pcpu,comm -r | head -8"],
        "open-claude": ["open -a Claude"],
        "empty-trash": [#"osascript -e 'tell application "Finder" to empty trash'"#]
    ]

    /// No sample actions: the useful ones are already in the iPhone's cards. Yours go in actions.json.
    public static let defaults: [ActionDefinition] = []

    /// Drops retired samples that nobody changed (what should be written back to the file).
    public static func withoutRetired(_ actions: [ActionDefinition]) -> [ActionDefinition] {
        actions.filter { action in retiredDefaults[action.id]?.contains(action.command) != true }
    }

    /// What can run: a duplicate id would make it ambiguous, so the first one wins; old default
    /// commands are updated.
    public static func runnable(_ actions: [ActionDefinition]) -> [ActionDefinition] {
        var seen = Set<String>()
        return actions.filter { seen.insert($0.id).inserted }.map { action in
            var action = action
            if let updated = replacedDefaults[action.command] { action.command = updated }
            return action
        }
    }
}
