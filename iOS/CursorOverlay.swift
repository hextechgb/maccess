import UIKit

/// Draws the computer's pointer on the phone, over the video, so it moves the moment a finger does
/// instead of a round trip later. The host leaves the pointer out of the video and streams its
/// position (~60 Hz) and image (when it changes). Main thread only.
final class CursorOverlay {
    /// Goes inside the video view, so it zooms and pans with the picture.
    let layer = CALayer()

    private var position = CGPoint(x: 0.5, y: 0.5)   // 0…1 across the shared display
    private var hostVisible = false
    private var screen = CGSize.zero                 // host display in the units pointerMove uses
    private var shape: CursorShape?
    private var image: CGImage?
    private var predictedAt: TimeInterval = 0
    private var bounds = CGRect.zero

    /// The pointer moved (0…1 across the display), host-reported or predicted. For follow-the-pointer zoom.
    var onMove: ((CGPoint) -> Void)?

    /// A predicted position wins over host reports for this long, so the pointer doesn't jump back.
    private let predictionHold: TimeInterval = 0.25
    /// Keep the pointer readable when a big screen is shrunk onto a phone.
    private let minimumScale: CGFloat = 0.55

    init() {
        layer.isHidden = true
        layer.contentsGravity = .resizeAspect
        layer.magnificationFilter = .linear
        layer.zPosition = 10
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull()]
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 1.5
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }

    /// The host is drawing it (or never sent one): nothing on our side.
    var isActive: Bool { image != nil && screen.width > 0 }

    func hostMoved(_ p: CursorPosition) {
        screen = CGSize(width: p.w, height: p.h)
        hostVisible = p.visible
        if Date.timeIntervalSinceReferenceDate - predictedAt > predictionHold {
            position = CGPoint(x: p.x, y: p.y)
        }
        update()
        if p.visible { onMove?(position) }
    }

    func hostShape(_ s: CursorShape) {
        guard let data = Data(base64Encoded: s.png), let ui = UIImage(data: data), let cg = ui.cgImage else { return }
        shape = s
        image = cg
        layer.contents = cg
        update()
    }

    /// The finger moved the pointer by (dx, dy) host units: show it there now.
    func predictMove(dx: Double, dy: Double) {
        guard isActive else { return }
        position.x = min(max(position.x + dx / screen.width, 0), 1)
        position.y = min(max(position.y + dy / screen.height, 0), 1)
        predictedAt = Date.timeIntervalSinceReferenceDate
        update()
        onMove?(position)
    }

    func predictAbsolute(x: Double, y: Double) {
        guard isActive else { return }
        position = CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
        predictedAt = Date.timeIntervalSinceReferenceDate
        update()
    }

    func reset() {
        shape = nil
        image = nil
        screen = .zero
        hostVisible = false
        layer.contents = nil
        update()
    }

    /// The video's frame in the layer's superlayer.
    func layout(in rect: CGRect) {
        bounds = rect
        update()
    }

    private func update() {
        guard let shape, image != nil, screen.width > 0, hostVisible, bounds.width > 0 else {
            layer.isHidden = true
            return
        }
        let scale = max(bounds.width / screen.width, minimumScale)
        let size = CGSize(width: shape.width * scale, height: shape.height * scale)
        let tip = CGPoint(x: bounds.minX + position.x * bounds.width, y: bounds.minY + position.y * bounds.height)
        layer.frame = CGRect(x: tip.x - shape.hotX * scale, y: tip.y - shape.hotY * scale,
                             width: size.width, height: size.height)
        layer.isHidden = false
    }
}
