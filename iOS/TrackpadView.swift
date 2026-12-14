import SwiftUI

/// Multi-finger gestures, mapped to shortcuts for the host's OS by AppModel.
enum TrackpadGesture {
    case swipeLeft, swipeRight, swipeUp, swipeDown
}

/// Trackpad behaviour shared by every trackpad in the app (set from AppModel).
struct TrackpadOptions {
    var naturalScrolling = true
    var onGesture: ((TrackpadGesture) -> Void)? = nil
}

private struct TrackpadOptionsKey: EnvironmentKey {
    static let defaultValue = TrackpadOptions()
}

extension EnvironmentValues {
    var trackpadOptions: TrackpadOptions {
        get { self[TrackpadOptionsKey.self] }
        set { self[TrackpadOptionsKey.self] = newValue }
    }
}

/// A Mac-style trackpad.
/// One finger: move. Tap: click (tap again quickly for double/triple click). Two-finger tap: right click.
/// Three-finger tap: middle click. Two fingers: scroll, with momentum. Pinch: zoom.
/// Three-finger swipe: switch desktops / app overview. Touch and hold, then move: drag.
struct TrackpadView: UIViewRepresentable {
    var sensitivity: Double
    var transparent = false
    var send: (InputEvent) -> Void
    var modifiers: () -> Modifiers
    @Environment(\.trackpadOptions) private var options

    func makeUIView(context: Context) -> TrackpadSurface { TrackpadSurface() }

    func updateUIView(_ view: TrackpadSurface, context: Context) {
        view.sensitivity = sensitivity
        view.send = send
        view.modifiers = modifiers
        view.naturalScrolling = options.naturalScrolling
        view.onGesture = options.onGesture
        view.backgroundColor = .clear   // styled in SwiftUI (see TrackpadPad)
    }
}

final class TrackpadSurface: UIView {
    var send: ((InputEvent) -> Void)?
    var modifiers: (() -> Modifiers)?
    var sensitivity: Double = 1.0
    var naturalScrolling = true
    var onGesture: ((TrackpadGesture) -> Void)?

    private var move: UIPanGestureRecognizer!
    private var pinch: UIPinchGestureRecognizer!
    private var pinchSteps = 0
    private var momentum = CGPoint.zero
    private var momentumLink: CADisplayLink?
    private var scroll: UIPanGestureRecognizer!
    private var hold: UILongPressGestureRecognizer!
    private var lastHoldPoint = CGPoint.zero
    private var lastTap: (time: TimeInterval, count: Int) = (0, 0)
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true

