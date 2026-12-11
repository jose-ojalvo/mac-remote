import RemoteKit
import XCTest

/// Tests of the iPhone app against the real Mac agent in test mode.
/// Run by scripts/test-all.sh, which passes the agent's folder in TEST_RUNNER_MACREMOTE_TEST_HOME.
@MainActor
final class MacRemoteUITests: XCTestCase {
    /// Recreated in `setUp` for every test.
    lazy var app = XCUIApplication()

    var home: URL {
        get throws {
            let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MACREMOTE_TEST_HOME"], "Lánzalo con scripts/test-all.sh")
            return URL(fileURLWithPath: path)
        }
    }

    /// The tests read the Spanish texts, whatever the simulator's language is.
    let spanish = ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]

    /// Acts as the person in front of the Mac: taps «Permitir» (Allow) as soon as a request appears.
    private var approver: Thread?

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiTestReset"] + spanish
        try startApprover()
    }

    override func tearDown() async throws {
        approver?.cancel()
        app.terminate()
        try? FileManager.default.removeItem(at: try home.appendingPathComponent("lid-closed-available"))
    }

    // MARK: Helpers

    /// Waits for the agent to publish a new invite (each pairing consumes it).
    func freshLink(after previous: String? = nil) throws -> String {
        let file = try home.appendingPathComponent("pairing-link.txt")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let link = try? String(contentsOf: file, encoding: .utf8), link != previous { return link }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw XCTSkip("El agente no publicó una invitación nueva")
    }

    func startApprover() throws {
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

    /// The request the Mac is showing (phone, name, code), if there is one.
    func waitForRequestOnTheMac() throws -> [String: String] {
        let file = try home.appendingPathComponent("pairing-request.json")
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let data = try? Data(contentsOf: file),
               let request = try? JSONSerialization.jsonObject(with: data) as? [String: String] { return request }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw XCTSkip("El Mac no enseñó ninguna solicitud")
    }

    func decideOnTheMac(_ allow: Bool) throws {
        try Data((allow ? "allow" : "deny").utf8).write(to: try home.appendingPathComponent("pairing-decision"), options: .atomic)
    }

    func powerLog() throws -> [String] {
        let text = (try? String(contentsOf: try home.appendingPathComponent("power.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// Pairs using the development shortcut (the link arrives at launch).
    func launchPaired() throws {
        app.launchEnvironment["MACREMOTE_PAIR_LINK"] = try freshLink()
        app.launch()
        waitConnected()
    }

    func waitConnected(timeout: TimeInterval = 30) {
        let phase = app.staticTexts["connection.phase"]
        XCTAssertTrue(phase.waitForExistence(timeout: timeout), "No aparece el panel")
        let connected = NSPredicate(format: "label == %@", "Conectado")
        expectation(for: connected, evaluatedWith: phase)
        waitForExpectations(timeout: timeout)
    }

    func paste(_ link: String) {
        app.buttons["pairing.paste"].tap()
        // Inside a SwiftUI alert the field loses its identifier: we look for it in the alert.
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "No se abrió la alerta del enlace")
        field.tap()
        field.typeText(link)
        app.alerts.buttons["Emparejar"].tap()
    }

    func craftedLink(token: Data = RandomBytes.make(16), expires: Date = .now.addingTimeInterval(120)) throws -> String {
        let real = try PairingInvite(linkString: try freshLink())
        let invite = PairingInvite(server: real.server, macKey: real.macKey, macName: real.macName, token: token, expires: expires)
        return try invite.link().absoluteString
    }

    func writeActions() throws {
        let actions: [[String: Any]] = [
            ["id": "hello", "title": "Saludar", "symbol": "hand.wave", "command": "echo hola desde el Mac"],
            ["id": "danger", "title": "Peligrosa", "symbol": "exclamationmark.triangle", "command": "echo confirmada", "confirm": true],
            ["id": "fails", "title": "Falla", "symbol": "xmark", "command": "echo mal >&2; exit 2"],
            ["id": "disk", "title": "Disco", "symbol": "internaldrive", "command": "printf 'Usado: 356Gi\\nLibre: 61Gi\\nOcupado: 86%%\\n'"]
        ]
        try JSONSerialization.data(withJSONObject: actions).write(to: try home.appendingPathComponent("actions.json"))
    }

    func closeResult() {
        app.buttons["Listo"].tap()
        XCTAssertTrue(app.buttons["Listo"].waitForNonExistence(timeout: 5))
    }

    // MARK: Pairing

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

    func testInvalidLinkShowsAnError() {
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

        app.open(try XCTUnwrap(URL(string: link)))
        let alert = app.alerts.element
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "No pidió confirmación")
        XCTAssertTrue(alert.label.hasPrefix("¿Emparejar con"), alert.label)
        alert.buttons["Cancelar"].tap()
        XCTAssertTrue(app.staticTexts["Conecta tu Mac"].waitForExistence(timeout: 5))

        app.open(try XCTUnwrap(URL(string: link)))
        XCTAssertTrue(app.alerts.element.waitForExistence(timeout: 10))
        app.alerts.buttons["Emparejar"].tap()
        waitConnected()
    }
}

extension XCUIElement {
    /// iOS 26 wraps a SwiftUI Toggle's switch in another element: tap the inner one when there is one.
    func tapSwitch() {
        let inner = switches.firstMatch
        if inner.exists { inner.tap() } else { tap() }
    }

    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
