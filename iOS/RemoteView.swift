import SwiftUI

struct RemoteView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: RemoteClient
    @State private var showDictation = false
    @State private var showSettings = false
    @State private var notice: String?

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            Group {
                if landscape {
                    HStack(spacing: 0) {
                        screen
                        controls.frame(width: min(400, geo.size.width * 0.42))
                    }
                } else {
                    VStack(spacing: 0) {
                        screen.frame(height: geo.size.height * 0.45)
                        controls
                    }
                }
            }
        }
        .background(
            KeyCapture(isActive: model.keyCaptureActive && !showDictation && !showSettings,
                       showsSoftwareKeyboard: model.showSoftKeyboard,
                       onText: { model.typed($0) },
                       onDelete: { model.press(HIDKey.delete) },
                       onKey: { hid, down in model.send(.key(hid: hid, down: down)) })
                .frame(width: 1, height: 1)
                .opacity(0.01)
        )
        .sheet(isPresented: $showDictation) {
            DictationView { text in model.send(.text(string: text)) }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(client: client).environmentObject(model)
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    // MARK: Screen

    private var screen: some View {
        ZStack(alignment: .top) {
            ScreenView(sink: client.video, videoSize: client.videoSize,
                       send: { model.send($0) }, modifiers: { model.takeModifiers() })
            if model.screenAsTrackpad {
                TrackpadView(sensitivity: model.sensitivity, transparent: true,
                             send: { model.send($0) }, modifiers: { model.takeModifiers() })
            }
            statusBanner
        }
        .background(Color.black)
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch client.status {
        case .connected:
            if let info = client.serverInfo, !info.inputAllowed {
                banner(model.isWindows ? "Control is off. Turn on remote input in Tether on the PC." : "Control is off on the Mac. Allow Accessibility and remote input in Tether on the Mac.", color: .orange)
            }
        case .connecting:
            banner("Connecting to \(model.pairing?.name ?? "your computer")…", color: .gray)
        case .failed(let message):
            banner(message, color: .red) { client.retryNow() }
        case .idle:
            EmptyView()
        }
    }

    private func banner(_ text: String, color: Color, retry: (() -> Void)? = nil) -> some View {
        HStack {
            Text(text).font(.footnote).foregroundStyle(.white)
            if let retry { Button("Retry", action: retry).font(.footnote.bold()).tint(.white) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(color.opacity(0.85), in: Capsule())
        .padding(8)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 8) {
            toolbar
            shortcuts
            TrackpadView(sensitivity: model.sensitivity, send: { model.send($0) }, modifiers: { model.takeModifiers() })
            clickButtons
        }
        .padding(10)
        .background(Color(.systemBackground))
    }

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) { toolbarKeys }
    }

    private var toolbarKeys: some View {
        HStack(spacing: 6) {
            if model.isWindows {
                ModifierKey(symbol: "Ctrl", modifier: .control)
                ModifierKey(symbol: "Alt", modifier: .option)
                ModifierKey(symbol: "⇧", modifier: .shift)
                ModifierKey(symbol: "Win", modifier: .command)
            } else {
                ModifierKey(symbol: "⌃", modifier: .control)
                ModifierKey(symbol: "⌥", modifier: .option)
                ModifierKey(symbol: "⇧", modifier: .shift)
                ModifierKey(symbol: "⌘", modifier: .command)
            }
            Key("esc") { model.press(HIDKey.escape) }
            Key(systemImage: model.showSoftKeyboard ? "keyboard.chevron.compact.down" : "keyboard",
                lit: model.showSoftKeyboard) {
                model.showSoftKeyboard.toggle()
                model.keyCaptureActive = true
            }
            Key(systemImage: "mic") { showDictation = true }
            powerMenu
            Key(systemImage: "gearshape") { showSettings = true }
        }
    }

    private var powerMenu: some View {
        Menu {
            if !model.isWindows {
                Button { unlock() } label: { Label("Unlock with Face ID", systemImage: "lock.open") }
            }
            Button { client.send(.lock) } label: { Label("Lock", systemImage: "lock") }
            Button { client.send(.wake) } label: { Label("Wake", systemImage: "sun.max") }
            Button { client.send(.sleepDisplay) } label: { Label("Sleep display", systemImage: "moon") }
        } label: {
            KeyFace(content: AnyView(Image(systemName: "power")))
        }
    }

    private var shortcuts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if model.isWindows { windowsShortcuts } else { macShortcuts }
                Key("⇥") { model.press(HIDKey.tab) }
                Key("space") { model.press(HIDKey.space) }
                Key("⌫") { model.press(HIDKey.delete) }
                Key(model.isWindows ? "Del" : "⌦") { model.press(HIDKey.forwardDelete) }
                Key("↩") { model.press(HIDKey.returnKey) }
                Key("←") { model.press(HIDKey.left) }
                Key("↑") { model.press(HIDKey.up) }
                Key("↓") { model.press(HIDKey.down) }
                Key("→") { model.press(HIDKey.right) }
            }
        }
    }

    @ViewBuilder private var macShortcuts: some View {
        Key("⌘Z") { model.press(HIDKey.z, .command) }
        Key("⇧⌘Z") { model.press(HIDKey.z, [.command, .shift]) }
        Key("⌘C") { model.press(HIDKey.c, .command) }
        Key("⌘V") { model.press(HIDKey.v, .command) }
        Key("⌘X") { model.press(HIDKey.x, .command) }
        Key("⌘A") { model.press(HIDKey.a, .command) }
        Key("⌘S") { model.press(HIDKey.s, .command) }
        Key("⌘F") { model.press(HIDKey.f, .command) }
        Key("⌘T") { model.press(HIDKey.t, .command) }
        Key("⌘W") { model.press(HIDKey.w, .command) }
        Key("⌘⇥") { model.press(HIDKey.tab, .command) }
        Key(systemImage: "magnifyingglass") { model.press(HIDKey.space, .command) }
        Key(systemImage: "rectangle.3.group") { model.press(HIDKey.up, .control) }
    }

    @ViewBuilder private var windowsShortcuts: some View {
        Key("Ctrl Z") { model.press(HIDKey.z, .control) }
        Key("Ctrl Y") { model.press(HIDKey.y, .control) }
        Key("Ctrl C") { model.press(HIDKey.c, .control) }
        Key("Ctrl V") { model.press(HIDKey.v, .control) }
        Key("Ctrl X") { model.press(HIDKey.x, .control) }
        Key("Ctrl A") { model.press(HIDKey.a, .control) }
        Key("Ctrl S") { model.press(HIDKey.s, .control) }
        Key("Ctrl F") { model.press(HIDKey.f, .control) }
        Key("Ctrl T") { model.press(HIDKey.t, .control) }
        Key("Ctrl W") { model.press(HIDKey.w, .control) }
        Key("Alt ⇥") { model.press(HIDKey.tab, .option) }
        Key("Alt F4") { model.press(0x3D, .option) }            // HID F4
        Key(systemImage: "magnifyingglass") { model.press(HIDKey.s, .command) }   // Win+S search
        Key(systemImage: "rectangle.3.group") { model.press(HIDKey.tab, .command) } // Win+Tab task view
        Key(systemImage: "macwindow.on.rectangle") { model.press(HIDKey.d, .command) } // Win+D desktop
        Key("Win") { model.press(HIDKey.leftGUI) }
    }

    /// Hold a button with one thumb while moving with the other, like pressing a trackpad down.
    private var clickButtons: some View {
        HStack(spacing: 8) {
            HoldButton(title: "Click") { down in model.send(down ? .mouseDown(button: .left) : .mouseUp(button: .left)) }
            HoldButton(title: "Right click") { down in model.send(down ? .mouseDown(button: .right) : .mouseUp(button: .right)) }
        }
        .frame(height: 44)
    }

    private func unlock() {
        guard let id = model.pairing?.id else { return }
        guard UnlockPasswordStore.hasPassword(account: id) else {
            notice = "Save your Mac login password in Settings first. It stays on this device behind Face ID."
            return
        }
        Task {
            if let password = await UnlockPasswordStore.read(account: id) {
                client.send(.unlock(password: password))
            }
        }
    }
}

