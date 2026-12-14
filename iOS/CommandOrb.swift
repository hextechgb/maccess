import SwiftUI

// Full-screen remote menu: one small glass orb that floats over the stream. Drag it anywhere, it snaps
// to the nearest side and fades when idle. Tap it for the command panel (every remote control in one card).
// The orb's ring shows connection health at a glance.

struct CommandOrb<Panel: View>: View {
    @ObservedObject var client: RemoteClient
    @Binding var isOpen: Bool
    let landscape: Bool
    @ViewBuilder var panel: () -> Panel

    @AppStorage("orbOnLeft") private var onLeft = false
    /// 0 = top, 1 = bottom of the free space.
    @AppStorage("orbY") private var orbY = 0.5
    @State private var drag: CGSize = .zero
    @State private var dragging = false
    @State private var idle = false
    @State private var idleTask: Task<Void, Never>?

    private let size: CGFloat = 46
    private let inset: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let minY = size / 2 + 12
            let maxY = max(geo.size.height - size / 2 - 12, minY)
            let x = onLeft ? inset + size / 2 : geo.size.width - inset - size / 2
            let y = minY + (maxY - minY) * orbY
            ZStack {
                if isOpen {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .transition(.opacity)
                    panel()
                        .frame(maxWidth: landscape ? 540 : 420)
                        .padding(.horizontal, 12)
                        .padding(.bottom, landscape ? 0 : 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: landscape ? (onLeft ? .leading : .trailing) : .bottom)
                        .transition(.scale(scale: 0.92, anchor: landscape ? (onLeft ? .leading : .trailing) : .bottom)
                            .combined(with: .opacity))
                } else {
                    orb
                        .position(x: x + drag.width, y: y + drag.height)
                        .gesture(dragGesture(width: geo.size.width, minY: minY, maxY: maxY, y: y))
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
        }
        .animation(.smooth(duration: 0.28), value: isOpen)
        .onAppear { scheduleIdle() }
        .onChange(of: isOpen) { _, open in if !open { scheduleIdle() } }
    }

    private var orb: some View {
        ZStack {
            Circle()
                .strokeBorder(ringColor.opacity(0.85), lineWidth: 2)
                .padding(4)
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 16, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .glassSurface(Circle(), interactive: true)
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        .scaleEffect(dragging ? 1.1 : 1)
        .opacity(idle && !dragging ? 0.42 : 1)
        .contentShape(Circle())
        .accessibilityElement()
        .accessibilityLabel(Text("Menu"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
    }

    /// Green under 40 ms, amber under 90, red above. Grey before the first ping.
    private var ringColor: Color {
        guard client.status == .connected, let ms = client.latencyMs else { return .gray }
        return ms < 40 ? .green : ms < 90 ? .yellow : .red
    }

    private func dragGesture(width: CGFloat, minY: CGFloat, maxY: CGFloat, y: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                idleTask?.cancel()
                idle = false
                if hypot(value.translation.width, value.translation.height) > 6 {
                    dragging = true
                    drag = value.translation
                }
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height) > 6
                withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                    if moved {
                        onLeft = value.location.x < width / 2
                        let newY = y + value.translation.height
                        orbY = maxY > minY ? min(max((newY - minY) / (maxY - minY), 0), 1) : 0.5
                    }
                    drag = .zero
                    dragging = false
                }
                if moved { scheduleIdle() } else { open() }
            }
    }

    private func open() {
        Chrome.tap()
        idleTask?.cancel()
        idle = false
        isOpen = true
    }

    private func close() { isOpen = false }

    private func scheduleIdle() {
        idleTask?.cancel()
        idle = false
        idleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.6)) { idle = true }
        }
    }
}

/// One square button in the command panel: icon on a rounded tile, caption below.
struct PanelTile: View {
    let title: String
    let systemImage: String
    var lit = false
    let action: () -> Void

    init(_ title: String, systemImage: String, lit: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.lit = lit
        self.action = action
    }

    var body: some View {
        Button { Chrome.tap(); action() } label: {
            PanelTileFace(title: title, systemImage: systemImage, lit: lit)
        }
        .buttonStyle(ChromePressStyle())
        .accessibilityLabel(Text(title))
    }
}

struct PanelTileFace: View {
    let title: String
    let systemImage: String
    var lit = false

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(lit ? .white : Chrome.label)
                .frame(width: 50, height: 50)
                .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(lit ? Color.accentColor : Color.white.opacity(0.09)))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.white.opacity(lit ? 0.25 : 0.07), lineWidth: 0.5))
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Chrome.secondaryLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Monospaced performance readout over the stream: fps, round trip, bitrate, resolution.
struct StreamStatsHUD: View {
    @ObservedObject var client: RemoteClient

    var body: some View {
        if client.status == .connected {
            Text(StreamStatsHUD.line(client))
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(.black.opacity(0.55)))
                .padding(10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    static func line(_ client: RemoteClient) -> String {
        let parts: [String?] = [
            "\(client.stats.fps) fps",
            client.latencyMs.map { "\($0) ms" },
            String(format: "%.1f Mb/s", client.stats.mbps),
            client.videoSize.width > 0 ? "\(Int(client.videoSize.width))×\(Int(client.videoSize.height))" : nil,
        ]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}
