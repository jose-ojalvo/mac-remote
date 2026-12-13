import XCTest

// Screen, audio, permissions and the app's life cycle.
extension MacRemoteUITests {

    // MARK: Screen

    func inputLog() throws -> [String] {
        let text = (try? String(contentsOf: try home.appendingPathComponent("input.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    func waitForInput(_ matches: @escaping ([String]) -> Bool, timeout: TimeInterval = 10) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if matches(try inputLog()) { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    /// What was copied on the Mac is kept in the clipboard history; tapping it pastes it on the Mac.
    func checkClipboardHistory() throws {
        app.buttons["screen.clipboardHistory"].tap()
        let item = app.descendants(matching: .any)["clipboard.item"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "El historial no guardó lo copiado en el Mac")
        XCTAssertTrue(app.staticTexts["copiado en el Mac"].exists)
        item.tap()
        XCTAssertTrue(try waitForInput { $0.contains("clipboard from phone") }, "No pegó en el Mac desde el historial")
        XCTAssertTrue(try waitForInput { $0.contains("key v command") }, "No pulsó ⌘V: \((try? inputLog()) ?? [])")
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "El historial siguió abierto tras pegar")
    }

    func testSeeAndControlTheMacScreen() throws {
        try? FileManager.default.removeItem(at: try home.appendingPathComponent("input.log"))
        try launchPaired()
        let open = app.buttons["screen.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()

        // The Mac's image arrives (real video over WebRTC from the test agent).
        let video = app.descendants(matching: .any)["screen.video"]
        XCTAssertTrue(video.waitForExistence(timeout: 15), "No aparece la vista de vídeo:\n\(app.debugDescription)")
        let ready = expectation(for: NSPredicate(format: "value == 'ready'"), evaluatedWith: video)
        if XCTWaiter.wait(for: [ready], timeout: 30) != .completed {
            XCTFail("No llegó la imagen del Mac:\n\(app.debugDescription)")
            return
        }
        XCTAssertTrue(try inputLog().contains("screen start 1"))

        // A tap in the center is a click in the center of the Mac's screen.
        app.descendants(matching: .any)["screen.surface"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let clicked = try waitForInput { $0.contains("click left 0.50 0.50 x1") }
        XCTAssertTrue(clicked, "El toque no llegó como clic: \((try? inputLog()) ?? [])")

        // Pinching zooms in; the zoom button goes back to the full screen.
        let beforePinch = (try? inputLog().count) ?? 0
        app.descendants(matching: .any)["screen.surface"].pinch(withScale: 3, velocity: 2)
        let zoomReset = app.buttons["screen.zoomReset"]
        XCTAssertTrue(zoomReset.waitForExistence(timeout: 5), "No hizo zoom")
        // A pinch is zoom and nothing else: it doesn't leak through as a mouse scroll.
        let afterPinch = ((try? inputLog()) ?? []).dropFirst(beforePinch)
        XCTAssertFalse(afterPinch.contains { $0.hasPrefix("scroll") }, "El pellizco también desplazó en el Mac")
        // When zoomed, one finger pans the view: it doesn't drag on the Mac.
        let before = (try? inputLog().count) ?? 0
        app.descendants(matching: .any)["screen.surface"].swipeLeft()
        Thread.sleep(forTimeInterval: 1)
        let afterSwipe = ((try? inputLog()) ?? []).dropFirst(before)
        XCTAssertFalse(afterSwipe.contains { $0.hasPrefix("down") }, "Arrastró en el Mac en vez de mover la vista")
        zoomReset.tap()
        XCTAssertTrue(zoomReset.waitForNonExistence(timeout: 5))

        // Keyboard: text and a ⌘ shortcut.
        app.buttons["screen.keyboard"].tap()
        let command = app.buttons["key.command"]
        XCTAssertTrue(command.waitForExistence(timeout: 5), "No aparece la barra de teclas")
        app.typeText("hola")
        XCTAssertTrue(try waitForInput { $0.joined().contains("text h") }, "No llegó el texto: \((try? inputLog()) ?? [])")
        command.tap()
        app.typeText("c")
        XCTAssertTrue(try waitForInput { $0.contains("key c command") }, "No llegó ⌘C: \((try? inputLog()) ?? [])")

        // What's copied on the Mac reaches the iPhone.
        try "copiado en el Mac".write(to: try home.appendingPathComponent("clipboard.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(app.descendants(matching: .any)["screen.copied"].waitForExistence(timeout: 5), "No avisó de lo copiado en el Mac")
        XCTAssertTrue(app.descendants(matching: .any)["screen.paste"].exists, "Falta el botón de pegar")

        try checkClipboardHistory()

        // With two displays you can choose which one to view.
        let displays = app.buttons["screen.displays"]
        XCTAssertTrue(displays.waitForExistence(timeout: 5), "No aparece el selector de pantalla")
        displays.tap()
        app.buttons["Monitor externo"].tap()
        XCTAssertTrue(try waitForInput { $0.contains("screen start 2") }, "No cambió de pantalla: \((try? inputLog()) ?? [])")
        XCTAssertTrue(try waitForInput { $0.contains("screen stop 1") }, "No soltó la primera pantalla")

        // On close, the Mac stops sharing.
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
        // Accessibility is missing: the guide appears on its own.
        let title = app.staticTexts["permissions.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "No salió la guía de permisos")
        XCTAssertEqual(title.label, "Prepara el Mac")
        let step2 = app.descendants(matching: .any)["permissions.step2"]
        XCTAssertTrue(step2.waitForExistence(timeout: 10))
        XCTAssertTrue(step2.label.contains("Falta"), step2.label)

        app.buttons["permissions.openAssistant"].tap()
        XCTAssertTrue(try waitForInput { $0.contains("permissions assistant") }, "No se abrió el asistente en el Mac")

        // Granted on the Mac: the guide ticks it off by itself and lets you go back to the screen.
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

    /// Opens the screen view and waits for its audio buttons.
    func openScreenForAudio() -> (hear: XCUIElement, talk: XCUIElement) {
        let open = app.buttons["screen.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let hear = app.buttons["screen.hear"]
        XCTAssertTrue(hear.waitForExistence(timeout: 10), "No hay botón de sonido en la pantalla:\n\(app.debugDescription)")
        XCTAssertTrue(hear.waitForEnabled(timeout: 15), "El botón de sonido sigue desactivado")
        return (hear, app.buttons["screen.talk"])
    }

    /// The sound is turned on from the screen view and keeps going after closing it (the video
    /// stops, with no floating window inside the app); the dashboard shows it, with a way to turn it off.
    func testHearTheMac() throws {
        try? FileManager.default.removeItem(at: try home.appendingPathComponent("input.log"))
        try launchPaired()
        let (hear, _) = openScreenForAudio()
        hear.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound start") }, "El Mac no empezó a mandar el sonido")
        XCTAssertTrue(waitForValue(hear, "Activado"), "El botón no se marcó como activado")

        app.buttons["screen.close"].tap()
        XCTAssertTrue(app.buttons["screen.open"].waitForExistence(timeout: 5))
        XCTAssertTrue(try waitForInput { $0.contains { $0.hasPrefix("screen stop") } }, "El Mac siguió compartiendo la pantalla")
        XCTAssertTrue(app.staticTexts["audio.route"].waitForExistence(timeout: 5), "No dice por dónde suena")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(try inputLog().contains("sound stop"), "Al salir de la pantalla se apagó el sonido")

        let off = app.buttons["audio.hearOff"]
        XCTAssertTrue(off.waitForExistence(timeout: 5), "El panel no deja apagar el sonido")
        off.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound stop") }, "El Mac siguió mandando el sonido")
        XCTAssertTrue(off.waitForNonExistence(timeout: 5))
    }

    /// Speaker and microphone at once: the app must stay responsive (it used to rebuild the
    /// audio in a loop and everything slowed down). test-all.sh grants the microphone permission.
    func testHearAndTalkStayResponsive() throws {
        try? FileManager.default.removeItem(at: try home.appendingPathComponent("input.log"))
        try launchPaired()
        let (hear, talk) = openScreenForAudio()
        hear.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound start") }, "El Mac no empezó a mandar el sonido")
        XCTAssertTrue(talk.waitForEnabled(timeout: 5))
        talk.tap()
        XCTAssertTrue(try waitForInput { $0.contains("microphone start") }, "El micrófono no llegó a encenderse")
        XCTAssertTrue(try waitForInput { $0.contains("microphone receiving") }, "Al Mac no le llega la voz")

        // A few seconds with both on: nothing turns off by itself or errors…
        Thread.sleep(forTimeInterval: 6)
        XCTAssertFalse(app.staticTexts["audio.problem"].exists, "El audio dio un problema: \(app.staticTexts["audio.problem"].label)")
        XCTAssertFalse(try inputLog().contains("microphone stop"), "El micrófono se apagó solo")
        XCTAssertEqual(talk.value as? String, "Activado")

        // …and the UI responds immediately.
        let start = Date()
        talk.tap()
        XCTAssertTrue(try waitForInput { $0.contains("microphone stop") }, "No respondió al apagar el micrófono")
        XCTAssertLessThan(Date().timeIntervalSince(start), 4, "La app va lenta con el audio encendido")
        XCTAssertEqual(try inputLog().filter { $0 == "microphone start" }.count, 1, "El micrófono se encendió más de una vez")

        // Microphone on again, then leave the screen view: sound and microphone keep going.
        XCTAssertTrue(talk.waitForEnabled(timeout: 5))
        talk.tap()
        XCTAssertTrue(try waitForInput { $0.filter { $0 == "microphone start" }.count == 2 }, "El micrófono no volvió a encenderse")
        app.buttons["screen.close"].tap()
        XCTAssertTrue(app.staticTexts["audio.route"].waitForExistence(timeout: 5), "El panel no enseña el audio encendido")
        Thread.sleep(forTimeInterval: 2)
        let log = try inputLog()
        XCTAssertFalse(log.contains("sound stop"), "Al salir de la pantalla se apagó el sonido")
        XCTAssertEqual(log.filter { $0 == "microphone stop" }.count, 1, "Al salir de la pantalla se apagó el micrófono")
        XCTAssertTrue(log.contains { $0.hasPrefix("screen stop") }, "Al cerrar la pantalla el Mac siguió compartiéndola")

        app.buttons["audio.talkOff"].tap()
        XCTAssertTrue(try waitForInput { $0.filter { $0 == "microphone stop" }.count == 2 }, "El panel no apagó el micrófono")
        let hearOff = app.buttons["audio.hearOff"]
        XCTAssertTrue(hearOff.waitForEnabled(timeout: 5))
        hearOff.tap()
        XCTAssertTrue(try waitForInput { $0.contains("sound stop") })
    }

    func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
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

    func testLanguageCanBeChanged() throws {
        try launchPaired()
        app.buttons["moreMenu"].tap()
        let language = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Idioma'")).firstMatch
        XCTAssertTrue(language.waitForExistence(timeout: 5), "El menú «…» no ofrece el idioma")
        language.tap()
        let english = app.buttons["English"]
        XCTAssertTrue(english.waitForExistence(timeout: 5))
        english.tap()

        // The whole app switches straight away.
        let phase = app.staticTexts["connection.phase"]
        XCTAssertTrue(phase.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "label == 'Connected'"), evaluatedWith: phase)
        waitForExpectations(timeout: 30)
        app.buttons["moreMenu"].tap()
        let forget = app.buttons["Forget This Mac"]
        XCTAssertTrue(forget.waitForExistence(timeout: 5), "La app no cambió a inglés")
        forget.tap()
        app.buttons["Forget"].tap()

        // Before pairing the language can also be changed, from the globe button.
        XCTAssertTrue(app.staticTexts["Connect Your Mac"].waitForExistence(timeout: 10))
        app.buttons["languageMenu"].tap()
        let spanish = app.buttons["Español"]
        XCTAssertTrue(spanish.waitForExistence(timeout: 5))
        spanish.tap()
        XCTAssertTrue(app.staticTexts["Conecta tu Mac"].waitForExistence(timeout: 5))
    }

    /// Leaving the app from the screen view keeps the video for Picture in Picture (iOS may float
    /// it); coming back shows the screen view again.
    func testComingBackReturnsToTheScreen() throws {
        try? FileManager.default.removeItem(at: try home.appendingPathComponent("input.log"))
        try launchPaired()
        app.buttons["screen.open"].tap()
        XCTAssertTrue(try waitForInput { $0.contains("screen start 1") }, "No empezó la pantalla")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        XCTAssertTrue(app.buttons["screen.close"].waitForExistence(timeout: 20), "Al volver no se ve la pantalla:\n\(app.debugDescription)")
        let video = app.descendants(matching: .any)["screen.video"]
        XCTAssertTrue(video.waitForExistence(timeout: 15))
        XCTAssertTrue(waitForValue(video, "ready", timeout: 30), "Al volver no llegó la imagen del Mac")
        app.buttons["screen.close"].tap()
        XCTAssertTrue(app.buttons["screen.open"].waitForExistence(timeout: 5))
    }

    func testSurvivesGoingToBackground() throws {
        try launchPaired()
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        // On return it locks and unlocks (no Face ID in the simulator) and reconnects.
        waitConnected()
    }

    func scrollTo(_ element: XCUIElement) {
        var attempts = 0
        while !element.isHittable, attempts < 6 {
            app.swipeUp()
            attempts += 1
        }
    }
}
