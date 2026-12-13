import SwiftUI
import UIKit

/// Invisible first responder that captures both the on-screen keyboard (as text)
/// and a hardware keyboard (as HID usages, so every shortcut reaches the Mac).
struct KeyCapture: UIViewRepresentable {
    var isActive: Bool
    var showsSoftwareKeyboard: Bool
    var onText: (String) -> Void
    var onDelete: () -> Void
    var onKey: (UInt16, Bool) -> Void

    func makeUIView(context: Context) -> KeyCaptureView { KeyCaptureView(frame: CGRect(x: 0, y: 0, width: 1, height: 1)) }

    func updateUIView(_ view: KeyCaptureView, context: Context) {
        view.onText = onText
        view.onDelete = onDelete
        view.onKey = onKey
        view.showsSoftwareKeyboard = showsSoftwareKeyboard
        DispatchQueue.main.async {
            if isActive, !view.isFirstResponder { view.becomeFirstResponder() }
            if !isActive, view.isFirstResponder { view.resignFirstResponder() }
        }
    }
}

final class KeyCaptureView: UIView, UIKeyInput {
    var onText: ((String) -> Void)?
    var onDelete: (() -> Void)?
    var onKey: ((UInt16, Bool) -> Void)?

    var showsSoftwareKeyboard = false {
        didSet { if oldValue != showsSoftwareKeyboard, isFirstResponder { reloadInputViews() } }
    }
    private let noKeyboard = UIView(frame: .zero)

    override var canBecomeFirstResponder: Bool { true }
    /// An empty input view keeps us first responder (for hardware keys) without the on-screen keyboard.
    override var inputView: UIView? { showsSoftwareKeyboard ? nil : noKeyboard }

    // UIKeyInput
    var hasText: Bool { true }   // so Delete always reaches us
    func insertText(_ text: String) { onText?(text) }
    func deleteBackward() { onDelete?() }

    // Plain typing: the Mac does its own autocorrect.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable

    // Hardware keyboard
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !forward(presses, down: true) { super.pressesBegan(presses, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !forward(presses, down: false) { super.pressesEnded(presses, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !forward(presses, down: false) { super.pressesCancelled(presses, with: event) }
    }

    private func forward(_ presses: Set<UIPress>, down: Bool) -> Bool {
        var handled = false
        for press in presses {
            // Forward the raw HID usage; the computer maps it to its own key codes.
            guard let key = press.key, (0x04...0xE7).contains(key.keyCode.rawValue) else { continue }
            onKey?(UInt16(key.keyCode.rawValue), down)
            handled = true
        }
        return handled
    }
}
