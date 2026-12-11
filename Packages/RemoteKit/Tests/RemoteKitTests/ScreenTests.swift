import Foundation
@testable import RemoteKit
import Testing

@Suite struct ScreenViewportTests {
    /// Portrait iPhone (390×844) with a 16:10 Mac: bars above and below.
    @Test func fitsWithLetterboxAndMapsCorners() {
        let viewport = ScreenViewport(viewWidth: 390, viewHeight: 844, aspectRatio: 1.6)
        let rect = viewport.contentRect
        #expect(rect.width == 390)
        #expect(abs(rect.height - 243.75) < 0.001)
        #expect(abs(rect.y - (844 - 243.75) / 2) < 0.001)
        let topLeft = viewport.normalized(x: 0, y: rect.y)
        #expect(topLeft.x == 0 && topLeft.y == 0)
        let center = viewport.normalized(x: 195, y: 422)
        #expect(abs(center.x - 0.5) < 0.001 && abs(center.y - 0.5) < 0.001)
    }

    @Test func pillarboxInLandscape() {
        let viewport = ScreenViewport(viewWidth: 2000, viewHeight: 800, aspectRatio: 1.6)
        #expect(viewport.contentRect.width == 1280)
        #expect(viewport.contentRect.x == 360)
    }

    @Test func touchesOutsideTheScreenStickToTheEdge() {
        let viewport = ScreenViewport(viewWidth: 390, viewHeight: 844, aspectRatio: 1.6)
        let above = viewport.normalized(x: -50, y: 0)
        #expect(above.x == 0 && above.y == 0)
        let below = viewport.normalized(x: 999, y: 999)
        #expect(below.x == 1 && below.y == 1)
    }

    @Test func zoomKeepsTheAnchorUnderTheFinger() {
        var viewport = ScreenViewport(viewWidth: 1000, viewHeight: 625, aspectRatio: 1.6)
        let before = viewport.normalized(x: 800, y: 500)
        viewport.zoom(by: 2, anchorX: 800, anchorY: 500)
        let after = viewport.normalized(x: 800, y: 500)
        #expect(viewport.zoom == 2)
        #expect(abs(before.x - after.x) < 0.001 && abs(before.y - after.y) < 0.001)
    }

    @Test func zoomAndPanStayWithinBounds() {
        var viewport = ScreenViewport(viewWidth: 1000, viewHeight: 625, aspectRatio: 1.6)
        viewport.zoom(by: 100, anchorX: 500, anchorY: 300)
        #expect(viewport.zoom == ScreenViewport.maxZoom)
        viewport.pan(dx: 100_000, dy: -100_000)
        let rect = viewport.contentRect
        #expect(rect.x == 0)                       // the left edge doesn't come loose
        #expect(abs(rect.y + rect.height - 625) < 0.001) // nor does the bottom one
        viewport.zoom(by: 0.0001, anchorX: 0, anchorY: 0)
        #expect(viewport.zoom == 1)
        #expect(viewport.offsetX == 0 && viewport.offsetY == 0)
    }

    /// Portrait iPhone (393x852) with a landscape Mac: the image fills a strip.
    /// Zooming in near a corner must not move what's under the fingers.
    @Test(arguments: [(20.0, 310.0), (380.0, 540.0), (196.0, 320.0), (10.0, 540.0)])
    func zoomingNearAnEdgeDoesNotDrift(anchor: (Double, Double)) {
        var viewport = ScreenViewport(viewWidth: 393, viewHeight: 852, aspectRatio: 1.6)
        let before = viewport.normalized(x: anchor.0, y: anchor.1)
        for _ in 0..<10 { viewport.zoom(by: 1.1, anchorX: anchor.0, anchorY: anchor.1) }
        let after = viewport.normalized(x: anchor.0, y: anchor.1)
        #expect(viewport.zoom > 2.5)
        #expect(abs(before.x - after.x) < 0.01 && abs(before.y - after.y) < 0.01, "\(before) → \(after)")
    }