        move = UIPanGestureRecognizer(target: self, action: #selector(handleMove(_:)))
        move.maximumNumberOfTouches = 1
        addGestureRecognizer(move)

        scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        addGestureRecognizer(scroll)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        let rightTap = UITapGestureRecognizer(target: self, action: #selector(handleRightTap))
        rightTap.numberOfTouchesRequired = 2
        addGestureRecognizer(rightTap)

        let middleTap = UITapGestureRecognizer(target: self, action: #selector(handleMiddleTap))
        middleTap.numberOfTouchesRequired = 3
        addGestureRecognizer(middleTap)

        let swipe = UIPanGestureRecognizer(target: self, action: #selector(handleThreeFingerSwipe(_:)))
        swipe.minimumNumberOfTouches = 3
        swipe.maximumNumberOfTouches = 3
        addGestureRecognizer(swipe)

        pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)

        hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 8
        addGestureRecognizer(hold)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Slow finger = fine control, fast flick = cross the screen. Like macOS pointer acceleration.
    private func gain(for velocity: CGPoint) -> Double {
        let speed = hypot(velocity.x, velocity.y)
        return 1.6 * sensitivity * (1 + min(speed / 1100, 1.6))
    }

    @objc private func handleMove(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let k = gain(for: g.velocity(in: self))
        send?(.pointerMove(dx: t.x * k, dy: t.y * k))
    }

    // MARK: Scrolling, with momentum like a Mac trackpad

    private static let scrollGain = 2.2
    private var scrollSign: Double { naturalScrolling ? 1 : -1 }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        if pinch.state == .began || pinch.state == .changed { return }
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        switch g.state {
        case .began:
            stopMomentum()
            fallthrough
        case .changed:
            send?(.scroll(dx: t.x * Self.scrollGain * scrollSign, dy: t.y * Self.scrollGain * scrollSign))
        case .ended:
            startMomentum(g.velocity(in: self))
        default:
            break
        }
    }

    private func startMomentum(_ velocity: CGPoint) {
        guard hypot(velocity.x, velocity.y) > 250 else { return }
        momentum = velocity
        let link = CADisplayLink(target: self, selector: #selector(momentumTick(_:)))
        link.add(to: .main, forMode: .common)
        momentumLink = link
    }

    @objc private func momentumTick(_ link: CADisplayLink) {
        let dt = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        let k = Self.scrollGain * scrollSign * dt
        send?(.scroll(dx: momentum.x * k, dy: momentum.y * k))
        let decay = pow(0.05, dt)          // ~95% of the speed gone after one second
        momentum = CGPoint(x: momentum.x * decay, y: momentum.y * decay)
        if hypot(momentum.x, momentum.y) < 40 { stopMomentum() }
    }

    private func stopMomentum() {
        momentumLink?.invalidate()
        momentumLink = nil
        momentum = .zero
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        stopMomentum()   // a new touch catches the scroll, like a real trackpad
        super.touchesBegan(touches, with: event)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { stopMomentum() }
        super.willMove(toWindow: newWindow)
    }

    // MARK: Pinch and three-finger gestures

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchSteps = 0
            stopMomentum()
        case .changed:
            // One zoom step per 18% of pinch, so a long pinch zooms several steps.
            let target = Int((log(g.scale) / log(1.18)).rounded(.towardZero))
            while pinchSteps < target { pinchSteps += 1; send?(.zoom(delta: 1)); haptic.impactOccurred(intensity: 0.4) }
            while pinchSteps > target { pinchSteps -= 1; send?(.zoom(delta: -1)); haptic.impactOccurred(intensity: 0.4) }
        default:
            break
        }
    }

    @objc private func handleThreeFingerSwipe(_ g: UIPanGestureRecognizer) {
        guard g.state == .ended else { return }
        let t = g.translation(in: self)
        guard max(abs(t.x), abs(t.y)) > 40 else { return }
        let gesture: TrackpadGesture = abs(t.x) > abs(t.y)
            ? (t.x < 0 ? .swipeLeft : .swipeRight)
            : (t.y < 0 ? .swipeUp : .swipeDown)
        haptic.impactOccurred(intensity: 0.8)
        onGesture?(gesture)
    }

    @objc private func handleMiddleTap() {
        send?(.click(button: .middle, count: 1, modifiers: modifiers?() ?? []))
        haptic.impactOccurred(intensity: 0.6)
    }

    @objc private func handleTap() {
        let now = Date.timeIntervalSinceReferenceDate
        let count = now - lastTap.time < 0.4 ? min(lastTap.count + 1, 3) : 1
        lastTap = (now, count)
        send?(.click(button: .left, count: count, modifiers: modifiers?() ?? []))
        haptic.impactOccurred(intensity: 0.5)
    }

    @objc private func handleRightTap() {
        send?(.click(button: .right, count: 1, modifiers: modifiers?() ?? []))
        haptic.impactOccurred(intensity: 0.7)
    }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            lastHoldPoint = p
            haptic.impactOccurred()
            send?(.mouseDown(button: .left))
        case .changed:
            let k = 1.6 * sensitivity
            send?(.pointerMove(dx: (p.x - lastHoldPoint.x) * k, dy: (p.y - lastHoldPoint.y) * k))
            lastHoldPoint = p
        case .ended, .cancelled, .failed:
            send?(.mouseUp(button: .left))
        default: break
        }
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === move { return !(hold.state == .began || hold.state == .changed) }
        return true
    }
}
