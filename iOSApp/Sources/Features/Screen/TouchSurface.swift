import PhoneCore
import SwiftUI
import UIKit

/// Captures gestures with UIKit (more precise than SwiftUI's and they combine better).
struct TouchSurface: UIViewRepresentable {
    struct Handler {
        var tap: (CGPoint) -> Void
        var doubleTap: (CGPoint) -> Void
        var longPress: (CGPoint) -> Void
        /// When zoomed, one finger pans the view instead of dragging on the Mac.
        var isZoomed: () -> Bool
        var pan: (CGSize) -> Void
        var drag: (DragPhase, CGPoint) -> Void
        var scroll: (CGSize, CGPoint) -> Void
        /// Zoom factor, anchor point and view offset.
        var zoom: (Double, CGPoint, CGSize) -> Void
    }

    let handler: Handler

    func makeCoordinator() -> Coordinator { Coordinator(handler: handler) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator

        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.require(toFail: doubleTap)
        let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.longPressed(_:)))
        longPress.minimumPressDuration = 0.5
        let drag = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.dragged(_:)))
        drag.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.scrolled(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched(_:)))

        for recognizer in [doubleTap, tap, longPress, drag, scroll, pinch] as [UIGestureRecognizer] {
            recognizer.delegate = coordinator
            view.addGestureRecognizer(recognizer)
        }
        coordinator.pinch = pinch
        coordinator.scroll = scroll
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.handler = handler
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var handler: Handler
        weak var pinch: UIPinchGestureRecognizer?
        weak var scroll: UIPanGestureRecognizer?
        /// A two-finger gesture is either zoom or scroll, never both: it's decided at the start
        /// (whichever happens first, pinching or moving) and kept until the fingers lift.
        private enum TwoFingers { case undecided, scroll, zoom }
        private var twoFingers = TwoFingers.undecided
        private var totalScale = 1.0
        private var lastPinchLocation: CGPoint?
        private var lastScroll = CGPoint.zero
        /// Movement before deciding (sent all at once if it turns out to be a scroll).
        private var undecidedScroll = CGSize.zero
        /// Pinching more than ~10 % is zoom; moving 16 pt without pinching is a scroll.
        private let zoomThreshold = 0.10
        private let scrollThreshold: CGFloat = 16
        /// This one-finger drag pans the view (when zoomed) instead of moving the mouse.
        private var panningView = false
        private var lastPan = CGPoint.zero
        private var momentum: CADisplayLink?
        private var velocity = CGPoint.zero
        private var lastFrame: CFTimeInterval = 0
        /// Long press: if the finger moves, it's a drag; if not, a right-click.
        private var pressStart = CGPoint.zero
        private var pressDragging = false
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        init(handler: Handler) { self.handler = handler }

        @objc func tapped(_ r: UITapGestureRecognizer) { handler.tap(r.location(in: r.view)) }
        @objc func doubleTapped(_ r: UITapGestureRecognizer) { handler.doubleTap(r.location(in: r.view)) }

        @objc func longPressed(_ r: UILongPressGestureRecognizer) {
            let point = r.location(in: r.view)
            switch r.state {
            case .began:
                pressStart = point
                pressDragging = false
                haptic.impactOccurred()
            case .changed:
                if !pressDragging, hypot(point.x - pressStart.x, point.y - pressStart.y) > 8 {
                    pressDragging = true
                    handler.drag(.began, pressStart)
                }
                if pressDragging { handler.drag(.changed, point) }
            case .ended:
                if pressDragging { handler.drag(.ended, point) } else { handler.longPress(point) }
                pressDragging = false
            case .cancelled, .failed:
                if pressDragging { handler.drag(.ended, point) }
                pressDragging = false
            default: break
            }
        }

        @objc func dragged(_ r: UIPanGestureRecognizer) {
            let point = r.location(in: r.view)
            switch r.state {
            case .began:
                stopMomentum()
                panningView = handler.isZoomed()
                lastPan = r.translation(in: r.view)
                if !panningView { handler.drag(.began, point) }
            case .changed:
                if panningView {
                    let translation = r.translation(in: r.view)
                    handler.pan(CGSize(width: translation.x - lastPan.x, height: translation.y - lastPan.y))
                    lastPan = translation
                } else {
                    handler.drag(.changed, point)
                }
            case .ended, .cancelled, .failed:
                if panningView {
                    startMomentum(r.velocity(in: r.view))
                } else {
                    handler.drag(.ended, point)
                }
                panningView = false
            default: break
            }
        }

        /// On release, the view keeps gliding and slows down gradually, like a map.
        private func startMomentum(_ initial: CGPoint) {
            guard hypot(initial.x, initial.y) > 150 else { return }
            velocity = initial
            lastFrame = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(momentumStep(_:)))
            link.add(to: .main, forMode: .common)
            momentum = link
        }

        @objc private func momentumStep(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            let dt = min(now - lastFrame, 1.0 / 30)
            lastFrame = now
            handler.pan(CGSize(width: velocity.x * dt, height: velocity.y * dt))
            let decay = pow(0.04, dt) // loses 96 % of the velocity per second
            velocity = CGPoint(x: velocity.x * decay, y: velocity.y * decay)
            if hypot(velocity.x, velocity.y) < 20 { stopMomentum() }
        }

        private func stopMomentum() {
            momentum?.invalidate()
            momentum = nil
        }

        /// Two fingers moving together: mouse scroll wheel.
        @objc func scrolled(_ r: UIPanGestureRecognizer) {
            let translation = r.translation(in: r.view)
            switch r.state {
            case .began:
                stopMomentum()
                lastScroll = translation
            case .changed:
                let delta = CGSize(width: translation.x - lastScroll.x, height: translation.y - lastScroll.y)
                lastScroll = translation
                switch twoFingers {
                case .zoom:
                    break
                case .scroll:
                    sendScroll(delta, at: r.location(in: r.view))
                case .undecided:
                    undecidedScroll.width += delta.width
                    undecidedScroll.height += delta.height
                    if hypot(undecidedScroll.width, undecidedScroll.height) > scrollThreshold,
                       abs(log(totalScale)) < zoomThreshold / 2 {
                        twoFingers = .scroll
                        sendScroll(undecidedScroll, at: r.location(in: r.view))
                    }
                }
            default:
                lastScroll = .zero
                twoFingersEnded()
            }
        }

        /// You almost always want to scroll vertically or horizontally: if one axis dominates, only that one.
        private func sendScroll(_ delta: CGSize, at point: CGPoint) {
            var delta = delta
            if abs(delta.height) > abs(delta.width) * 2 {
                delta.width = 0
            } else if abs(delta.width) > abs(delta.height) * 2 {
                delta.height = 0
            }
            guard delta != .zero else { return }
            handler.scroll(delta, point)
        }

        @objc func pinched(_ r: UIPinchGestureRecognizer) {
            let location = r.location(in: r.view)
            switch r.state {
            case .began:
                stopMomentum()
                lastPinchLocation = location
            case .changed:
                totalScale *= r.scale
                if twoFingers == .undecided, abs(log(totalScale)) > zoomThreshold {
                    twoFingers = .zoom
                    // Whatever was pinched before deciding counts too.
                    handler.zoom(totalScale, location, .zero)
                } else if twoFingers == .zoom {
                    let pan = lastPinchLocation.map { CGSize(width: location.x - $0.x, height: location.y - $0.y) } ?? .zero
                    handler.zoom(r.scale, location, pan)
                }
                lastPinchLocation = location
                r.scale = 1
            default:
                lastPinchLocation = nil
                twoFingersEnded()
            }
        }

        /// Once neither gesture is still in progress, the next one decides again.
        private func twoFingersEnded() {
            let active: Set<UIGestureRecognizer.State> = [.began, .changed]
            guard !active.contains(pinch?.state ?? .possible), !active.contains(scroll?.state ?? .possible) else { return }
            twoFingers = .undecided
            totalScale = 1
            undecidedScroll = .zero
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Pinch and two-finger scroll go together; the rest, one at a time.
            (g === pinch && other === scroll) || (g === scroll && other === pinch)
        }
    }
}
