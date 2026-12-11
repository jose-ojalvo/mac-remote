import Testing
@testable import RemoteKit

@Suite("Presentación de la salida de las acciones")
struct ActionOutputTests {
    @Test func nothingIsEmpty() {
        #expect(ActionOutput("") == .empty)
        #expect(ActionOutput("  \n\n ") == .empty)
    }

    @Test func oneShortLineIsAMessage() {
        #expect(ActionOutput("hola desde el Mac\n") == .message("hola desde el Mac"))
    }

    @Test func colonsBecomeAListOfData() {
        let output = ActionOutput("Tamaño: 460Gi\nUsado: 356Gi\nLibre: 61Gi\nOcupado: 86%\n")
        #expect(output == .keyValues([
            .init(key: "Tamaño", value: "460Gi"),
            .init(key: "Usado", value: "356Gi"),
            .init(key: "Libre", value: "61Gi"),
            .init(key: "Ocupado", value: "86%"),
        ]))
        #expect(ActionOutput.percentage("86%") == 0.86)
    }

    @Test func headingsSplitDataIntoSections() {
        let output = ActionOutput("## Macintosh HD\nLibre: 72 GB\nOcupación: 85%\n\n## Samsung-SSD\nLibre: 144 GB\n")
        #expect(output == .sections([
            .init(title: "Macintosh HD", pairs: [.init(key: "Libre", value: "72 GB"), .init(key: "Ocupación", value: "85%")]),
            .init(title: "Samsung-SSD", pairs: [.init(key: "Libre", value: "144 GB")]),
        ]))
        // Una línea que no es dato ni título: no son secciones.
        guard case .lines = ActionOutput("## Uno\nLibre: 1\nesto no encaja\n## Dos\nLibre: 2") else {
            Issue.record("Debería caer a líneas"); return
        }
        // Un título sin datos tampoco.
        #expect(ActionOutput("## Uno\n## Dos\nLibre: 2") != .sections([.init(title: "Dos", pairs: [.init(key: "Libre", value: "2")])]))
    }

    @Test func pathsAndUrlsAreNotKeys() {
        let output = ActionOutput("Abre https://example.com\nmira /usr/bin: ahí\nlisto")
        guard case .lines = output else { Issue.record("\(output)"); return }
    }

    @Test func dfBecomesATableWithTwoWordHeader() throws {
        let raw = """
        Filesystem        Size    Used   Avail Capacity iused ifree %iused  Mounted on
        /dev/disk3s3s1   460Gi    13Gi    61Gi    18%    484k  635M    0%   /
        /dev/disk3s1     460Gi   356Gi    61Gi    86%    2.1M  635M    0%   /System/Volumes/Data
        """
        guard case .table(let table) = ActionOutput(raw) else { Issue.record("no es tabla"); return }
        #expect(table.headers.last == "Mounted on")
        #expect(table.headers.count == 9)
        #expect(table.rows.count == 2)
        #expect(table.rows[1].last == "/System/Volumes/Data")
        #expect(table.numericColumns.isSuperset(of: [1, 2, 3, 4]))
        #expect(!table.numericColumns.contains(0))
    }

    @Test func psKeepsPathsWithSpacesInTheLastColumn() {
        let raw = """
         %CPU COMM
         44.0 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
         29.2 /Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper
        """
        guard case .table(let table) = ActionOutput(raw) else { Issue.record("no es tabla"); return }
        #expect(table.headers == ["%CPU", "COMM"])
        #expect(table.rows[1][1].hasSuffix("MacOS/Claude Helper"))
        #expect(table.numericColumns == [0])
        #expect(ActionOutput.displayCell(table.rows[1][1]) == "Claude Helper")
        #expect(ActionOutput.displayCell("/bin/ls") == "/bin/ls")
    }

    @Test func flatJsonIsAListAndNestedIsPretty() {
        #expect(ActionOutput(#"{"ok": true, "n": 3}"#) == .keyValues([
            .init(key: "n", value: "3"), .init(key: "ok", value: "Sí"),
        ]))
        guard case .json(let text) = ActionOutput(#"{"a":[1,2]}"#) else { Issue.record("no es JSON"); return }
        #expect(text.contains("\n"))
    }

    @Test func terminalColorsAndProgressAreCleaned() {
        #expect(ActionOutput("\u{1B}[32mlisto\u{1B}[0m") == .message("listo"))
        #expect(ActionOutput("10%\r50%\r100% hecho") == .message("100% hecho"))
    }

    @Test func proseStaysAsLines() {
        let output = ActionOutput("Primera línea de un texto largo\nsegunda línea\n\ntercera")
        #expect(output == .lines(["Primera línea de un texto largo", "segunda línea", "", "tercera"]))
    }
}
