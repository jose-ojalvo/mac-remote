import RemoteKit
import XCTest

// The dashboard: quick actions, status cards and the Mac's power controls.
extension MacRemoteUITests {

    // MARK: Dashboard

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

        // «Key: value» is shown as a data sheet, not as console text.
        app.buttons["action.disk"].tap()
        XCTAssertTrue(app.staticTexts["Hecho"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Libre"].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["61Gi"].exists)
        XCTAssertFalse(app.staticTexts["Libre: 61Gi"].exists)
        // And the original text is still at hand.
        app.buttons["result.menu"].tap()
        app.buttons["Ver texto original"].tap()
        XCTAssertTrue(app.staticTexts["result.raw"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["result.raw"].label.contains("Libre: 61Gi"))
        closeResult()
    }

    func testStatusCardsOpenTheirDetail() throws {
        // No custom actions (other tests leave theirs).
        try Data("[]".utf8).write(to: try home.appendingPathComponent("actions.json"))
        // Test trash on the startup disk, with 2 MB.
        let trash = try home.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data(count: 2 * 1_048_576).write(to: trash.appendingPathComponent("basura.bin"))
        try launchPaired()
        // With no custom actions, the quick actions section doesn't appear.
        XCTAssertTrue(app.buttons["status.disk"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Acciones rápidas"].exists)

        app.buttons["status.disk"].tap()
        XCTAssertTrue(app.staticTexts["Libre"].waitForExistence(timeout: 20), "No salió el detalle del disco")
        let startupDisk = app.staticTexts.containing(NSPredicate(format: "label ENDSWITH %@", "(arranque)")).firstMatch
        XCTAssertTrue(startupDisk.exists, "Falta el bloque del disco de arranque")
        // iOS 26 presents it as a pop-up menu button (opens a dialog): look it up by identifier.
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

        // The battery card only shows up if the Mac has a battery.
        if app.buttons["status.battery"].exists {
            app.buttons["status.battery"].tap()
            XCTAssertTrue(app.staticTexts["Salud"].waitForExistence(timeout: 20), "No salió el detalle de la batería")
            closeResult()
        }
        // No «Mac» title above the controls: it's already the screen's name.
        XCTAssertFalse(app.staticTexts["Mac"].exists)
    }

    func testConfirmedActionAsksFirst() throws {
        try writeActions()
        try launchPaired()

        app.buttons["action.danger"].tap()
        let run = app.buttons["Ejecutar"]
        XCTAssertTrue(run.waitForExistence(timeout: 5), "No pidió confirmación")
        // Cancel runs nothing.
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
        // The notice depends on whether the Mac has FileVault: the script asks fdesetup.
        let fileVault = ProcessInfo.processInfo.environment["MACREMOTE_FILEVAULT"]
        let warning = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'FileVault está activado'")).firstMatch
        if fileVault == "true" { XCTAssertTrue(warning.waitForExistence(timeout: 3), "No avisó de FileVault") }
        if fileVault == "false" { XCTAssertFalse(warning.exists) }
        let sheetRestart = app.sheets.buttons["Reiniciar"]
        if sheetRestart.exists { sheetRestart.tap() } else { confirm.tap() }
        XCTAssertTrue(app.staticTexts["Reiniciando el Mac…"].waitForExistence(timeout: 10))

        // The test agent only logs the commands.
        let deadline = Date().addingTimeInterval(5)
        while try powerLog().count < before + 3, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(Array(try powerLog().suffix(3)), ["lockScreen", "sleepDisplay", "restart"])
    }

    func testKeepAwakeToggle() throws {
        try launchPaired()
        let toggle = app.switches["keepAwake"]
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tapSwitch()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        toggle.tapSwitch()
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

        // With the permission installed on the Mac, the toggle appears.
        try Data().write(to: try home.appendingPathComponent("lid-closed-available"))
        app.launchArguments = spanish
        app.launch()
        waitConnected()
        let toggle = app.switches["lidClosed"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        let before = try powerLog().count
        toggle.tapSwitch()
        // Before enabling it, it warns about the risk.
        let activate = app.buttons["Activar"]
        XCTAssertTrue(activate.waitForExistence(timeout: 5), "No avisó antes de activarlo")
        activate.tap()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        toggle.tapSwitch()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(Array(try powerLog().dropFirst(before)), ["lidClosed on", "lidClosed off"])
    }
}
