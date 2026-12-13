import SwiftUI

/// A Mac-style trackpad.
/// One finger: move. Tap: click (tap again quickly for double/triple click). Two-finger tap: right click.
/// Two fingers: scroll. Touch and hold, then move: drag.
struct TrackpadView: UIViewRepresentable {
    var sensitivity: Double
    var transparent = false
    var send: (InputEvent) -> Void
    var modifiers: () -> Modifiers

    func makeUIView(context: Context) -> TrackpadSurface { TrackpadSurface() }

    func updateUIView(_ view: TrackpadSurface, context: Context) {
        view.sensitivity = sensitivity
        view.send = send
        view.modifiers = modifiers
        view.backgroundColor = transparent ? .clear : UIColor.secondarySystemBackground
    }
}

final class TrackpadSurface: UIView {
    var send: ((InputEvent) -> Void)?
    var modifiers: (() -> Modifiers)?
    var sensitivity: Double = 1.0

    private var move: UIPanGestureRecognizer!
    private var scroll: UIPanGestureRecognizer!
    private var hold: UILongPressGestureRecognizer!
    private var lastHoldPoint = CGPoint.zero
    private var lastTap: (time: TimeInterval, count: Int) = (0, 0)
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous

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

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        send?(.scroll(dx: t.x * 2.2, dy: t.y * 2.2))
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
