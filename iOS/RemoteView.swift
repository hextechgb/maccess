import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The remote. Picks a layout from the space it has:
/// - iPhone Duo partly folded flat-side-down (tabletop): screen on top, keyboard + trackpad deck below, like a laptop.
/// - iPhone Duo held like a book: screen on one side of the fold, controls on the other.
/// - Laptop mode "Always" on a big screen (iPad, Duo opened flat): same deck without the fold.
/// - Otherwise portrait (screen over controls; fill and full-screen options) or landscape (full screen, floating toolbar).
struct RemoteView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var client: RemoteClient
    @State private var showDictation = false
    @State private var showSettings = false
    @State private var notice: String?
    /// Portrait only: screen fills the whole display. Landscape is always full screen.
    @State private var fullScreen = false
    /// The chip row shows F1-F12 and navigation keys instead of shortcuts.
    @State private var showFunctionKeys = false
    @State private var showFileImporter = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    /// Portrait: a taller screen that fills its frame (sides cropped, swipe to pan).
    @AppStorage("screenFill") private var screenFill = false
    /// Landscape full screen: fill the phone edge to edge (top and bottom cropped, swipe to pan) or fit with bars.
    @AppStorage("screenFillLandscape") private var screenFillLandscape = false
    /// Full screen: toolbar tucked away to a small tab at the edge. Remembered between sessions.
    @AppStorage("toolbarHidden") private var toolbarHidden = false
    /// Full screen: one floating orb that opens the command panel (on), or the classic button bar (off).
    @AppStorage("floatingMenu") private var floatingMenu = true
    /// fps / ms / Mb/s readout over the stream.
    @AppStorage("showStats") private var showStats = false
    @State private var panelOpen = false
    /// On-screen keyboard height (0 when hidden), from the system's keyboard notifications.
    @State private var keyboardHeight: CGFloat = 0

    private enum Layout: Equatable {
        /// Portrait with the on-screen keyboard up: the screen moves above it.
        case typing
        case portrait, full(landscape: Bool)
        case laptop(fold: CGRect?)
        case book(fold: CGRect)
    }

    var body: some View {
        GeometryReader { geo in
            let current = layout(for: geo)
            Group {
                switch current {
                case .laptop(let fold):
                    laptop(size: geo.size, fold: fold)
                case .book(let fold):
                    HStack(spacing: 0) {
                        screen(cornerRadius: 18).padding(10).frame(width: max(fold.minX, 0))
                        Color.clear.frame(width: fold.width)
                        controls(compact: false).frame(width: max(geo.size.width - fold.maxX, 0))
                    }
                case .full(let landscape):
                    fullScreenView(landscape: landscape)
                case .typing:
                    typingView(bottomInset: geo.safeAreaInsets.bottom)
                case .portrait:
                    VStack(spacing: 0) {
                        Group {
                            if screenFill {
                                screen(cornerRadius: 18, fill: true)
                                    .frame(height: geo.size.height * 0.5)
                            } else {
                                screen(cornerRadius: 18)
                                    .aspectRatio(client.videoSize.width > 0 ? client.videoSize.width / client.videoSize.height : 16 / 10,
                                                 contentMode: .fit)
                                    .frame(maxHeight: geo.size.height * 0.5)
                            }
                        }
                        .overlay(alignment: .topTrailing) { screenButtons }
                        .padding(.horizontal, 6)
                        controls(compact: false)
                    }
                }
            }
            .animation(.smooth(duration: 0.35), value: current)
            .onAppear { client.setScreenLongSide(Int(max(geo.size.width, geo.size.height))) }
            .onChange(of: max(geo.size.width, geo.size.height)) { _, side in client.setScreenLongSide(Int(side)) }
        }
        // Lay out against the whole display: the keyboard is handled explicitly (typingView), so it
        // can't shrink the space and flip a tall-but-wide display (iPhone Duo open) into landscape.
        .ignoresSafeArea(.keyboard)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = (note.object as? UIScreen)?.bounds ?? CGRect(x: 0, y: 0, width: frame.width, height: frame.maxY)
            withAnimation(.smooth(duration: 0.25)) { keyboardHeight = max(0, screen.maxY - frame.minY) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.smooth(duration: 0.25)) { keyboardHeight = 0 }
        }
        // The status bar is a black strip over a remote screen: give its space to the picture.
        .statusBarHidden(true)
        .environment(\.trackpadOptions, model.trackpadOptions)
        .background(RemoteBackdrop())
        .overlay(alignment: .top) {
            if let transfer = model.transfer {
                transferBanner(transfer)
            } else if let toast = model.toast {
                Label(toast, systemImage: model.toastIcon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassSurface(Capsule())
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.smooth(duration: 0.3), value: model.toast)
        .animation(.smooth(duration: 0.3), value: model.transfer == nil)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.sendFiles(urls) }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 20,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { model.sendFiles(await PhotoExport.files(for: items)) }
        }
        .preferredColorScheme(.dark)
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

    private func layout(for geo: GeometryProxy) -> Layout {
        let size = geo.size
        if model.laptopMode != .off {
            switch geo.foldPosture {
            case .tabletop(let fold): return .laptop(fold: fold)
            case .book(let fold): return .book(fold: fold)
            case .none: break
            }
            // Big enough for a real keyboard: iPad, or the Duo opened flat.
            if model.laptopMode == .always, size.width >= 600, size.height >= 600 { return .laptop(fold: nil) }
        }
        if size.width > size.height { return .full(landscape: true) }
        // A hardware keyboard leaves at most a small shortcut bar: only a real on-screen keyboard counts.
        if keyboardHeight > 120 { return .typing }
        return fullScreen ? .full(landscape: false) : .portrait
    }

    // MARK: Typing (portrait, keyboard up)

    /// Screen as large as fits above the keyboard, with modifiers and shortcuts right on top of the keys.
    /// The trackpad would be under the keyboard anyway; touching the screen still clicks and drags.
    private func typingView(bottomInset: CGFloat) -> some View {
        VStack(spacing: 8) {
            screen(cornerRadius: 18)
                .aspectRatio(client.videoSize.width > 0 ? client.videoSize.width / client.videoSize.height : 16 / 10,
                             contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 6)
            HStack(spacing: 8) {
                ModifierSegment(compact: true)
                Spacer(minLength: 0)
                CircleKey(systemImage: "keyboard.chevron.compact.down", lit: true, size: 38, label: "Hide keyboard") {
                    model.showSoftKeyboard = false
                }
            }
            .padding(.horizontal, 12)
            shortcuts
                .padding(.horizontal, 12)
        }
        .padding(.top, 4)
        .padding(.bottom, max(keyboardHeight - bottomInset, 0) + 8)
    }

    // MARK: Full screen

    /// The computer's screen edge to edge, with a small floating toolbar: on the side in landscape
    /// (over the black bars, clear of the taskbar), at the bottom in portrait.
    private func fullScreenView(landscape: Bool) -> some View {
        ZStack(alignment: landscape ? .trailing : .bottom) {
            screen(cornerRadius: 0, fill: landscape ? screenFillLandscape : screenFill)
                .ignoresSafeArea()
            if floatingMenu {
                CommandOrb(client: client, isOpen: $panelOpen, landscape: landscape) {
                    commandPanel(landscape: landscape)
                }
            } else if toolbarHidden {
                // A faint tab at the edge: tap to bring the toolbar back.
                Button { withAnimation(.smooth) { toolbarHidden = false } } label: {
                    Image(systemName: landscape ? "chevron.compact.left" : "chevron.compact.up")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: landscape ? 22 : 56, height: landscape ? 56 : 22)
                        .glassSurface(Capsule())
                }
                .accessibilityLabel(Text("Show toolbar"))
                .padding(landscape ? .trailing : .bottom, 2)
                .transition(.opacity)
            } else {
                GlassGroup(spacing: 14) {
                    if landscape {
                        VStack(spacing: 10) { floatingButtons(landscape: true) }
                    } else {
                        HStack(spacing: 10) { floatingButtons(landscape: false) }
                    }
                }
                .padding(landscape ? .trailing : .bottom, 10)
                .transition(.move(edge: landscape ? .trailing : .bottom).combined(with: .opacity))
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }

    @ViewBuilder private func floatingButtons(landscape: Bool) -> some View {
        let size: CGFloat = 36
        CircleKey(systemImage: model.showSoftKeyboard ? "keyboard.chevron.compact.down" : "keyboard",
                  lit: model.showSoftKeyboard, size: size, label: "Keyboard") {
            model.showSoftKeyboard.toggle()
            model.keyCaptureActive = true
        }
        CircleKey(systemImage: "hand.point.up.left", lit: model.screenAsTrackpad, size: size,
                  label: model.screenAsTrackpad ? "Touch the screen directly" : "Use the screen as a trackpad") {
            model.screenAsTrackpad.toggle()
        }
        shortcutMenu(size: size)
        pasteOnComputerButton
        CircleKey(systemImage: "pip.enter", size: size, label: "Picture in Picture") { model.pip.toggle() }
        fitFillButton(landscape: landscape, size: size)
        filesMenu(size: size)
        CircleKey(systemImage: "gearshape", size: size, label: "Settings") { showSettings = true }
        if !landscape {
            CircleKey(systemImage: "arrow.down.right.and.arrow.up.left", size: size, label: "Exit full screen") {
                fullScreen = false
            }
        }
        CircleKey(systemImage: landscape ? "chevron.right" : "chevron.down", size: size, label: "Hide toolbar") {
            model.showSoftKeyboard = false
            withAnimation(.smooth) { toolbarHidden = true }
        }
    }

    /// One tap between seeing the whole screen (black bars) and filling the phone (edges cropped, swipe to pan).
    private func fitFillButton(landscape: Bool, size: CGFloat) -> some View {
        let filled = landscape ? screenFillLandscape : screenFill
        return CircleKey(systemImage: filled ? "aspectratio.fill" : "aspectratio",
                         lit: filled, size: size, label: filled ? "Show the whole screen" : "Fill the phone") {
            toggleFill(landscape: landscape)
        }
    }

    private func toggleFill(landscape: Bool) {
        withAnimation(.smooth) { if landscape { screenFillLandscape.toggle() } else { screenFill.toggle() } }
        let filled = landscape ? screenFillLandscape : screenFill
        model.show(toast: filled ? "Filling the phone · swipe to see the edges" : "Showing the whole screen",
                   icon: filled ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left", seconds: 1.6)
    }

    /// Small buttons on the portrait screen: fill/fit and full screen.
    private var screenButtons: some View {
        HStack(spacing: 6) {
            CircleKey(systemImage: screenFill ? "arrow.left.and.right.square" : "rectangle.expand.vertical",
                      size: 30, label: screenFill ? "Fit the whole screen" : "Fill (bigger, swipe to pan)") {
                screenFill.toggle()
            }
            CircleKey(systemImage: "arrow.up.left.and.arrow.down.right", size: 30, label: "Full screen") {
                fullScreen = true
            }
        }
        .padding(8)
    }

    // MARK: Screen

    private func screen(cornerRadius: CGFloat, fill: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            ScreenView(sink: client.video, cursor: client.cursor, videoSize: client.videoSize, fill: fill, naturalScrolling: model.naturalScrolling, followCursor: model.followPointer,
                       send: { model.send($0) }, modifiers: { model.takeModifiers() })
            if model.screenAsTrackpad {
                TrackpadView(sensitivity: model.sensitivity, transparent: true,
                             send: { model.send($0) }, modifiers: { model.takeModifiers() })
            }
            StatusPill(client: client)
                .animation(.smooth, value: client.status)
        }
        .overlay(alignment: .bottomLeading) {
            if showStats { StreamStatsHUD(client: client) }
        }
        .background(Color.black)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
    }

    // MARK: Controls (portrait, landscape, book)

    private func controls(compact: Bool) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ModifierSegment(compact: compact)
                Spacer(minLength: 0)
                if !compact { utilityButtons }
            }
            if compact {
                HStack(spacing: 8) { utilityButtons; Spacer(minLength: 0) }
            }
            shortcuts
            TrackpadPad(sensitivity: model.sensitivity, hint: compact ? nil : "One finger moves · Two scroll · Tap to click",
                        send: { model.send($0) }, modifiers: { model.takeModifiers() })
            ClickBar(height: compact ? 44 : 50) { model.send($0) }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var utilityButtons: some View {
        CircleKey(systemImage: model.showSoftKeyboard ? "keyboard.chevron.compact.down" : "keyboard",
                  lit: model.showSoftKeyboard, label: "Keyboard") {
            model.showSoftKeyboard.toggle()
            model.keyCaptureActive = true
        }
        CircleKey(systemImage: "mic", label: "Dictate") { showDictation = true }
        CircleKey(systemImage: "pip.enter", label: "Picture in Picture") { model.pip.toggle() }
        filesMenu()
        powerMenu
        CircleKey(systemImage: "gearshape", label: "Settings") { showSettings = true }
    }

    /// Send photos or files to the computer; open what it sent.
    private func filesMenu(size: CGFloat = 42) -> some View {
        Menu { fileItems } label: {
            CircleKeyFace(systemImage: "arrow.up.doc", size: size)
        }
        .accessibilityLabel(Text("Send files"))
    }

    @ViewBuilder private var fileItems: some View {
        Button { showPhotoPicker = true } label: { Label("Send Photos & Videos…", systemImage: "photo.on.rectangle") }
        Button { showFileImporter = true } label: { Label("Send Files…", systemImage: "folder") }
        Divider()
        Button { PhotoExport.openReceivedFolder() } label: {
            Label("Files from \(model.isWindows ? "PC" : "Mac")", systemImage: "arrow.down.doc")
        }
    }

    private func transferBanner(_ t: (name: String, progress: Double, incoming: Bool)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: t.incoming ? "arrow.down.doc" : "arrow.up.doc")
            VStack(alignment: .leading, spacing: 4) {
                Text("\(t.incoming ? "Receiving" : "Sending") \(t.name)").lineLimit(1).truncationMode(.middle)
                ProgressView(value: t.progress).tint(.white)
            }
            .frame(maxWidth: 220)
            if !t.incoming {
                Button { model.cancelTransfers() } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel(Text("Cancel"))
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassSurface(Capsule())
        .padding(.top, 6)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var powerMenu: some View {
        Menu { powerItems } label: {
            CircleKeyFace(systemImage: "power")
        }
        .accessibilityLabel(Text("Power"))
    }

    @ViewBuilder private var powerItems: some View {
            if !model.isWindows {
                Button { unlock() } label: { Label("Unlock with Face ID", systemImage: "faceid") }
            }
            Button { client.send(.lock) } label: { Label("Lock", systemImage: "lock") }
            Button { client.send(.wake) } label: { Label("Wake", systemImage: "sun.max") }
            Button { client.send(.sleepDisplay) } label: { Label("Sleep Display", systemImage: "moon") }
            if model.canWakeCurrent {
                Divider()
                Button { model.wakeCurrent() } label: { Label("Wake from Sleep (Wake-on-LAN)", systemImage: "power.dotted") }
            }
    }

    private var shortcuts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                Chip("fn", label: "Function keys", lit: showFunctionKeys) {
                    withAnimation(.snappy(duration: 0.2)) { showFunctionKeys.toggle() }
                }
                if showFunctionKeys {
                    ForEach(functionKeyList, id: \.title) { item in
                        Chip(item.title, label: item.title) { model.press(item.hid, item.modifiers) }
                    }
                } else {
                pasteOnComputerButton
                Chip("esc", label: "Escape") { model.press(HIDKey.escape) }
                ForEach(shortcutList, id: \.title) { item in
                    Chip(item.title, label: item.title) { model.press(item.hid, item.modifiers) }
                }
                Chip(systemImage: "arrow.right.to.line", label: "Tab") { model.press(HIDKey.tab) }
                Chip(systemImage: "delete.left", label: "Delete") { model.press(HIDKey.delete) }
                Chip(systemImage: "return", label: "Return") { model.press(HIDKey.returnKey) }
                Chip(systemImage: "arrow.left", label: "Left") { model.press(HIDKey.left) }
                Chip(systemImage: "arrow.up", label: "Up") { model.press(HIDKey.up) }
                Chip(systemImage: "arrow.down", label: "Down") { model.press(HIDKey.down) }
                Chip(systemImage: "arrow.right", label: "Right") { model.press(HIDKey.right) }
                }
            }
            .padding(.vertical, 1)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }

    /// System paste button: reads the iPhone clipboard without the "Allow Paste" prompt.
    private var pasteOnComputerButton: some View {
        PasteButton(payloadType: String.self) { strings in
            let text = strings.joined(separator: "\n")
            DispatchQueue.main.async { model.pasteOnComputer(text) }
        }
        .labelStyle(.iconOnly)
        .buttonBorderShape(.capsule)
        .tint(Color(white: 0.22))
        .accessibilityLabel(Text(model.isWindows ? "Paste on PC" : "Paste on Mac"))
    }

    private struct Shortcut { let title: String; let hid: UInt16; let modifiers: Modifiers }

    /// F1-F12, then the navigation block. Mac has no Print Screen key: ⇧⌘4 takes a screenshot instead.
    private var functionKeyList: [Shortcut] {
        var keys = (0..<12).map { Shortcut(title: "F\($0 + 1)", hid: HIDKey.f1 + UInt16($0), modifiers: []) }
        keys += [
            Shortcut(title: "Home", hid: HIDKey.home, modifiers: []),
            Shortcut(title: "End", hid: HIDKey.end, modifiers: []),
            Shortcut(title: "PgUp", hid: HIDKey.pageUp, modifiers: []),
            Shortcut(title: "PgDn", hid: HIDKey.pageDown, modifiers: []),
            Shortcut(title: "Del ⌦", hid: HIDKey.forwardDelete, modifiers: []),
        ]
        if model.isWindows {
            keys += [
                Shortcut(title: "Ins", hid: HIDKey.insert, modifiers: []),
                Shortcut(title: "PrtSc", hid: HIDKey.printScreen, modifiers: []),
                Shortcut(title: "Snip ⊞⇧S", hid: HIDKey.s, modifiers: [.command, .shift]),
                Shortcut(title: "Ctrl Shift Esc", hid: HIDKey.escape, modifiers: [.control, .shift]),
            ]
        } else {
            keys += [
                Shortcut(title: "Screenshot ⇧⌘4", hid: HIDKey.four, modifiers: [.command, .shift]),
                Shortcut(title: "Force Quit ⌥⌘⎋", hid: HIDKey.escape, modifiers: [.command, .option]),
            ]
        }
        return keys
    }

    private var shortcutList: [Shortcut] {
        if model.isWindows {
            return [
                Shortcut(title: "Ctrl Z", hid: HIDKey.z, modifiers: .control),
                Shortcut(title: "Ctrl Y", hid: HIDKey.y, modifiers: .control),
                Shortcut(title: "Ctrl C", hid: HIDKey.c, modifiers: .control),
                Shortcut(title: "Ctrl V", hid: HIDKey.v, modifiers: .control),
                Shortcut(title: "Ctrl X", hid: HIDKey.x, modifiers: .control),
                Shortcut(title: "Ctrl A", hid: HIDKey.a, modifiers: .control),
                Shortcut(title: "Ctrl S", hid: HIDKey.s, modifiers: .control),
                Shortcut(title: "Ctrl F", hid: HIDKey.f, modifiers: .control),
                Shortcut(title: "Alt ⇥", hid: HIDKey.tab, modifiers: .option),
                Shortcut(title: "Alt F4", hid: 0x3D, modifiers: .option),          // HID F4
                Shortcut(title: "Win S", hid: HIDKey.s, modifiers: .command),      // search
                Shortcut(title: "Win ⇥", hid: HIDKey.tab, modifiers: .command),    // task view
                Shortcut(title: "Win D", hid: HIDKey.d, modifiers: .command),      // desktop
            ]
        }
        return [
            Shortcut(title: "⌘Z", hid: HIDKey.z, modifiers: .command),
            Shortcut(title: "⇧⌘Z", hid: HIDKey.z, modifiers: [.command, .shift]),
            Shortcut(title: "⌘C", hid: HIDKey.c, modifiers: .command),
            Shortcut(title: "⌘V", hid: HIDKey.v, modifiers: .command),
            Shortcut(title: "⌘X", hid: HIDKey.x, modifiers: .command),
            Shortcut(title: "⌘A", hid: HIDKey.a, modifiers: .command),
            Shortcut(title: "⌘S", hid: HIDKey.s, modifiers: .command),
            Shortcut(title: "⌘F", hid: HIDKey.f, modifiers: .command),
            Shortcut(title: "⌘T", hid: HIDKey.t, modifiers: .command),
            Shortcut(title: "⌘W", hid: HIDKey.w, modifiers: .command),
            Shortcut(title: "⌘⇥", hid: HIDKey.tab, modifiers: .command),
            Shortcut(title: "⌘Space", hid: HIDKey.space, modifiers: .command),
            Shortcut(title: "⌃↑", hid: HIDKey.up, modifiers: .control),        // Mission Control
        ]
    }

    // MARK: Laptop deck

    /// Screen above, keyboard and trackpad below, like a MacBook. With a fold, the deck sits
    /// on the lower half and nothing is drawn on the crease.
    private func laptop(size: CGSize, fold: CGRect?) -> some View {
        let screenHeight = fold.map { max($0.minY, 0) } ?? size.height * 0.48
        let gapHeight = fold?.height ?? 0
        let deckHeight = max(size.height - screenHeight - gapHeight, 0)
        return VStack(spacing: 0) {
            screen(cornerRadius: 16)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .frame(height: screenHeight)
            Color.clear.frame(height: gapHeight)
            deck
                .frame(height: deckHeight)
        }
    }

    private var deck: some View {
        GeometryReader { geo in
            let keyboardHeight = geo.size.height * 0.56
            VStack(spacing: 10) {
                LaptopKeyboard()
                    .frame(height: keyboardHeight)
                HStack(alignment: .center, spacing: 12) {
                    VStack(spacing: 10) {
                        CircleKey(systemImage: "mic", size: 38, label: "Dictate") { showDictation = true }
                        CircleKey(systemImage: "gearshape", size: 38, label: "Settings") { showSettings = true }
                    }
                    TrackpadPad(sensitivity: model.sensitivity, cornerRadius: 16, hint: nil,
                                send: { model.send($0) }, modifiers: { model.takeModifiers() })
                        .frame(width: geo.size.width * 0.46)
                    VStack(spacing: 10) {
                        powerMenu
                        shortcutMenu
                        filesMenu(size: 38)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
    }

    /// The shortcut row, folded into a menu for the deck.
    private var shortcutMenu: some View { shortcutMenu(size: 38) }

    private func shortcutMenu(size: CGFloat) -> some View {
        Menu { shortcutItems } label: {
            CircleKeyFace(systemImage: model.isWindows ? "keyboard.badge.ellipsis" : "command", size: size)
        }
        .accessibilityLabel(Text("Shortcuts"))
    }

    @ViewBuilder private var shortcutItems: some View {
        ForEach(shortcutList, id: \.title) { item in
            Button(item.title) { model.press(item.hid, item.modifiers) }
        }
        Menu("Function Keys") {
            ForEach(functionKeyList, id: \.title) { item in
                Button(item.title) { model.press(item.hid, item.modifiers) }
            }
        }
        Button("Escape") { model.press(HIDKey.escape) }
    }

    // MARK: Command panel (full screen)

    /// Everything the remote can do, in one glass card: opened from the floating orb.
    private func commandPanel(landscape: Bool) -> some View {
        let close = { panelOpen = false }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle()
                    .fill(client.status == .connected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                    .shadow(color: client.status == .connected ? .green : .orange, radius: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.pairing?.name ?? (model.isWindows ? "PC" : "Mac"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(StreamStatsHUD.line(client))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Chrome.secondaryLabel)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                CircleKey(systemImage: "xmark", size: 30, label: "Close menu", action: close)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: landscape ? 7 : 4),
                      spacing: 12) {
                PanelTile("Keyboard", systemImage: model.showSoftKeyboard ? "keyboard.chevron.compact.down" : "keyboard",
                          lit: model.showSoftKeyboard) {
                    model.showSoftKeyboard.toggle()
                    model.keyCaptureActive = true
                    close()
                }
                PanelTile("Trackpad", systemImage: "hand.point.up.left", lit: model.screenAsTrackpad) {
                    model.screenAsTrackpad.toggle()
                }
                PanelTile("Dictate", systemImage: "mic") { close(); showDictation = true }
                VStack(spacing: 5) {
                    pasteOnComputerButton.frame(height: 50)
                    Text("Paste").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Chrome.secondaryLabel)
                }
                .frame(maxWidth: .infinity)
                Menu { shortcutItems } label: {
                    PanelTileFace(title: "Shortcuts", systemImage: model.isWindows ? "keyboard.badge.ellipsis" : "command")
                }
                Menu { fileItems } label: { PanelTileFace(title: "Files", systemImage: "arrow.up.doc") }
                Menu { powerItems } label: { PanelTileFace(title: "Power", systemImage: "power") }
                PanelTile("Sound", systemImage: model.playSound ? "speaker.wave.2.fill" : "speaker.slash",
                          lit: model.playSound) { model.playSound.toggle() }
                PanelTile("PiP", systemImage: "pip.enter") { close(); model.pip.toggle() }
                PanelTile((landscape ? screenFillLandscape : screenFill) ? "Fit" : "Fill",
                          systemImage: (landscape ? screenFillLandscape : screenFill)
                              ? "aspectratio.fill" : "aspectratio",
                          lit: landscape ? screenFillLandscape : screenFill) { toggleFill(landscape: landscape) }
                PanelTile("Stats", systemImage: "chart.bar.xaxis", lit: showStats) { showStats.toggle() }
                PanelTile("Settings", systemImage: "gearshape") { close(); showSettings = true }
                if landscape {
                    PanelTile("Pointer", systemImage: "cursorarrow.motionlines", lit: model.localCursor) {
                        model.localCursor.toggle()
                    }
                } else {
                    PanelTile("Exit Full", systemImage: "arrow.down.right.and.arrow.up.left") {
                        close(); fullScreen = false
                    }
                }
            }

            if let info = client.serverInfo {
                Picker("Quality", selection: Binding(get: { info.quality },
                                                     set: { client.send(.setQuality(quality: $0)) })) {
                    ForEach(StreamQuality.allCases) { q in
                        Text(q == .saver ? "Saver" : q.label).tag(q)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel(Text("Stream quality"))
            }
        }
        .padding(16)
        .glassSurface(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .environment(\.colorScheme, .dark)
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

// MARK: - Settings

struct SettingsView: View {
    @AppStorage("floatingMenu") private var floatingMenu = true
    @AppStorage("showStats") private var showStats = false
    @State private var confirmFit = false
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
                            HStack(spacing: 12) {
                                SettingsIcon(systemImage: computer.info.os == .windows ? "pc" : "laptopcomputer",
                                             color: computer.info.os == .windows ? Color(red: 0, green: 0.4, blue: 0.75) : .gray)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(computer.name).foregroundStyle(.primary)
                                    Text(subtitle(for: computer)).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if computer.id == model.currentID {
                                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { model.forget(computer.id) }
                        }
                    }
                    Button {
                        dismiss()
                        model.addingComputer = true
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemImage: "plus", color: .accentColor)
                            Text("Add a Computer")
                        }
                    }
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
                Section {
                    Toggle("Fit the computer's screen to this phone", isOn: Binding(
                        get: { model.fitDisplay },
                        set: { on in if on { confirmFit = true } else { model.fitDisplay = false } }))
                } footer: {
                    Text("Bigger, easier-to-read text: while this phone is connected, the \(model.isWindows ? "PC" : "Mac") switches to a lower resolution, then switches back when you disconnect.")
                }
                .alert("Change the \(model.isWindows ? "PC" : "Mac")'s resolution?", isPresented: $confirmFit) {
                    Button("Turn On") { model.fitDisplay = true }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Each time this phone connects, the \(model.isWindows ? "PC" : "Mac")'s screen switches to a lower resolution so text is readable here. Anyone at the computer sees it change too. It switches back when you disconnect.")
                }
                Section {
                    VStack(alignment: .leading) {
                        Text("Pointer speed")
                        Slider(value: $model.sensitivity, in: 0.4...2.5)
                    }
                    Toggle("Use the screen as a trackpad", isOn: $model.screenAsTrackpad)
                    Toggle("Natural scrolling", isOn: $model.naturalScrolling)
                    Toggle("Smooth pointer (drawn on iPhone)", isOn: $model.localCursor)
                    Toggle("Play the computer's sound", isOn: $model.playSound)
                    Toggle("Follow the pointer when zoomed in", isOn: $model.followPointer)
                        .disabled(!model.localCursor)
                    Toggle("Floating menu button in full screen", isOn: $floatingMenu)
                    Toggle("Show stream stats (fps, ms, Mb/s)", isOn: $showStats)
                    Toggle("Picture in Picture when leaving the app", isOn: $model.pipWhenLeaving)
                    Picker("Laptop Layout", selection: $model.laptopMode) {
                        ForEach(LaptopMode.allCases) { Text($0.label).tag($0) }
                    }
                } header: {
                    Text("Controls")
                } footer: {
                    Text("Trackpad: two-finger tap right-clicks, three-finger tap middle-clicks, pinch zooms, and a three-finger swipe switches desktops (up: \(model.isWindows ? "Task View" : "Mission Control")). Laptop layout puts the screen on top and a full keyboard and trackpad below. On iPhone Duo it turns on when you fold it partly and stand it up.")
                }
                Section {
                    Toggle(model.isWindows ? "Copy from PC automatically" : "Copy from Mac automatically",
                           isOn: $model.clipboardFromComputer)
                } header: {
                    Text("Clipboard")
                } footer: {
                    Text("Copy on the computer, then paste on this iPhone. To paste the other way, use the paste button in the shortcut row: it puts this iPhone's clipboard on the computer and pastes it.")
                }
                awaySection
                if !model.isWindows { unlockSection }
                subscriptionSection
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

    /// Off-network access goes through Tailscale (free, peer-to-peer, end-to-end encrypted). Deskport adds no
    /// server of its own; the computer reports its Tailscale address, so nothing needs pairing again.
    private var awaySection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(systemImage: "globe", color: model.currentHasTailscale ? .green : .gray)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.currentHasTailscale ? "Ready" : "Not set up")
                    Text(model.currentHasTailscale
                         ? "\(model.pairing?.name ?? "This computer") is on Tailscale."
                         : "Install Tailscale here and on the computer, signed in to the same account.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Link(destination: URL(string: "https://tailscale.com/download/ios")!) {
                Label("Get Tailscale for iPhone", systemImage: "arrow.down.app")
            }
        } header: {
            Text("Away From Home")
        } footer: {
            Text("Keep Tailscale on and Deskport connects from anywhere: cellular, hotel Wi-Fi, work. On the computer, use “Set up away access” in Deskport. No re-pairing needed.")
        }
    }

    @EnvironmentObject private var store: Store
    @State private var showManage = false

    private var subscriptionSection: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(systemImage: "star.fill", color: store.isSubscribed ? .orange : .gray)
                Text(store.isSubscribed ? "Deskport Pro is active" : "No active subscription")
            }
            Button("Manage Subscription") { showManage = true }
            Button("Restore Purchases") { Task { await store.restore() } }
        } header: {
            Text("Subscription")
        } footer: {
            Text("\(store.monthly?.displayPrice ?? "$0.99") a month after a 7-day free trial, or \(store.yearly?.displayPrice ?? "$5.99") a year. Switch plans or cancel anytime in Manage Subscription.")
        }
        .manageSubscriptionsSheet(isPresented: $showManage)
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

    private func subtitle(for computer: SavedComputer) -> String {
        let os = computer.info.os == .windows ? "Windows" : "Mac"
        guard computer.id == model.currentID else { return computer.paired ? os : "\(os) · waiting to pair" }
        return "\(os) · \(statusText)"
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

/// An SF Symbol in a colored rounded square, like the Settings app.
struct SettingsIcon: View {
    let systemImage: String
    let color: Color
    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