    @Test func withZoomYouCanReachEveryCorner() {
        var viewport = ScreenViewport(viewWidth: 393, viewHeight: 852, aspectRatio: 1.6)
        viewport.zoom(by: 4, anchorX: 196, anchorY: 426)
        viewport.pan(dx: 10_000, dy: 10_000)
        #expect(viewport.normalized(x: 0, y: 0).x == 0)
        viewport.pan(dx: -20_000, dy: -20_000)
        #expect(viewport.normalized(x: 393, y: 852) == (1, 1) || viewport.normalized(x: 393, y: 400).x == 1)
        viewport.resetZoom()
        #expect(!viewport.isZoomed && viewport.offsetX == 0)
    }

    @Test func garbageDoesNotBreakIt() {
        var viewport = ScreenViewport(viewWidth: 0, viewHeight: 0, aspectRatio: 0)
        #expect(viewport.normalized(x: 10, y: 10) == (0.5, 0.5))
        viewport.zoom(by: .nan, anchorX: 0, anchorY: 0)
        viewport.pan(dx: .infinity, dy: .nan)
        #expect(viewport.zoom == 1)
        #expect(viewport.offsetX == 0 && viewport.offsetY == 0)
    }
}

@Suite struct InputEventTests {
    @Test(arguments: [
        InputEvent.move(x: 0.1, y: 0.2),
        .down(.left, x: 0.5, y: 0.5),
        .up(.right, x: 1, y: 0),
        .click(.left, x: 0.3, y: 0.4, count: 2),
        .scroll(dx: -3, dy: 12.5, x: 0.5, y: 0.5),
        .text("Hola, ñandú 👋"),
        .key(.returnKey, modifiers: []),
        .key(.character("c"), modifiers: [.command, .shift]),
    ])
    func travelsIntact(event: InputEvent) throws {
        let data = try ControlFrame.input(event).encoded()
        #expect(try ControlFrame(data: data) == .input(event))
    }

    @Test func theMacClampsWhateverThePhoneSends() {
        #expect(InputEvent.move(x: -4, y: 9).sanitized == .move(x: 0, y: 1))
        #expect(InputEvent.move(x: .nan, y: .infinity).sanitized == .move(x: 0, y: 0))
        #expect(InputEvent.click(.left, x: 0.5, y: 0.5, count: 50).sanitized == .click(.left, x: 0.5, y: 0.5, count: 3))
        #expect(InputEvent.click(.left, x: 0.5, y: 0.5, count: -1).sanitized == .click(.left, x: 0.5, y: 0.5, count: 1))
        #expect(InputEvent.scroll(dx: 1e9, dy: -1e9, x: 2, y: -2).sanitized == .scroll(dx: 5_000, dy: -5_000, x: 1, y: 0))
        let long = String(repeating: "a", count: 10_000)
        #expect(InputEvent.text(long).sanitized == .text(String(repeating: "a", count: InputEvent.maxTextLength)))
    }

    @Test func keysMapToMacKeyCodes() {
        #expect(Key.returnKey.macKeyCode == 36)
        #expect(Key.escape.macKeyCode == 53)
        #expect(Key.left.macKeyCode == 123)
        #expect(Key.character("c").macKeyCode == 8)
        #expect(Key.character("C").macKeyCode == 8)
        #expect(Key.character("0").macKeyCode == 29)
        #expect(Key.character("ñ").macKeyCode == nil)
        #expect(Key.character("ab").macKeyCode == nil)
    }

    @Test func screenRequestsAndEventsRoundTrip() throws {
        let frames: [ControlFrame] = [
            .request(id: 1, .startScreen(displayID: 2)),
            .request(id: 2, .stopScreen),
            .response(id: 1, .screen(ScreenInfo(width: 1920, height: 1240, canControl: true))),
            .event(.screenStopped(reason: "Cortado desde el Mac")),
        ]
        for frame in frames {
            #expect(try ControlFrame(data: frame.encoded()) == frame)
        }
        #expect(ScreenInfo(width: 1600, height: 1000, canControl: false).aspectRatio == 1.6)
        #expect(ScreenInfo(width: 0, height: 0, canControl: false).aspectRatio == 1.6)
    }
}
