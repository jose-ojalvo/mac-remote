import Foundation

/// La salida de una acción, interpretada para enseñarla bien en vez de como texto de consola.
///
/// Reconoce las formas más habituales de la salida de un comando: un mensaje corto, pares
/// «clave: valor», columnas (df, ps, ls -l…), JSON y, si no, texto por líneas.
public enum ActionOutput: Equatable, Sendable {
    case empty
    /// Una sola línea corta: se enseña como mensaje.
    case message(String)
    case keyValues([KeyValue])
    /// Varias listas de datos con su título (líneas «## Título»), por ejemplo un bloque por disco.
    case sections([Section])
    case table(Table)
    /// JSON ya formateado con sangría.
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
        /// Columnas numéricas (cantidades, porcentajes, tamaños): se alinean a la derecha.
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

    // MARK: - Limpieza

    /// Quita colores y códigos de control de terminal (ANSI) y retornos de carro.
    public static func clean(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: #"\x{1B}\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\x{1B}\][^\x{07}]*\x{07}"#, with: "", options: .regularExpression)
        // Barras de progreso que se reescriben con \r: nos quedamos con lo último de cada línea.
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
        // Un objeto plano de valores sencillos se lee mejor como lista de datos.
        if let dictionary = object as? [String: Any], !dictionary.isEmpty,
           dictionary.values.allSatisfy({ !($0 is [Any]) && !($0 is [String: Any]) }) {
            return .keyValues(dictionary.keys.sorted().map { KeyValue(key: $0, value: describe(dictionary[$0]!)) })
        }
        guard let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return ActionOutput.json(String(decoding: pretty, as: UTF8.self))
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case is NSNull: return "—"
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return number.boolValue ? "Sí" : "No"
        default: return "\(value)"
        }
    }

    // MARK: - Clave: valor

    private static let keyValuePattern = try! NSRegularExpression(pattern: #"^\s*([^:=]{1,40}?)\s*(?::|=)\s+(\S.*)$|^\s*([^:=]{1,40}?)\s*:\s*$"#)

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
        guard let match = keyValuePattern.firstMatch(in: line, range: range),
              let keyRange = Range(match.range(at: 1), in: line),
              let valueRange = Range(match.range(at: 2), in: line) else { return nil }
        let key = line[keyRange].trimmingCharacters(in: .whitespaces)
        // Las rutas y URLs tienen «:», pero no son claves.
        guard !key.contains("/"), !key.isEmpty else { return nil }
        return KeyValue(key: key, value: line[valueRange].trimmingCharacters(in: .whitespaces))
    }

    /// «## Título» seguido de pares «clave: valor», una o más veces. Todo tiene que encajar:
    /// si sobra una línea suelta no son secciones.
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

    // MARK: - Tablas

    private static func table(_ lines: [String]) -> Table? {
        guard lines.count >= 2 else { return nil }
        var headers = lines[0].split(whereSeparator: \.isWhitespace).map(String.init)
        let rows = lines.dropFirst().map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        guard headers.count >= 2, headers.count <= 12 else { return nil }
        // Una cabecera no es una fila de datos: sin números sueltos.
        guard headers.allSatisfy({ Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) == nil }) else { return nil }

        let counts = rows.map(\.count)
        // «Mounted on», «Process ID»… dos palabras de cabecera para una sola columna.
        if counts.filter({ $0 == headers.count - 1 }).count > counts.filter({ $0 >= headers.count }).count, headers.count >= 3 {
            let last = headers.removeLast()
            headers[headers.count - 1] += " " + last
        }
        let width = headers.count
        let fitting = rows.filter { $0.count >= width }
        guard Double(fitting.count) >= Double(rows.count) * 0.8, !fitting.isEmpty else { return nil }

        // Lo que sobra va a la última columna (rutas o nombres con espacios).
        let cells = fitting.map { row in Array(row.prefix(width - 1)) + [row.dropFirst(width - 1).joined(separator: " ")] }
        var numeric = Set<Int>()
        for column in 0..<width where cells.allSatisfy({ isNumeric($0[column]) }) {
            numeric.insert(column)
        }
        // Columnas que no son de cantidades: necesitamos al menos una con números para fiarnos.
        guard !numeric.isEmpty else { return nil }
        return Table(headers: headers, rows: cells, numericColumns: numeric)
    }

    /// 12, 3.5, 45%, 926Gi, 1,2G, 404k, -3…
    static func isNumeric(_ cell: String) -> Bool {
        cell.range(of: #"^-?[0-9]+([.,][0-9]+)?(%|[KMGTPkmgtp]i?[Bb]?|[Bb])?$"#, options: .regularExpression) != nil
    }

    /// Un porcentaje (0…1) si la celda es «45%».
    public static func percentage(_ cell: String) -> Double? {
        guard cell.hasSuffix("%"), let value = Double(cell.dropLast().replacingOccurrences(of: ",", with: ".")) else { return nil }
        return min(max(value / 100, 0), 1)
    }

    /// Las rutas largas de ejecutables se leen mejor por su nombre final.
    public static func displayCell(_ cell: String) -> String {
        guard cell.count > 28, cell.hasPrefix("/"), let last = cell.split(separator: "/").last else { return cell }
        return String(last)
    }
}
