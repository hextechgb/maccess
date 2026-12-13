import SwiftUI

/// A full on-screen keyboard (US layout) for the laptop deck. Sends HID key presses, so every
/// key and shortcut works on Mac and PC. Modifiers are one-shot (lit until the next key);
/// Delete, Space and the arrows repeat while held.
struct LaptopKeyboard: View {
    @EnvironmentObject var model: AppModel

    private struct K {
        var label: String
        var shifted: String? = nil
        var hid: UInt16? = nil
        var modifier: Modifiers? = nil
        var width: CGFloat = 1
        var repeats = false
        var arrows = false          // the ← ↑↓ → cluster
        var system: Bool = false    // label is an SF Symbol
    }

    private var rows: [[K]] {
        let digits: [(String, String)] = [("1","!"),("2","@"),("3","#"),("4","$"),("5","%"),("6","^"),("7","&"),("8","*"),("9","("),("0",")")]
        var r1: [K] = [K(label: "`", shifted: "~", hid: 0x35)]
        for (i, d) in digits.enumerated() { r1.append(K(label: d.0, shifted: d.1, hid: UInt16(0x1E + i))) }
        r1 += [K(label: "-", shifted: "_", hid: 0x2D), K(label: "=", shifted: "+", hid: 0x2E),
               K(label: "delete.left", hid: HIDKey.delete, width: 2, repeats: true, system: true)]

        var r2: [K] = [K(label: "arrow.right.to.line", hid: HIDKey.tab, width: 1.5, system: true)]
        r2 += "qwertyuiop".map { K(label: String($0), hid: HIDKey.letter($0)) }
        r2 += [K(label: "[", shifted: "{", hid: 0x2F), K(label: "]", shifted: "}", hid: 0x30),
               K(label: "\\", shifted: "|", hid: 0x31, width: 1.5)]

        var r3: [K] = [K(label: "esc", hid: HIDKey.escape, width: 1.75)]
        r3 += "asdfghjkl".map { K(label: String($0), hid: HIDKey.letter($0)) }
        r3 += [K(label: ";", shifted: ":", hid: 0x33), K(label: "'", shifted: "\"", hid: 0x34),
               K(label: "return", hid: HIDKey.returnKey, width: 2.25, system: true)]

        var r4: [K] = [K(label: "shift", modifier: .shift, width: 2.25, system: true)]
        r4 += "zxcvbnm".map { K(label: String($0), hid: HIDKey.letter($0)) }
        r4 += [K(label: ",", shifted: "<", hid: 0x36), K(label: ".", shifted: ">", hid: 0x37),
               K(label: "/", shifted: "?", hid: 0x38), K(label: "shift", modifier: .shift, width: 2.75, system: true)]

        let r5: [K]
        if model.isWindows {
            r5 = [K(label: "Ctrl", modifier: .control, width: 1.25), K(label: "Win", modifier: .command, width: 1.25),
                  K(label: "Alt", modifier: .option, width: 1.5), K(label: "", hid: HIDKey.space, width: 5.25, repeats: true),
                  K(label: "Alt", modifier: .option, width: 1.5), K(label: "Ctrl", modifier: .control, width: 1.25),
                  K(label: "", width: 3, arrows: true)]
        } else {
            r5 = [K(label: "control", modifier: .control, width: 1.25, system: true), K(label: "option", modifier: .option, width: 1.25, system: true),
                  K(label: "command", modifier: .command, width: 1.5, system: true), K(label: "", hid: HIDKey.space, width: 5.25, repeats: true),
                  K(label: "command", modifier: .command, width: 1.5, system: true), K(label: "option", modifier: .option, width: 1.25, system: true),
                  K(label: "", width: 3, arrows: true)]
        }
        return [r1, r2, r3, r4, r5]
    }

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = max(4, geo.size.width * 0.007)
            let rowHeight = (geo.size.height - gap * 4) / 5
            let allRows = rows
            VStack(spacing: gap) {
                // Index identity keeps each key's pressed/repeat state stable across re-renders.
                ForEach(allRows.indices, id: \.self) { r in
                    let row = allRows[r]
                    // Every row is 15 units wide; spread the row's own gaps across its keys.
                    let unit = (geo.size.width - gap * CGFloat(row.count - 1)) / row.reduce(0) { $0 + $1.width }
                    HStack(spacing: gap) {
                        ForEach(row.indices, id: \.self) { i in
                            let key = row[i]
                            let w = unit * key.width
                            if key.arrows {
                                arrowCluster(gap: gap).frame(width: w, height: rowHeight)
                            } else {
                                keyView(key).frame(width: w, height: rowHeight)
                            }
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder private func keyView(_ key: K) -> some View {
        if let modifier = key.modifier {
            let on = model.armed.contains(modifier)
            KeyCap(lit: on, repeats: false, accessibility: modifier.accessibilityName) {
                withAnimation(.snappy(duration: 0.15)) { model.toggle(modifier) }
            } label: {
                label(key, lit: on)
            }
        } else if let hid = key.hid {
            KeyCap(repeats: key.repeats, accessibility: key.label.isEmpty ? "Space" : key.label) {
                model.press(hid)
            } label: {
                label(key, lit: false)
            }
        }
    }

    @ViewBuilder private func label(_ key: K, lit: Bool) -> some View {
        let shiftOn = model.armed.contains(.shift)
        Group {
            if key.system {
                Image(systemName: key.label).font(.system(size: 15, weight: .medium))
            } else if let shifted = key.shifted {
                VStack(spacing: 1) {
                    Text(shifted).font(.system(size: 11, weight: .medium)).opacity(shiftOn ? 1 : 0.55)
                    Text(key.label).font(.system(size: 15, weight: .regular)).opacity(shiftOn ? 0.55 : 1)
                }
            } else if key.label.count == 1 {
                Text(shiftOn ? key.label.uppercased() : key.label).font(.system(size: 18, weight: .regular))
            } else {
                Text(key.label).font(.system(size: 13, weight: .medium))
            }
        }
        .foregroundStyle(lit ? .white : Chrome.label)
    }

    private func arrowCluster(gap: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: gap) {
            arrow("arrowtriangle.left.fill", HIDKey.left, "Left")
            VStack(spacing: gap / 2) {
                arrow("arrowtriangle.up.fill", HIDKey.up, "Up")
                arrow("arrowtriangle.down.fill", HIDKey.down, "Down")
            }
            arrow("arrowtriangle.right.fill", HIDKey.right, "Right")
        }
    }

    private func arrow(_ symbol: String, _ hid: UInt16, _ name: String) -> some View {
        KeyCap(repeats: true, accessibility: name) { model.press(hid) } label: {
            Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(Chrome.label)
        }
    }
}

/// One key: fires on touch down (like a real key), repeats while held when asked.
struct KeyCap<Label: View>: View {
    var lit = false
    var repeats: Bool
    var accessibility: String
    var action: () -> Void
    @ViewBuilder var label: () -> Label
    @State private var pressed = false
    @State private var timer: Timer?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        label()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(lit ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(pressed ? Chrome.fillPressed : Color(white: 0.16)), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.5), radius: 0, y: pressed ? 0 : 1)
            .offset(y: pressed ? 1 : 0)
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        Chrome.tap()
                        action()
                        guard repeats else { return }
                        timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { _ in
                            timer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { _ in action() }
                        }
                    }
                    .onEnded { _ in stop() }
            )
            .onDisappear { stop() }
            .accessibilityElement()
            .accessibilityLabel(Text(accessibility))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    private func stop() {
        pressed = false
        timer?.invalidate()
        timer = nil
    }
}
