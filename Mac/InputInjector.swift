import Foundation
import CoreGraphics

extension Modifiers {
    var cgFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.command) { flags.insert(.maskCommand) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }
    static let ordered: [Modifiers] = [.control, .option, .shift, .command, .function]
}

/// Turns remote input into real macOS events. Needs the Accessibility permission.
/// Not thread-safe: call only on the server queue.
final class InputInjector {
    var enabled = true
    var displayID: CGDirectDisplayID = CGMainDisplayID()

    private let source = CGEventSource(stateID: .hidSystemState)
    private var buttonsDown: Set<MouseButton> = []
    private var keysDown: Set<UInt16> = []
    private var heldModifiers: Modifiers = []
    private var scrollRemainder = CGPoint.zero
    private var lastClickCount = 1

    func handle(_ event: InputEvent) {
        guard enabled else { return }
        switch event {
        case let .pointerMove(dx, dy): moveBy(dx: dx, dy: dy)
        case let .pointerAbsolute(x, y): moveTo(normalizedX: x, y: y)
        case let .mouseDown(button): mouse(button, down: true, clickCount: 1)
        case let .mouseUp(button): mouse(button, down: false, clickCount: lastClickCount)
        case let .click(button, count, modifiers): click(button, count: count, modifiers: modifiers)
        case let .scroll(dx, dy): scroll(dx: dx, dy: dy)
        case let .key(hid, down):
            if let code = HIDKeyMap.macKeyCode(forHID: Int(hid)) { key(code, down: down) }
        case let .keyPress(hid, modifiers):
            if let code = HIDKeyMap.macKeyCode(forHID: Int(hid)) { keyPress(code, modifiers: modifiers) }
        case let .text(text): type(text)
        case .releaseAll: releaseAll()
        case let .zoom(delta):
            guard delta != 0 else { return }
            keyPress(delta > 0 ? MacKey.equal : MacKey.minus, modifiers: .command)
        }
    }

    // MARK: Pointer

    private var displayBounds: CGRect { CGDisplayBounds(displayID) }

    private var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private func clamp(_ p: CGPoint) -> CGPoint {
        let b = displayBounds
        return CGPoint(x: min(max(p.x, b.minX), b.maxX - 1), y: min(max(p.y, b.minY), b.maxY - 1))
    }

    private var dragType: (CGEventType, CGMouseButton) {
        if buttonsDown.contains(.left) { return (.leftMouseDragged, .left) }
        if buttonsDown.contains(.right) { return (.rightMouseDragged, .right) }
        if buttonsDown.contains(.middle) { return (.otherMouseDragged, .center) }
        return (.mouseMoved, .left)
    }

    private func moveBy(dx: Double, dy: Double) {
        let target = clamp(CGPoint(x: cursor.x + dx, y: cursor.y + dy))
        postMove(to: target, dx: dx, dy: dy)
    }

    private func moveTo(normalizedX x: Double, y: Double) {
        let b = displayBounds
        let target = clamp(CGPoint(x: b.minX + x * b.width, y: b.minY + y * b.height))
        let from = cursor
        postMove(to: target, dx: target.x - from.x, dy: target.y - from.y)
    }

    private func postMove(to point: CGPoint, dx: Double, dy: Double) {
        let (type, button) = dragType
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        e.flags = heldModifiers.cgFlags
        e.post(tap: .cghidEventTap)
    }

    private func mouse(_ button: MouseButton, down: Bool, clickCount: Int, modifiers: Modifiers = []) {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch button {
        case .left: type = down ? .leftMouseDown : .leftMouseUp; cgButton = .left
        case .right: type = down ? .rightMouseDown : .rightMouseUp; cgButton = .right
        case .middle: type = down ? .otherMouseDown : .otherMouseUp; cgButton = .center
        }
        let point = clamp(cursor)
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        e.flags = heldModifiers.union(modifiers).cgFlags
        e.post(tap: .cghidEventTap)
        if down { buttonsDown.insert(button); lastClickCount = clickCount } else { buttonsDown.remove(button) }
    }

    private func click(_ button: MouseButton, count: Int, modifiers: Modifiers) {
        let count = max(1, min(count, 3))
        mouse(button, down: true, clickCount: count, modifiers: modifiers)
        mouse(button, down: false, clickCount: count, modifiers: modifiers)
    }

    private func scroll(dx: Double, dy: Double) {
        let totalX = dx + scrollRemainder.x
        let totalY = dy + scrollRemainder.y
        let ix = Int32(totalX.rounded(.towardZero))
        let iy = Int32(totalY.rounded(.towardZero))
        scrollRemainder = CGPoint(x: totalX - Double(ix), y: totalY - Double(iy))
        guard ix != 0 || iy != 0,
              let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: iy, wheel2: ix, wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.flags = heldModifiers.cgFlags
        e.post(tap: .cghidEventTap)
    }

    // MARK: Keyboard (macOS virtual key codes; the wire uses HID usages, mapped above)

    private func key(_ code: UInt16, down: Bool) {
        if let modifier = MacKey.modifier(for: code) {
            if down { heldModifiers.insert(modifier) } else { heldModifiers.remove(modifier) }
            postFlagsChanged(code: code)
            return
        }
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = heldModifiers.cgFlags
        e.post(tap: .cghidEventTap)
        if down { keysDown.insert(code) } else { keysDown.remove(code) }
    }

    private func postFlagsChanged(code: UInt16) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { return }
        e.type = .flagsChanged
        e.flags = heldModifiers.cgFlags
        e.post(tap: .cghidEventTap)
    }

    /// Presses modifiers, taps the key, releases modifiers. Real modifier events make
    /// shortcuts like ⌘Tab and Final Cut's keyboard commands behave like a physical keyboard.
    func keyPress(_ code: UInt16, modifiers: Modifiers) {
        let added = Modifiers.ordered.filter { modifiers.contains($0) && !heldModifiers.contains($0) }
        for m in added { key(MacKey.code(for: m), down: true) }
        key(code, down: true)
        key(code, down: false)
        for m in added.reversed() { key(MacKey.code(for: m), down: false) }
    }

    func type(_ text: String) {
        for ch in text {
            if ch == "\n" || ch == "\r" {
                keyPress(MacKey.returnKey, modifiers: [])
                continue
            }
            if ch == "\t" {
                keyPress(MacKey.tab, modifiers: [])
                continue
            }
            let utf16 = Array(String(ch).utf16)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                utf16.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                e.post(tap: .cghidEventTap)
            }
            usleep(1_000)
        }
    }

    /// Types with real key codes (US layout). The lock-screen password field ignores Unicode-string events.
    func typeWithKeyCodes(_ text: String) {
        for ch in text {
            if let stroke = MacKey.usKeystroke(for: ch) {
                keyPress(stroke.code, modifiers: stroke.shift ? [.shift] : [])
            } else {
                type(String(ch))
            }
            usleep(8_000)
        }
    }

    func releaseAll() {
        for button in buttonsDown { mouse(button, down: false, clickCount: 1) }
        for code in keysDown { key(code, down: false) }
        for m in Modifiers.ordered where heldModifiers.contains(m) { key(MacKey.code(for: m), down: false) }
        buttonsDown.removeAll(); keysDown.removeAll(); heldModifiers = []
        scrollRemainder = .zero
    }
}
