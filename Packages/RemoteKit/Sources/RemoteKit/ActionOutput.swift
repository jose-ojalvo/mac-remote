import Foundation

/// An action's output, parsed so it can be shown properly instead of as console text.
///
/// Recognizes the most common shapes of command output: a short message, «key: value»
/// pairs, columns (df, ps, ls -l…), JSON and, failing that, plain lines of text.
public enum ActionOutput: Equatable, Sendable {
    case empty
    /// A single short line: shown as a message.
    case message(String)
    case keyValues([KeyValue])
    /// Several data lists, each with its title («## Title» lines), e.g. one block per disk.
    case sections([Section])
    case table(Table)
    /// JSON, already pretty-printed.
    case json(String)
    case lines([String])

    public struct KeyValue: Equatable, Sendable, Identifiable {
        public var key: String
        public var value: String
        public var id: String { key + "\u{1F}" + value }

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    public struct Section: Equatable, Sendable {
        public var title: String
        public var pairs: [KeyValue]

        public init(title: String, pairs: [KeyValue]) {
            self.title = title
            self.pairs = pairs
        }
    }

    public struct Table: Equatable, Sendable {
        public var headers: [String]
        public var rows: [[String]]
        /// Numeric columns (counts, percentages, sizes): right-aligned.
        public var numericColumns: Set<Int>

        public init(headers: [String], rows: [[String]], numericColumns: Set<Int>) {
            self.headers = headers
            self.rows = rows
            self.numericColumns = numericColumns
        }
    }

    public static let maxMessageLength = 120

