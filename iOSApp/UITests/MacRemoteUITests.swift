import RemoteKit
import XCTest

/// Pruebas de la app del iPhone contra el agente real del Mac en modo de pruebas.
/// Las lanza scripts/test-all.sh, que pasa la carpeta del agente en TEST_RUNNER_MACREMOTE_TEST_HOME.
@MainActor
final class MacRemoteUITests: XCTestCase {
    private var app: XCUIApplication!

    private var home: URL {
        get throws {
            let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MACREMOTE_TEST_HOME"], "Lánzalo con scripts/test-all.sh")
            return URL(fileURLWithPath: path)
        }
    }

    /// Hace de persona delante del Mac: pulsa «Permitir» en cuanto aparece una solicitud.
    private var approver: Thread?

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiTestReset"]
        try startApprover()
    }

    override func tearDown() async throws {
        approver?.cancel()
        app.terminate()
        try? FileManager.default.removeItem(at: try home.appendingPathComponent("lid-closed-available"))
    }

    // MARK: Ayudas

    /// Espera a que el agente publique una invitación nueva (cada emparejamiento la consume).
    private func freshLink(after previous: String? = nil) throws -> String {
        let file = try home.appendingPathComponent("pairing-link.txt")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let link = try? String(contentsOf: file, encoding: .utf8), link != previous { return link }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw XCTSkip("El agente no publicó una invitación nueva")
    }

    private func startApprover() throws {
        let request = try home.appendingPathComponent("pairing-request.json")
        let decision = try home.appendingPathComponent("pairing-decision")
        let thread = Thread {
            while !Thread.current.isCancelled {
                if FileManager.default.fileExists(atPath: request.path), !FileManager.default.fileExists(atPath: decision.path) {
                    try? Data("allow".utf8).write(to: decision, options: .atomic)
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        thread.start()
        approver = thread
    }

    /// La solicitud que enseña el Mac (phone, name, code), cuando la hay.
    private func waitForRequestOnTheMac() throws -> [String: String] {
        let file = try home.appendingPathComponent("pairing-request.json")
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let data = try? Data(contentsOf: file),
               let request = try? JSONSerialization.jsonObject(with: data) as? [String: String] { return request }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw XCTSkip("El Mac no enseñó ninguna solicitud")
    }

    private func decideOnTheMac(_ allow: Bool) throws {
        try Data((allow ? "allow" : "deny").utf8).write(to: try home.appendingPathComponent("pairing-decision"), options: .atomic)
    }

    private func powerLog() throws -> [String] {
        let text = (try? String(contentsOf: try home.appendingPathComponent("power.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// Empareja usando el atajo de desarrollo (el enlace llega al arrancar).
    private func launchPaired() throws {
        app.launchEnvironment["MACREMOTE_PAIR_LINK"] = try freshLink()
        app.launch()
        waitConnected()
    }

    private func waitConnected(timeout: TimeInterval = 30) {
        let phase = app.staticTexts["connection.phase"]
        XCTAssertTrue(phase.waitForExistence(timeout: timeout), "No aparece el panel")
        let connected = NSPredicate(format: "label == %@", "Conectado")
        expectation(for: connected, evaluatedWith: phase)
        waitForExpectations(timeout: timeout)
    }

    private func paste(_ link: String) {
        app.buttons["pairing.paste"].tap()
        // Dentro de una alerta SwiftUI el campo pierde su identificador: lo buscamos en la alerta.
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "No se abrió la alerta del enlace")
        field.tap()
        field.typeText(link)
        app.alerts.buttons["Emparejar"].tap()
    }

    private func craftedLink(token: Data = RandomBytes.make(16), expires: Date = .now.addingTimeInterval(120)) throws -> String {
        let real = try PairingInvite(linkString: try freshLink())
        let invite = PairingInvite(server: real.server, macKey: real.macKey, macName: real.macName, token: token, expires: expires)
        return try invite.link().absoluteString
    }

    private func writeActions() throws {
        let actions: [[String: Any]] = [
            ["id": "hello", "title": "Saludar", "symbol": "hand.wave", "command": "echo hola desde el Mac"],
            ["id": "danger", "title": "Peligrosa", "symbol": "exclamationmark.triangle", "command": "echo confirmada", "confirm": true],
            ["id": "fails", "title": "Falla", "symbol": "xmark", "command": "echo mal >&2; exit 2"],
            ["id": "disk", "title": "Disco", "symbol": "internaldrive", "command": "printf 'Usado: 356Gi\\nLibre: 61Gi\\nOcupado: 86%%\\n'"],
        ]
        try JSONSerialization.data(withJSONObject: actions).write(to: try home.appendingPathComponent("actions.json"))
    }

    private func closeResult() {
        app.buttons["Listo"].tap()
        XCTAssertTrue(app.buttons["Listo"].waitForNonExistence(timeout: 5))
    }

    // MARK: Emparejamiento

    func testPairByPastingTheLink() throws {
        app.launch()
        XCTAssertTrue(app.staticTexts["Conecta tu Mac"].waitForExistence(timeout: 10))
        paste(try freshLink())
        waitConnected()
        XCTAssertTrue(app.staticTexts["CPU"].waitForExistence(timeout: 10) || app.otherElements.staticTexts["CPU"].exists)
    }

    func testThePhoneShowsTheSameCodeAsTheMac() throws {
        approver?.cancel()
        app.launch()
        paste(try freshLink())
        let code = app.staticTexts["pairing.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20), "No enseñó el código")
        XCTAssertEqual(code.label, try waitForRequestOnTheMac()["code"])
        try decideOnTheMac(true)
        waitConnected()
    }

    func testRejectingOnTheMacShowsWhy() throws {
        approver?.cancel()
        app.launch()
        paste(try freshLink())
        XCTAssertTrue(app.staticTexts["pairing.code"].waitForExistence(timeout: 20))
        try decideOnTheMac(false)
        let error = app.staticTexts["pairing.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertTrue(error.label.contains("Se rechazó en el Mac"), error.label)
    }

    func testInvalidLinkShowsAnError() throws {
        app.launch()
        paste("macremote://pair?d=estonoesunainvitacion")
        let error = app.staticTexts["pairing.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("no es una invitación válida"), error.label)
    }

    func testWrongTokenIsRejectedByTheMac() throws {
        app.launch()
        paste(try craftedLink())
        let error = app.staticTexts["pairing.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 25))
        XCTAssertTrue(error.label.contains("incorrecto"), error.label)
    }

    func testExpiredLinkIsRejectedOnThePhone() throws {
        app.launch()
        paste(try craftedLink(expires: .now.addingTimeInterval(-5)))
        let error = app.staticTexts["pairing.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("caducado"), error.label)
    }

    func testExternalLinkAsksBeforePairing() throws {
        app.launch()
        XCTAssertTrue(app.staticTexts["Conecta tu Mac"].waitForExistence(timeout: 10))
        let link = try freshLink()

        app.open(URL(string: link)!)
        let alert = app.alerts.element
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "No pidió confirmación")
        XCTAssertTrue(alert.label.hasPrefix("¿Emparejar con"), alert.label)
        alert.buttons["Cancelar"].tap()
        XCTAssertTrue(app.staticTexts["Conecta tu Mac"].waitForExistence(timeout: 5))

        app.open(URL(string: link)!)
        XCTAssertTrue(app.alerts.element.waitForExistence(timeout: 10))
        app.alerts.buttons["Emparejar"].tap()
        waitConnected()
    }

    // MARK: Panel

    func testQuickActions() throws {
        try writeActions()
        try launchPaired()

        app.buttons["action.hello"].tap()
        XCTAssertTrue(app.staticTexts["Hecho"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["result.output"].label.contains("hola desde el Mac"))
        closeResult()

        app.buttons["action.fails"].tap()
        XCTAssertTrue(app.staticTexts["Terminó con un error (código 2)"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["result.output"].label.contains("mal"))
        closeResult()

        // «Clave: valor» se ve como ficha de datos, no como texto de consola.
        app.buttons["action.disk"].tap()
        XCTAssertTrue(app.staticTexts["Hecho"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Libre"].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["61Gi"].exists)
        XCTAssertFalse(app.staticTexts["Libre: 61Gi"].exists)
        // Y el texto original sigue a mano.
        app.buttons["result.menu"].tap()
        app.buttons["Ver texto original"].tap()
        XCTAssertTrue(app.staticTexts["result.raw"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["result.raw"].label.contains("Libre: 61Gi"))
        closeResult()
    }

    func testStatusCardsOpenTheirDetail() throws {
        // Sin acciones propias (otras pruebas dejan las suyas).
        try Data("[]".utf8).write(to: try home.appendingPathComponent("actions.json"))
        // Papelera de prueba del disco de arranque, con 2 MB.
        let trash = try home.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data(count: 2 * 1_048_576).write(to: trash.appendingPathComponent("basura.bin"))
        try launchPaired()
        // Sin acciones tuyas, la sección de acciones rápidas no aparece.
        XCTAssertTrue(app.buttons["status.disk"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Acciones rápidas"].exists)

        app.buttons["status.disk"].tap()
        XCTAssertTrue(app.staticTexts["Libre"].waitForExistence(timeout: 20), "No salió el detalle del disco")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label ENDSWITH %@", "(arranque)")).firstMatch.exists, "Falta el bloque del disco de arranque")
        // iOS 26 lo presenta como botón de menú emergente (abre un diálogo): se busca por identificador.
        let trashButton = app.descendants(matching: .any).matching(identifier: "tool.emptyTrash").firstMatch
        XCTAssertTrue(trashButton.waitForExistence(timeout: 10), "No salió el botón de la papelera")
        XCTAssertTrue(trashButton.label.contains("libera 2"), "El botón no dice cuánto libera: \(trashButton.label)")
        trashButton.tap()
        let empty = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Vaciar y liberar 2")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 5), "No pidió confirmación con lo que se libera")
        empty.tap()
        let done = app.staticTexts["tool.trashDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 20))
        XCTAssertTrue(done.label.hasPrefix("Liberados 2"), done.label)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
        closeResult()

        app.buttons["status.cpu"].tap()
        XCTAssertTrue(app.staticTexts["Estado térmico"].waitForExistence(timeout: 20), "No salió el detalle de la CPU")
        XCTAssertTrue(app.staticTexts["Temperatura"].exists, "Falta la temperatura de la CPU")
        XCTAssertTrue(app.staticTexts["Proceso"].waitForExistence(timeout: 20), "No salió la tabla de procesos")
        closeResult()

        app.buttons["status.memory"].tap()
        XCTAssertTrue(app.staticTexts["Presión de memoria"].waitForExistence(timeout: 20), "No salió el detalle de la memoria")
        XCTAssertTrue(app.staticTexts["Lo que más memoria usa"].waitForExistence(timeout: 10), "No salieron las apps")
        closeResult()

        // La tarjeta de batería solo sale si el Mac tiene batería.
        if app.buttons["status.battery"].exists {
            app.buttons["status.battery"].tap()
            XCTAssertTrue(app.staticTexts["Salud"].waitForExistence(timeout: 20), "No salió el detalle de la batería")
            closeResult()
        }
        // Sin el título «Mac» encima de los controles: ya es el nombre de la pantalla.
        XCTAssertFalse(app.staticTexts["Mac"].exists)
    }

    func testConfirmedActionAsksFirst() throws {
        try writeActions()
        try launchPaired()

        app.buttons["action.danger"].tap()
        let run = app.buttons["Ejecutar"]
        XCTAssertTrue(run.waitForExistence(timeout: 5), "No pidió confirmación")
        // Cancelar no ejecuta nada.
        if app.buttons["Cancelar"].exists { app.buttons["Cancelar"].tap() } else { app.tap() }
        XCTAssertFalse(app.staticTexts["Hecho"].waitForExistence(timeout: 2))

        app.buttons["action.danger"].tap()
        app.buttons["Ejecutar"].tap()
        XCTAssertTrue(app.staticTexts["Hecho"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["result.output"].label.contains("confirmada"))
        closeResult()
    }

    func testMacControls() throws {
        try launchPaired()
        let before = try powerLog().count

        let lock = app.buttons["system.lock"]
        scrollTo(lock)
        lock.tap()
        XCTAssertTrue(app.staticTexts["Pantalla bloqueada"].waitForExistence(timeout: 10))

        app.buttons["system.sleepDisplay"].tap()
        XCTAssertTrue(app.staticTexts["Pantalla apagada"].waitForExistence(timeout: 10))

        app.buttons["system.restart"].tap()
        let confirm = app.buttons["Reiniciar"].firstMatch
        XCTAssertTrue(app.staticTexts["¿Reiniciar el Mac?"].waitForExistence(timeout: 5), "No pidió confirmación")
        // El aviso depende de si el Mac tiene FileVault: el script lo pregunta a fdesetup.
        let fileVault = ProcessInfo.processInfo.environment["MACREMOTE_FILEVAULT"]
        let warning = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'FileVault está activado'")).firstMatch
        if fileVault == "true" { XCTAssertTrue(warning.waitForExistence(timeout: 3), "No avisó de FileVault") }
        if fileVault == "false" { XCTAssertFalse(warning.exists) }
        app.sheets.buttons["Reiniciar"].exists ? app.sheets.buttons["Reiniciar"].tap() : confirm.tap()
        XCTAssertTrue(app.staticTexts["Reiniciando el Mac…"].waitForExistence(timeout: 10))

        // El agente de pruebas solo anota las órdenes.
        let deadline = Date().addingTimeInterval(5)
        while try powerLog().count < before + 3, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(Array(try powerLog().suffix(3)), ["lockScreen", "sleepDisplay", "restart"])
    }

    func testKeepAwakeToggle() throws {
        try launchPaired()
        let toggle = app.switches["keepAwake"]
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
    }

    func testLidClosedModeNeedsThePermissionOnTheMac() throws {
        try launchPaired()
        let unavailable = app.descendants(matching: .any)["lidClosed.unavailable"]
        scrollTo(unavailable)
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5), "Sin permiso debería explicar cómo activarlo")
        XCTAssertFalse(app.switches["lidClosed"].exists)
        app.terminate()

        // Con el permiso instalado en el Mac aparece el interruptor.
        try Data().write(to: try home.appendingPathComponent("lid-closed-available"))
        app.launchArguments = []
        app.launch()
        waitConnected()
        let toggle = app.switches["lidClosed"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        let before = try powerLog().count
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        // Antes de activarlo avisa del riesgo.
        let activate = app.buttons["Activar"]
        XCTAssertTrue(activate.waitForExistence(timeout: 5), "No avisó antes de activarlo")
        activate.tap()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(Array(try powerLog().dropFirst(before)), ["lidClosed on", "lidClosed off"])
    }

    private func inputLog() throws -> [String] {
        let text = (try? String(contentsOf: try home.appendingPathComponent("input.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    private func waitForInput(_ matches: @escaping ([String]) -> Bool, timeout: TimeInterval = 10) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if matches(try inputLog()) { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    func testSeeAndControlTheMacScreen() throws {
        try? FileManager.default.removeItem(at: try home.appendingPathComponent("input.log"))
        try launchPaired()
        let open = app.buttons["screen.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()

        // Llega la imagen del Mac (vídeo real por WebRTC desde el agente de pruebas).
        let video = app.descendants(matching: .any)["screen.video"]
        XCTAssertTrue(video.waitForExistence(timeout: 15), "No aparece la vista de vídeo:\n\(app.debugDescription)")
        let ready = expectation(for: NSPredicate(format: "value == 'ready'"), evaluatedWith: video)
        if XCTWaiter.wait(for: [ready], timeout: 30) != .completed {
            XCTFail("No llegó la imagen del Mac:\n\(app.debugDescription)")
            return
        }
        XCTAssertTrue(try inputLog().contains("screen start 1"))

        // Un toque en el centro es un clic en el centro de la pantalla del Mac.
        app.descendants(matching: .any)["screen.surface"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(try waitForInput { $0.contains("click left 0.50 0.50 x1") }, "El toque no llegó como clic: \((try? inputLog()) ?? [])")

        // Pellizcar amplía; el botón del zoom vuelve a la pantalla entera.
        let beforePinch = (try? inputLog().count) ?? 0
        app.descendants(matching: .any)["screen.surface"].pinch(withScale: 3, velocity: 2)
        let zoomReset = app.buttons["screen.zoomReset"]
        XCTAssertTrue(zoomReset.waitForExistence(timeout: 5), "No hizo zoom")
        // Un pellizco es zoom y nada más: no se cuela como rueda del ratón.
        XCTAssertFalse(((try? inputLog()) ?? []).dropFirst(beforePinch).contains { $0.hasPrefix("scroll") }, "El pellizco también desplazó en el Mac")
        // Con zoom, un dedo mueve la vista: no arrastra en el Mac.
        let before = (try? inputLog().count) ?? 0
        app.descendants(matching: .any)["screen.surface"].swipeLeft()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(((try? inputLog()) ?? []).dropFirst(before).contains { $0.hasPrefix("down") }, "Arrastró en el Mac en vez de mover la vista")
        zoomReset.tap()
        XCTAssertTrue(zoomReset.waitForNonExistence(timeout: 5))

        // Teclado: texto y un atajo con ⌘.
        app.buttons["screen.keyboard"].tap()
        let command = app.buttons["key.command"]
        XCTAssertTrue(command.waitForExistence(timeout: 5), "No aparece la barra de teclas")
        app.typeText("hola")
        XCTAssertTrue(try waitForInput { $0.joined().contains("text h") }, "No llegó el texto: \((try? inputLog()) ?? [])")
        command.tap()
        app.typeText("c")
        XCTAssertTrue(try waitForInput { $0.contains("key c command") }, "No llegó ⌘C: \((try? inputLog()) ?? [])")

        // Lo que se copia en el Mac llega al iPhone.
        try "copiado en el Mac".write(to: try home.appendingPathComponent("clipboard.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(app.descendants(matching: .any)["screen.copied"].waitForExistence(timeout: 5), "No avisó de lo copiado en el Mac")
        XCTAssertTrue(app.descendants(matching: .any)["screen.paste"].exists, "Falta el botón de pegar")

        // Con dos pantallas se puede elegir cuál ver.
        let displays = app.buttons["screen.displays"]
        XCTAssertTrue(displays.waitForExistence(timeout: 5), "No aparece el selector de pantalla")
        displays.tap()
        app.buttons["Monitor externo"].tap()
        XCTAssertTrue(try waitForInput { $0.contains("screen start 2") }, "No cambió de pantalla: \((try? inputLog()) ?? [])")
        XCTAssertTrue(try waitForInput { $0.contains("screen stop 1") }, "No soltó la primera pantalla")

        // Al cerrar, el Mac deja de compartir.
        app.buttons["screen.close"].tap()
        XCTAssertTrue(try waitForInput { $0.contains("screen stop 2") }, "El Mac siguió compartiendo")
        XCTAssertTrue(app.buttons["screen.open"].waitForExistence(timeout: 5))
    }

    func testPermissionsGuideWhenTheMacCannotBeControlled() throws {
        let missing = try home.appendingPathComponent("test-missing-permissions")
        try "accessibility".write(to: missing, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: missing) }
        try launchPaired()

        app.buttons["screen.open"].tap()
        // Falta Accesibilidad: la guía sale sola.
        let title = app.staticTexts["permissions.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "No salió la guía de permisos")
        XCTAssertEqual(title.label, "Prepara el Mac")
        let step2 = app.descendants(matching: .any)["permissions.step2"]
        XCTAssertTrue(step2.waitForExistence(timeout: 10))
        XCTAssertTrue(step2.label.contains("Falta"), step2.label)

        app.buttons["permissions.openAssistant"].tap()
        XCTAssertTrue(try waitForInput { $0.contains("permissions assistant") }, "No se abrió el asistente en el Mac")

        // Se concede en el Mac: la guía lo marca sola y deja volver a la pantalla.
        try FileManager.default.removeItem(at: missing)
        XCTAssertTrue(app.buttons["permissions.done"].waitForExistence(timeout: 15), "La guía no vio el permiso concedido")
        XCTAssertTrue(step2.label.contains("Listo"), step2.label)
        app.buttons["permissions.done"].tap()
        XCTAssertTrue(app.buttons["screen.keyboard"].waitForExistence(timeout: 5))
        let keyboard = app.buttons["screen.keyboard"]
        XCTAssertTrue(NSPredicate(format: "isEnabled == true").evaluate(with: keyboard) || keyboard.waitForEnabled(timeout: 20),
                      "Sigue en solo ver")
        app.buttons["screen.close"].tap()
    }

    func testHearTheMac() throws {
        try launchPaired()
        let hear = app.buttons["audio.hear"]
        XCTAssertTrue(hear.waitForExistence(timeout: 10))
        hear.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound start") }, "El Mac no empezó a mandar el sonido")
        XCTAssertTrue(app.staticTexts["audio.route"].waitForExistence(timeout: 5), "No dice por dónde suena")
        XCTAssertEqual(hear.value as? String, "Activado")
        hear.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound stop") }, "El Mac siguió mandando el sonido")
    }

    /// Altavoz y micrófono a la vez: la app tiene que seguir respondiendo (antes se rehacía el
    /// audio en bucle y se ralentizaba todo). El permiso de micrófono lo concede test-all.sh.
    func testHearAndTalkStayResponsive() throws {
        try launchPaired()
        let hear = app.buttons["audio.hear"]
        let talk = app.buttons["audio.talk"]
        XCTAssertTrue(hear.waitForExistence(timeout: 10))
        hear.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound start") }, "El Mac no empezó a mandar el sonido")
        talk.tap()
        XCTAssertTrue(try waitForInput { $0.contains("microphone start") }, "El micrófono no llegó a encenderse")
        XCTAssertTrue(try waitForInput { $0.contains("microphone receiving") }, "Al Mac no le llega la voz")

        // Unos segundos con los dos encendidos: nada se apaga solo ni da error…
        Thread.sleep(forTimeInterval: 6)
        XCTAssertFalse(app.staticTexts["audio.problem"].exists, "El audio dio un problema: \(app.staticTexts["audio.problem"].label)")
        XCTAssertFalse(try inputLog().contains("microphone stop"), "El micrófono se apagó solo")
        XCTAssertEqual(talk.value as? String, "Activado")

        // …y la interfaz responde al momento.
        let start = Date()
        talk.tap()
        XCTAssertTrue(try waitForInput { $0.contains("microphone stop") }, "No respondió al apagar el micrófono")
        XCTAssertLessThan(Date().timeIntervalSince(start), 4, "La app va lenta con el audio encendido")
        hear.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound stop") })
        XCTAssertEqual(try inputLog().filter { $0 == "microphone start" }.count, 1, "El micrófono se encendió más de una vez")
    }

    func testForgetTheMac() throws {
        try launchPaired()
        app.buttons["moreMenu"].tap()
        app.buttons["Olvidar este Mac"].tap()
        let forget = app.buttons["Olvidar"]
        XCTAssertTrue(forget.waitForExistence(timeout: 5), "No pidió confirmación")
        forget.tap()
        XCTAssertTrue(app.staticTexts["Conecta tu Mac"].waitForExistence(timeout: 10))
    }

    func testSurvivesGoingToBackground() throws {
        try launchPaired()
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        // Al volver se bloquea y desbloquea (en el simulador sin Face ID) y reconecta.
        waitConnected()
    }

    private func scrollTo(_ element: XCUIElement) {
        var attempts = 0
        while !element.isHittable, attempts < 6 {
            app.swipeUp()
            attempts += 1
        }
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
