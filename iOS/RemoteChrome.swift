import SwiftUI
import UIKit

// The remote's visual language: always dark, controls recede, the screen picture is the hero.
// Controls are Liquid Glass (iOS 26+) over a deep ambient backdrop; older iOS gets frosted material with a
// lit top edge. Armed state is system blue.

enum Chrome {
    static let fill = Color(white: 0.11)                       // #1c1c1e
    static let fillPressed = Color(white: 0.2)
    static let hairline = Color.white.opacity(0.08)
    static let label = Color(red: 0.92, green: 0.92, blue: 0.96)
    static let secondaryLabel = Color(white: 0.56)

    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6) }
}

/// Liquid Glass on iOS 26+, frosted material with a lit top edge before that.
struct GlassSurface<S: Shape>: ViewModifier {
    var shape: S
    var tint: Color? = nil
    var interactive = false

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint { shape.fill(tint.opacity(0.9)) }
                    }
                }
                .overlay(shape.stroke(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.04)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
                .environment(\.colorScheme, .dark)
        }
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}

extension View {
    func glassSurface<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, tint: tint, interactive: interactive))
    }

    /// Kept for existing call sites: every control surface is glass now.
    func chromeSurface<S: InsettableShape>(_ shape: S, pressed: Bool = false) -> some View {
        glassSurface(shape)
    }
}

/// Lets neighbouring glass shapes blend into each other (iOS 26); a plain group before that.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Deep, softly lit backdrop behind the controls, so the glass has light to bend.
struct RemoteBackdrop: View {
    var body: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 0.13, green: 0.17, blue: 0.42).opacity(0.85), .clear],
                           center: UnitPoint(x: 0.1, y: 1.0), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color(red: 0.36, green: 0.14, blue: 0.42).opacity(0.55), .clear],
                           center: UnitPoint(x: 0.95, y: 0.75), startRadius: 0, endRadius: 460)
            RadialGradient(colors: [Color(red: 0.05, green: 0.30, blue: 0.40).opacity(0.35), .clear],
                           center: UnitPoint(x: 0.5, y: 0.35), startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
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
                        .frame(minWidth: compact ? 36 : 44, minHeight: 38)
                        .padding(.horizontal, title.count > 1 ? 5 : 0)
                        .background {
                            if on {
                                Capsule()
                                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.95), Color.accentColor],
                                                         startPoint: .top, endPoint: .bottom))
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                                    .shadow(color: .accentColor.opacity(0.55), radius: 8, y: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(modifier.accessibilityName))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .glassSurface(Capsule())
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
            .font(.system(size: size * 0.40, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(lit ? .white : Chrome.label)
            .frame(width: size, height: size)
            .glassSurface(Circle(), tint: lit ? .accentColor : nil, interactive: true)
            .contentShape(Circle())
    }
}

/// A capsule shortcut chip ("⌘C", "esc").
struct Chip: View {
    private let content: AnyView
    private let label: String
    private let lit: Bool
    private let action: () -> Void

    init(_ title: String, label: String? = nil, lit: Bool = false, action: @escaping () -> Void) {
        content = AnyView(Text(title)); self.label = label ?? title; self.lit = lit; self.action = action
    }
    init(systemImage: String, label: String, lit: Bool = false, action: @escaping () -> Void) {
        content = AnyView(Image(systemName: systemImage)); self.label = label; self.lit = lit; self.action = action
    }

    var body: some View {
        Button { Chrome.tap(); action() } label: {
            content
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(lit ? .white : Chrome.label)
                .padding(.horizontal, 13)
                .frame(minWidth: 42, minHeight: 34)
                .glassSurface(Capsule(), tint: lit ? .accentColor : nil, interactive: true)
                .contentShape(Capsule())
        }
        .buttonStyle(ChromePressStyle())
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

/// Click | Right Click as one split bar. Hold to keep the button down (two-thumb drags).
struct ClickBar: View {
    var height: CGFloat = 50
    var send: (InputEvent) -> Void

    var body: some View {
        HStack(spacing: 0) {
            HoldHalf(title: "Click") { down in send(down ? .mouseDown(button: .left) : .mouseUp(button: .left)) }
            Rectangle().fill(Color.white.opacity(0.14)).frame(width: 0.5).padding(.vertical, 12)
            HoldHalf(title: "Right Click") { down in send(down ? .mouseDown(button: .right) : .mouseUp(button: .right)) }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .glassSurface(Capsule())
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
            .background(pressed ? Color.accentColor.opacity(0.4) : .clear)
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
            Color.clear
            if let hint {
                Text(hint)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.32))
                    .padding(.bottom, 14)
                    .allowsHitTesting(false)
            }
            TrackpadView(sensitivity: sensitivity, transparent: true, send: send, modifiers: modifiers)
        }
        .clipShape(shape)
        .glassSurface(shape)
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
                if model.canWakeCurrent {
                    Button("Wake") { model.wakeCurrent() }
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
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
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .glassSurface(Capsule())
            .environment(\.colorScheme, .dark)
            .padding(10)
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}
