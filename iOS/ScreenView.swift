import SwiftUI
import AVFoundation

/// The Mac's screen. Tap to click there, hold then drag to select or move things,
/// one finger to scroll the Mac, pinch to zoom in (then one finger pans the picture).
struct ScreenView: UIViewRepresentable {
    let sink: VideoSink
    var cursor: CursorOverlay? = nil
    let videoSize: CGSize
    /// Zoom so the picture fills the view (crops the sides; one finger pans) instead of fitting inside it.
    var fill = false
    var naturalScrolling = true
    var send: (InputEvent) -> Void
    var modifiers: () -> Modifiers

    func makeUIView(context: Context) -> ScreenScrollView {
        let view = ScreenScrollView(sink: sink, cursor: cursor)
        return view
    }

    func updateUIView(_ view: ScreenScrollView, context: Context) {
        view.send = send
        view.modifiers = modifiers
        view.videoSize = videoSize
        view.fill = fill
        view.naturalScrolling = naturalScrolling
    }
}

final class VideoHostView: UIView {
    private let videoLayer: CALayer
    private let cursor: CursorOverlay?
    init(videoLayer: CALayer, cursor: CursorOverlay? = nil) {
        self.videoLayer = videoLayer
        self.cursor = cursor
        super.init(frame: .zero)
        layer.addSublayer(videoLayer)
        if let cursor { layer.addSublayer(cursor.layer) }
        backgroundColor = .black
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        if let cursor, cursor.layer.superlayer === layer { cursor.layout(in: bounds) }
        CATransaction.commit()
    }
}

/// Lets our one-finger scroll run alongside the scroll view's own pan.
private final class SimultaneousWithScrollPan: NSObject, UIGestureRecognizerDelegate {
    weak var scrollPan: UIGestureRecognizer?
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === scrollPan
    }
}

final class ScreenScrollView: UIScrollView, UIScrollViewDelegate {
    var send: ((InputEvent) -> Void)?
    var modifiers: (() -> Modifiers)?
    var videoSize: CGSize = .zero {
        didSet { if oldValue != videoSize { resetLayout() } }
    }
    var fill = false {
        didSet { if oldValue != fill { resetLayout() } }
    }
    var naturalScrolling = true

    private let videoView: VideoHostView
    private var lastBoundsSize: CGSize = .zero
    private var scrollPan: UIPanGestureRecognizer!
    private var holdDrag: UILongPressGestureRecognizer!
    private var lastTap: (time: TimeInterval, point: CGPoint, count: Int) = (0, .zero, 0)
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private let simultaneous = SimultaneousWithScrollPan()

    init(sink: VideoSink, cursor: CursorOverlay? = nil) {
        videoView = VideoHostView(videoLayer: sink.layer, cursor: cursor)
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .black
        minimumZoomScale = 1
        maximumZoomScale = 6
        bouncesZoom = true
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(videoView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        holdDrag = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        holdDrag.minimumPressDuration = 0.3
        addGestureRecognizer(holdDrag)

        scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scrollPan.maximumNumberOfTouches = 1
        simultaneous.scrollPan = panGestureRecognizer
        scrollPan.delegate = simultaneous
        addGestureRecognizer(scrollPan)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            resetLayout()
        }
    }

    /// Fit the picture to the view and drop any zoom.
    func resetLayout() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        zoomScale = 1
        let aspect = videoSize == .zero ? bounds.size : videoSize
        let fit = AVMakeRect(aspectRatio: aspect, insideRect: CGRect(origin: .zero, size: bounds.size))
        videoView.frame = CGRect(origin: .zero, size: fit.size)
        contentSize = fit.size
        centerContent()
        guard fill, fit.width > 0, fit.height > 0 else { return }
        let scale = min(max(bounds.width / fit.width, bounds.height / fit.height), maximumZoomScale)
        guard scale > 1.01 else { return }
        zoomScale = scale
        centerContent()
        contentOffset = CGPoint(x: max(0, (contentSize.width - bounds.width) / 2) - contentInset.left,
                                y: max(0, (contentSize.height - bounds.height) / 2) - contentInset.top)
    }

    private func centerContent() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    private func normalized(_ g: UIGestureRecognizer) -> CGPoint {
        let p = g.location(in: videoView)
        let size = videoView.bounds.size
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: min(max(p.x / size.width, 0), 1), y: min(max(p.y / size.height, 0), 1))
    }

    // MARK: Gestures

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let p = normalized(g)
        let now = Date.timeIntervalSinceReferenceDate
        let near = hypot(p.x - lastTap.point.x, p.y - lastTap.point.y) < 0.03
        let count = (now - lastTap.time < 0.4 && near) ? min(lastTap.count + 1, 3) : 1
        lastTap = (now, p, count)
        send?(.pointerAbsolute(x: p.x, y: p.y))
        send?(.click(button: .left, count: count, modifiers: modifiers?() ?? []))
        haptic.impactOccurred(intensity: 0.5)
    }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        let p = normalized(g)
        switch g.state {
        case .began:
            haptic.impactOccurred()
            send?(.pointerAbsolute(x: p.x, y: p.y))
            send?(.mouseDown(button: .left))
        case .changed:
            send?(.pointerAbsolute(x: p.x, y: p.y))
        case .ended, .cancelled, .failed:
            send?(.mouseUp(button: .left))
        default: break
        }
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let sign: Double = naturalScrolling ? 1 : -1
        send?(.scroll(dx: t.x * 2 * sign, dy: t.y * 2 * sign))
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === scrollPan {
            // Zoomed in: one finger pans the picture instead of scrolling the Mac.
            return zoomScale <= 1.01 && !(holdDrag.state == .began || holdDrag.state == .changed)
        }
        return super.gestureRecognizerShouldBegin(g)
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { videoView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }
}