    public init(_ raw: String) {
        let text = Self.clean(raw)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).replacingOccurrences(of: "\t", with: "    ") }
            .map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? "" : $0 }
        let content = lines.filter { !$0.isEmpty }

        guard !content.isEmpty else { self = .empty; return }
        if let json = Self.parseJSON(text) { self = json; return }
        if content.count == 1, content[0].count <= Self.maxMessageLength {
            self = .message(content[0].trimmingCharacters(in: .whitespaces))
            return
        }
        if let sections = Self.sections(content) { self = .sections(sections); return }
        if let pairs = Self.keyValues(content) { self = .keyValues(pairs); return }
        if let table = Self.table(content) { self = .table(table); return }
        self = .lines(Self.trimBlankEdges(lines))
    }

    // MARK: - Cleanup

    /// Strips terminal colors and control codes (ANSI) and carriage returns.
    public static func clean(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: #"\x{1B}\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\x{1B}\][^\x{07}]*\x{07}"#, with: "", options: .regularExpression)
        // Progress bars that rewrite themselves with \r: keep the last bit of each line.
        result = result.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.split(separator: "\r", omittingEmptySubsequences: false).last.map(String.init) ?? "" }
            .joined(separator: "\n")
        return result
    }

    private static func trimBlankEdges(_ lines: [String]) -> [String] {
        var lines = lines
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    // MARK: - JSON

    private static func parseJSON(_ text: String) -> ActionOutput? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "{" || first == "[",
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        // A flat object of simple values reads better as a data list.
        if let dictionary = object as? [String: Any], !dictionary.isEmpty,
           dictionary.values.allSatisfy({ !($0 is [Any]) && !($0 is [String: Any]) }) {
            let sorted = dictionary.sorted { $0.key < $1.key }
            return .keyValues(sorted.map { KeyValue(key: $0.key, value: describe($0.value)) })
        }
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let pretty = try? JSONSerialization.data(withJSONObject: object, options: options),
              let text = String(bytes: pretty, encoding: .utf8) else { return nil }
        return ActionOutput.json(text)
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case is NSNull: return "—"
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return number.boolValue ? L("Sí") : L("No")
        default: return "\(value)"
        }
    }

    // MARK: - Key: value

    /// A constant, valid pattern: nil never happens (and would only mean «no key: value lines»).
    private static let keyValuePattern = try? NSRegularExpression(
        pattern: #"^\s*([^:=]{1,40}?)\s*(?::|=)\s+(\S.*)$|^\s*([^:=]{1,40}?)\s*:\s*$"#
    )

    private static func keyValues(_ lines: [String]) -> [KeyValue]? {
        guard lines.count >= 2 else { return nil }
        var pairs: [KeyValue] = []
        var misses = 0
        for line in lines {
            guard let pair = pair(line) else { misses += 1; continue }
            pairs.append(pair)
        }
        return pairs.count >= 2 && Double(misses) <= Double(lines.count) * 0.2 ? pairs : nil
    }

    private static func pair(_ line: String) -> KeyValue? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = keyValuePattern?.firstMatch(in: line, range: range),
              let keyRange = Range(match.range(at: 1), in: line),
              let valueRange = Range(match.range(at: 2), in: line) else { return nil }
        let key = line[keyRange].trimmingCharacters(in: .whitespaces)
        // Paths and URLs contain «:», but they aren't keys.
        guard !key.contains("/"), !key.isEmpty else { return nil }
        return KeyValue(key: key, value: line[valueRange].trimmingCharacters(in: .whitespaces))
    }

    /// «## Title» followed by «key: value» pairs, one or more times. Everything has to fit:
    /// a stray line left over means these aren't sections.
    private static func sections(_ lines: [String]) -> [Section]? {
        guard lines.first?.hasPrefix("## ") == true else { return nil }
        var sections: [Section] = []
        for line in lines {
            if line.hasPrefix("## ") {
                let title = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { return nil }
                sections.append(Section(title: title, pairs: []))
            } else if let pair = pair(line) {
                sections[sections.count - 1].pairs.append(pair)
            } else {
                return nil
            }
        }
        return sections.allSatisfy { !$0.pairs.isEmpty } ? sections : nil
    }

    // MARK: - Tables

    private static func table(_ lines: [String]) -> Table? {
        guard lines.count >= 2 else { return nil }
        var headers = lines[0].split(whereSeparator: \.isWhitespace).map(String.init)
        let rows = lines.dropFirst().map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        guard headers.count >= 2, headers.count <= 12 else { return nil }
        // A header isn't a data row: no standalone numbers.
        guard headers.allSatisfy({ Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) == nil }) else { return nil }

        let counts = rows.map(\.count)
        // «Mounted on», «Process ID»… two header words for a single column.
        if counts.filter({ $0 == headers.count - 1 }).count > counts.filter({ $0 >= headers.count }).count, headers.count >= 3 {
            let last = headers.removeLast()
            headers[headers.count - 1] += " " + last
        }
        let width = headers.count
        let fitting = rows.filter { $0.count >= width }
        guard Double(fitting.count) >= Double(rows.count) * 0.8, !fitting.isEmpty else { return nil }

        // Whatever is left over goes into the last column (paths or names with spaces).
        let cells = fitting.map { row in Array(row.prefix(width - 1)) + [row.dropFirst(width - 1).joined(separator: " ")] }
        var numeric = Set<Int>()
        for column in 0..<width where cells.allSatisfy({ isNumeric($0[column]) }) {
            numeric.insert(column)
        }
        // Columns that aren't quantities: we need at least one numeric column to trust it.
        guard !numeric.isEmpty else { return nil }
        return Table(headers: headers, rows: cells, numericColumns: numeric)
    }

    /// 12, 3.5, 45%, 926Gi, 1,2G, 404k, -3…
    static func isNumeric(_ cell: String) -> Bool {
        cell.range(of: #"^-?[0-9]+([.,][0-9]+)?(%|[KMGTPkmgtp]i?[Bb]?|[Bb])?$"#, options: .regularExpression) != nil
    }

    /// A fraction (0…1) if the cell is «45%».
    public static func percentage(_ cell: String) -> Double? {
        guard cell.hasSuffix("%"), let value = Double(cell.dropLast().replacingOccurrences(of: ",", with: ".")) else { return nil }
        return min(max(value / 100, 0), 1)
    }

    /// Long executable paths read better by their final component.
    public static func displayCell(_ cell: String) -> String {
        guard cell.count > 28, cell.hasPrefix("/"), let last = cell.split(separator: "/").last else { return cell }
        return String(last)
    }
}