// MARK: - Key views

struct KeyFace: View {
    var content: AnyView
    var lit = false
    var body: some View {
        content
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .frame(minWidth: 34, minHeight: 34)
            .padding(.horizontal, 4)
            .foregroundStyle(lit ? Color.white : Color.primary)
            .background(lit ? Color.accentColor : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct Key: View {
    private let content: AnyView
    private let lit: Bool
    private let action: () -> Void

    init(_ title: String, lit: Bool = false, action: @escaping () -> Void) {
        content = AnyView(Text(title)); self.lit = lit; self.action = action
    }
    init(systemImage: String, lit: Bool = false, action: @escaping () -> Void) {
        content = AnyView(Image(systemName: systemImage)); self.lit = lit; self.action = action
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
            action()
        } label: {
            KeyFace(content: content, lit: lit)
        }
        .buttonStyle(.plain)
    }
}

struct ModifierKey: View {
    @EnvironmentObject var model: AppModel
    let symbol: String
    let modifier: Modifiers
    var body: some View {
        Key(symbol, lit: model.armed.contains(modifier)) { model.toggle(modifier) }
    }
}

struct HoldButton: View {
    let title: String
    var onChange: (Bool) -> Void
    @State private var pressed = false

    var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pressed ? Color.accentColor.opacity(0.35) : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !pressed { pressed = true; onChange(true) }
                    }
                    .onEnded { _ in
                        pressed = false; onChange(false)
                    }
            )
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: RemoteClient
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var passwordSaved = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Computers") {
                    ForEach(model.computers) { computer in
                        Button {
                            model.select(computer.id)
                        } label: {
                            HStack {
                                Image(systemName: computer.info.os == .windows ? "pc" : "desktopcomputer")
                                Text(computer.name).foregroundStyle(.primary)
                                Spacer()
                                if computer.id == model.currentID { Image(systemName: "checkmark") }
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { model.forget(computer.id) }
                        }
                    }
                    Button {
                        dismiss()
                        model.addingComputer = true
                    } label: { Label("Add a computer", systemImage: "plus") }
                }
                Section(model.isWindows ? "This PC" : "This Mac") {
                    LabeledContent("Name", value: model.pairing?.name ?? "—")
                    LabeledContent("Status", value: statusText)
                    if let ms = client.latencyMs { LabeledContent("Round trip", value: "\(ms) ms") }
                    if let info = client.serverInfo {
                        Picker("Display", selection: Binding(get: { info.activeDisplayID },
                                                             set: { client.send(.selectDisplay(id: $0)) })) {
                            ForEach(info.displays) { Text($0.name).tag($0.id) }
                        }
                        Picker("Quality", selection: Binding(get: { info.quality },
                                                             set: { client.send(.setQuality(quality: $0)) })) {
                            ForEach(StreamQuality.allCases) { Text($0.label).tag($0) }
                        }
                    }
                }
                Section("Controls") {
                    VStack(alignment: .leading) {
                        Text("Pointer speed")
                        Slider(value: $model.sensitivity, in: 0.4...2.5)
                    }
                    Toggle("Use the screen as a trackpad", isOn: $model.screenAsTrackpad)
                }
                if !model.isWindows { unlockSection }
                Section {
                    Button(model.isWindows ? "Forget this PC" : "Forget this Mac", role: .destructive) {
                        dismiss()
                        if let id = model.currentID { model.forget(id) }
                    }
                } footer: {
                    Text("To fully revoke this phone, also remove it under Paired devices on the computer.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                if let id = model.pairing?.id { passwordSaved = UnlockPasswordStore.hasPassword(account: id) }
            }
        }
    }

    private var unlockSection: some View {
        Section {
            SecureField("Mac login password", text: $password)
                .textContentType(.password)
            Button(passwordSaved ? "Replace saved password" : "Save password") {
                guard let id = model.pairing?.id, !password.isEmpty else { return }
                passwordSaved = UnlockPasswordStore.save(password, account: id)
                password = ""
            }
            .disabled(password.isEmpty)
            if passwordSaved {
                Button("Remove saved password", role: .destructive) {
                    if let id = model.pairing?.id { UnlockPasswordStore.delete(account: id) }
                    passwordSaved = false
                }
            }
        } header: {
            Text("Unlock")
        } footer: {
            Text("Stored only on this device, released by Face ID, and sent only to your Mac over the encrypted connection. Unlock works when you're already logged in, not after a restart.")
        }
    }

    private var statusText: String {
        switch client.status {
        case .idle: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .failed: return "Can't connect"
        }
    }
}
