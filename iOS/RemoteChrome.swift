import SwiftUI
import UIKit

// The remote's visual language: always dark, controls recede, the screen picture is the hero.
// Surfaces are near-black fills with a hairline edge; armed state is system blue.

enum Chrome {
    static let fill = Color(white: 0.11)                       // #1c1c1e
    static let fillPressed = Color(white: 0.2)
    static let hairline = Color.white.opacity(0.08)
    static let label = Color(red: 0.92, green: 0.92, blue: 0.96)
    static let secondaryLabel = Color(white: 0.56)

    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6) }
}

/// Fills with the control surface and a hairline edge.
struct ChromeSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var pressed = false
    func body(content: Content) -> some View {
        content
            .background(pressed ? Chrome.fillPressed : Chrome.fill, in: shape)
            .overlay(shape.strokeBorder(Chrome.hairline, lineWidth: 0.5))
    }
}

extension View {
    func chromeSurface<S: InsettableShape>(_ shape: S, pressed: Bool = false) -> some View {
        modifier(ChromeSurface(shape: shape, pressed: pressed))
    }
}

/// Darkens while pressed, with a light tap.
struct ChromePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Modifier segmented control

/// ⌃ ⌥ ⇧ ⌘ (or Ctrl Alt ⇧ Win) as one segmented control. Lit segments apply to the next key or click.
struct ModifierSegment: View {
    @EnvironmentObject var model: AppModel
    var compact = false

    private var items: [(String, Modifiers)] {
        model.isWindows
            ? [("Ctrl", .control), ("Alt", .option), ("⇧", .shift), ("Win", .command)]
            : [("⌃", .control), ("⌥", .option), ("⇧", .shift), ("⌘", .command)]
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0) { title, modifier in
                let on = model.armed.contains(modifier)
                Button {
                    Chrome.tap()
                    withAnimation(.snappy(duration: 0.18)) { model.toggle(modifier) }
                } label: {
                    Text(title)
                        .font(.system(size: title.count > 1 ? 13 : 17, weight: .medium))
                        .foregroundStyle(on ? .white : Chrome.label)
                        .frame(minWidth: compact ? 34 : 40, minHeight: 36)
                        .padding(.horizontal, title.count > 1 ? 4 : 0)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color.accentColor)
                                    .shadow(color: .accentColor.opacity(0.45), radius: 6, y: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(modifier.accessibilityName))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .chromeSurface(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension Modifiers {
    var accessibilityName: String {
        switch self {
        case .control: return "Control"
        case .option: return "Option or Alt"
        case .shift: return "Shift"
        case .command: return "Command or Windows key"
        default: return "Function"
        }
    }
}

// MARK: - Buttons

/// A round icon button (keyboard, mic, power, settings).
struct CircleKey: View {
    let systemImage: String
    var lit = false
    var size: CGFloat = 42
    let label: String
    let action: () -> Void

    var body: some View {
        Button { Chrome.tap(); action() } label: {
            CircleKeyFace(systemImage: systemImage, lit: lit, size: size)
        }
        .buttonStyle(ChromePressStyle())
        .accessibilityLabel(Text(label))
    }
}

struct CircleKeyFace: View {
    let systemImage: String
    var lit = false
    var size: CGFloat = 42
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(lit ? .white : Chrome.label)
            .frame(width: size, height: size)
            .background(lit ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Chrome.fill), in: Circle())
            .overlay(Circle().strokeBorder(Chrome.hairline, lineWidth: 0.5))
    }
}

/// A capsule shortcut chip ("⌘C", "esc").
struct Chip: View {
    private let content: AnyView
    private let label: String
    private let action: () -> Void

    init(_ title: String, label: String? = nil, action: @escaping () -> Void) {
        content = AnyView(Text(title)); self.label = label ?? title; self.action = action
    }
    init(systemImage: String, label: String, action: @escaping () -> Void) {
        content = AnyView(Image(systemName: systemImage)); self.label = label; self.action = action
    }

    var body: some View {
        Button { Chrome.tap(); action() } label: {
            content
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Chrome.label)
                .padding(.horizontal, 12)
                .frame(minWidth: 40, minHeight: 32)
                .chromeSurface(Capsule())
        }
        .buttonStyle(ChromePressStyle())
        .accessibilityLabel(Text(label))
    }
}

/// Click | Right Click as one split bar. Hold to keep the button down (two-thumb drags).
struct ClickBar: View {
    var height: CGFloat = 50
    var send: (InputEvent) -> Void

    var body: some View {
        HStack(spacing: 0) {
            HoldHalf(title: "Click") { down in send(down ? .mouseDown(button: .left) : .mouseUp(button: .left)) }
            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 0.5)
            HoldHalf(title: "Right Click") { down in send(down ? .mouseDown(button: .right) : .mouseUp(button: .right)) }
        }
        .frame(height: height)
        .chromeSurface(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct HoldHalf: View {
    let title: String
    var onChange: (Bool) -> Void
    @State private var pressed = false

    var body: some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Chrome.label)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pressed ? Color.accentColor.opacity(0.35) : .clear)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !pressed { pressed = true; Chrome.tap(); onChange(true) } }
                    .onEnded { _ in pressed = false; onChange(false) }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onChange(true); onChange(false) }
    }
}

/// The trackpad with its surface: a soft top-lit gradient and a hairline edge.
struct TrackpadPad: View {
    var sensitivity: Double
    var cornerRadius: CGFloat = 26
    var hint: String? = "One finger moves · Two scroll · Tap to click"
    var send: (InputEvent) -> Void
    var modifiers: () -> Modifiers

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack(alignment: .bottom) {
            shape.fill(RadialGradient(colors: [Color(white: 0.14), Color(white: 0.085)],
                                      center: .top, startRadius: 0, endRadius: 420))
            if let hint {
                Text(hint)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(white: 0.29))
                    .padding(.bottom, 12)
                    .allowsHitTesting(false)
            }
            TrackpadView(sensitivity: sensitivity, transparent: true, send: send, modifiers: modifiers)
        }
        .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
        .clipShape(shape)
        .accessibilityLabel(Text("Trackpad"))
    }
}

// MARK: - Status pill

/// Floats on the screen picture: connection state, computer name and latency.
struct StatusPill: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: RemoteClient

    var body: some View {
        switch client.status {
        case .connected:
            if let info = client.serverInfo, !info.inputAllowed {
                pill(dot: .orange, text: model.isWindows ? "View only · turn on control in Deskport on the PC"
                                                         : "View only · allow control in Deskport on the Mac")
            } else {
                pill(dot: .green, text: [model.pairing?.name, client.latencyMs.map { "\($0) ms" }]
                    .compactMap { $0 }.joined(separator: " · "))
            }
        case .connecting:
            HStack(spacing: 7) {
                ProgressView().controlSize(.mini).tint(.white)
                Text("Connecting to \(model.pairing?.name ?? "your computer")…")
            }
            .modifier(PillStyle())
        case .failed(let message):
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 7, height: 7)
                Text(message).lineLimit(2)
                Button("Retry") { client.retryNow() }
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Color.accentColor)
            }
            .modifier(PillStyle())
        case .idle:
            EmptyView()
        }
    }

    private func pill(dot: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 7, height: 7).shadow(color: dot, radius: 3)
            Text(text).lineLimit(1)
        }
        .modifier(PillStyle())
    }
}

private struct PillStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
            .padding(10)
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}
