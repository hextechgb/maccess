import SwiftUI
import Combine
import UIKit

@main
struct DeskportApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(store)
                .onOpenURL { url in
                    if let info = PairingInfo.parse(url.absoluteString) { model.pair(with: info) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.resume()
                Task { await store.refresh() }
            case .background:
                // Picture in Picture keeps the stream (and the connection) going outside the app.
                // It may start a moment after the app leaves, so check again shortly.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if UIApplication.shared.applicationState == .background, !model.pip.isActive, !model.pip.isStarting {
                        model.client.disconnect()
                    }
                }
            default: break
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: Store

    var body: some View {
        Group {
            if model.current == nil || model.addingComputer {
                PairingView()   // Pairing is free, so people can see it work before the trial starts.
            } else if !store.isSubscribed && store.loaded {
                PaywallView()
            } else {
                RemoteView(client: model.client)
            }
        }
        .onAppear { model.locked = !store.isSubscribed && store.loaded }
        .onChange(of: store.isSubscribed) { _, _ in model.locked = !store.isSubscribed && store.loaded }
        .onChange(of: store.loaded) { _, _ in model.locked = !store.isSubscribed && store.loaded }
    }
}

/// App-wide state: saved computers, armed modifier keys, control preferences.
final class AppModel: ObservableObject {
    @Published private(set) var computers: [SavedComputer]
    @Published private(set) var currentID: String? { didSet { defaults.set(currentID, forKey: "currentComputer") } }
    /// Showing the pairing screen on top of an existing computer.
    @Published var addingComputer = false
    /// No active subscription or trial: stay disconnected until there is one. Pairing still finishes, so the
    /// computer is remembered and the trial starts on a setup that's known to work.
    var locked = false {
        didSet {
            guard locked != oldValue else { return }
            if locked { if current?.paired == true, !addingComputer { client.disconnect() } } else { resume() }
        }
    }
    /// One-shot modifiers armed from the toolbar; applied to the next key or click.
    @Published var armed: Modifiers = []
    @Published var showSoftKeyboard = false
    @Published var keyCaptureActive = true
    @Published var screenAsTrackpad: Bool { didSet { defaults.set(screenAsTrackpad, forKey: "screenAsTrackpad") } }
    @Published var sensitivity: Double { didSet { defaults.set(sensitivity, forKey: "sensitivity") } }
    /// Keyboard-and-trackpad deck under the screen, like a small laptop.
    @Published var laptopMode: LaptopMode { didSet { defaults.set(laptopMode.rawValue, forKey: "laptopMode") } }
    /// Text copied on the computer lands on the iPhone's clipboard.
    /// Content follows the fingers (iPhone and Mac default). Off: classic Windows wheel direction.
    @Published var naturalScrolling: Bool { didSet { defaults.set(naturalScrolling, forKey: "naturalScrolling") } }
    /// Play the computer's sound on the phone.
    @Published var playSound: Bool {
        didSet { defaults.set(playSound, forKey: "playSound"); client.setAudio(playSound) }
    }
    /// Zoomed into the screen: pan to keep the pointer in view.
    @Published var followPointer: Bool { didSet { defaults.set(followPointer, forKey: "followPointer") } }
    /// Draw the pointer on the phone (instant) instead of in the video (a round trip behind).
    /// Opt-in: the computer switches to a lower, phone-readable resolution while this phone is connected.
    @Published var fitDisplay: Bool {
        didSet { defaults.set(fitDisplay, forKey: "fitDisplay"); client.setFitDisplay(fitDisplay) }
    }
    @Published var localCursor: Bool {
        didSet { defaults.set(localCursor, forKey: "localCursor"); client.setLocalCursor(localCursor) }
    }
    @Published var clipboardFromComputer: Bool { didSet { defaults.set(clipboardFromComputer, forKey: "clipboardFromComputer") } }
    /// A short message floating over the remote ("Copied from PC").
    @Published private(set) var toast: String?
    @Published private(set) var toastIcon = "doc.on.clipboard"
    /// A file going either way: "Sending report.pdf", progress 0…1.
    @Published private(set) var transfer: (name: String, progress: Double, incoming: Bool)?
    private var outgoing: [UInt32: FileSender] = [:]
    private var statusWatch: AnyCancellable?
    private var toastID = UUID()

    let client: RemoteClient
    let pip: PictureInPicture
    /// Leaving the app while connected opens Picture in Picture.
    @Published var pipWhenLeaving: Bool {
        didSet { defaults.set(pipWhenLeaving, forKey: "pipWhenLeaving"); pip.startsAutomatically = pipWhenLeaving }
    }
    private let defaults = UserDefaults.standard

    var current: SavedComputer? { computers.first { $0.id == currentID } }
    /// Kept for views that only need the pairing details.
    var pairing: PairingInfo? { current?.info }
    var hostOS: HostOS { client.serverInfo?.os ?? current?.info.os ?? .macos }
    var isWindows: Bool { hostOS == .windows }

    init() {
        client = RemoteClient(identity: DeviceIdentity.loadOrCreate())
        let pipOnLeave = UserDefaults.standard.object(forKey: "pipWhenLeaving") as? Bool ?? true
        pip = PictureInPicture(layer: client.video.layer)
        pip.startsAutomatically = pipOnLeave
        if pipOnLeave { pip.activateAudioSession() }
        pipWhenLeaving = pipOnLeave
        screenAsTrackpad = defaults.bool(forKey: "screenAsTrackpad")
        sensitivity = defaults.object(forKey: "sensitivity") as? Double ?? 1.0
        laptopMode = LaptopMode(rawValue: defaults.string(forKey: "laptopMode") ?? "") ?? .automatic
        clipboardFromComputer = defaults.object(forKey: "clipboardFromComputer") as? Bool ?? true
        naturalScrolling = defaults.object(forKey: "naturalScrolling") as? Bool ?? true
        localCursor = defaults.object(forKey: "localCursor") as? Bool ?? true
        followPointer = defaults.object(forKey: "followPointer") as? Bool ?? true
        playSound = defaults.bool(forKey: "playSound")
        fitDisplay = defaults.bool(forKey: "fitDisplay")
        computers = ComputerStore.load()
        let saved = defaults.string(forKey: "currentComputer")
        currentID = computers.contains { $0.id == saved } ? saved : computers.first?.id
        client.onPaired = { [weak self] id in self?.markPaired(id) }
        client.onServerInfo = { [weak self] id, info in
            if let hosts = info.hosts { self?.updateHosts(id, hosts) }
            if let macs = info.macs, !macs.isEmpty { self?.updateMacs(id, macs) }
        }
        client.onClipboard = { [weak self] text in self?.receivedClipboard(text) }
        client.onFileProgress = { [weak self] p in
            guard let self, self.outgoing.isEmpty else { return }
            self.transfer = p.received < p.size ? (p.name, p.size > 0 ? Double(p.received) / Double(p.size) : 0, true) : nil
        }
        client.onFileSaved = { [weak self] url in
            if self?.outgoing.isEmpty == true { self?.transfer = nil }
            self?.show(toast: "Saved \(url.lastPathComponent) to Files › Deskport", icon: "arrow.down.doc", seconds: 3)
        }
        statusWatch = client.$status.sink { [weak self] status in
            guard let self, status != .connected else { return }
            if !self.outgoing.isEmpty { self.show(toast: "File transfer stopped: connection lost", icon: "exclamationmark.triangle", seconds: 3) }
            self.cancelTransfers()
        }
        client.onFileResult = { [weak self] result in self?.fileFinished(result.id, error: result.ok ? nil : result.message ?? "Not saved.") }
        pip.onStoppedInBackground = { [weak self] in self?.client.disconnect() }
        client.setLocalCursor(localCursor)
        if playSound { client.setAudio(true) }
        if fitDisplay { client.setFitDisplay(true) }
        if let current { client.connect(to: current) }
    }

    /// A scanned pairing code. Re-pairing a known computer replaces its entry.
    func pair(with info: PairingInfo) {
        let computer = SavedComputer(info: info, paired: false)
        computers.removeAll { $0.id == info.id }
        computers.append(computer)
        ComputerStore.save(computers)
        addingComputer = false
        select(computer.id)
    }

    func select(_ id: String) {
        guard let computer = computers.first(where: { $0.id == id }) else { return }
        if id != currentID { client.disconnect() }
        currentID = id
        armed = []
        client.connect(to: computer)
    }

    func forget(_ id: String) {
        if id == currentID { client.disconnect() }
        computers.removeAll { $0.id == id }
        ComputerStore.save(computers)
        UnlockPasswordStore.delete(account: id)
        if id == currentID {
            currentID = computers.first?.id
            if let current { client.connect(to: current) }
        }
    }

    func resume() {
        if let current, !addingComputer, !locked || !current.paired { client.connect(to: current) }
    }

    private func markPaired(_ id: String) {
        guard let index = computers.firstIndex(where: { $0.id == id }) else { return }
        computers[index].paired = true
        computers[index].info.token = ""
        ComputerStore.save(computers)
        if locked { client.disconnect() }
    }

    /// New addresses first, then older ones (a laptop's address on another network may still be useful).
    private func updateHosts(_ id: String, _ hosts: [String]) {
        guard let index = computers.firstIndex(where: { $0.id == id }) else { return }
        let merged = Array((hosts + computers[index].info.hosts.filter { !hosts.contains($0) }).prefix(8))
        guard merged != computers[index].info.hosts else { return }
        computers[index].info.hosts = merged
        ComputerStore.save(computers)
    }

    private func updateMacs(_ id: String, _ macs: [String]) {
        guard let index = computers.firstIndex(where: { $0.id == id }), computers[index].macs != macs else { return }
        computers[index].macs = macs
        ComputerStore.save(computers)
    }

    /// Wake-on-LAN is possible: the computer told us its adapter addresses on an earlier connection.
    var canWakeCurrent: Bool { !(current?.macs ?? []).isEmpty }

    /// Sends Wake-on-LAN magic packets to the current computer, then reconnects once it has had time to wake.
    func wakeCurrent() {
        guard let current, let macs = current.macs, !macs.isEmpty else { return }
        WakeOnLAN.send(macs: macs, knownHosts: current.info.hosts)
        show(toast: "Waking \(current.name)…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.client.retryNow() }
    }

    /// The current computer has a Tailscale address (100.64.0.0/10), so it can be reached away from home.
    var currentHasTailscale: Bool {
        current?.info.hosts.contains { ip in
            let p = ip.split(separator: ".").compactMap { Int($0) }
            return p.count == 4 && p[0] == 100 && (64...127).contains(p[1])
        } ?? false
    }

    // MARK: Trackpad

    var trackpadOptions: TrackpadOptions {
        TrackpadOptions(naturalScrolling: naturalScrolling) { [weak self] in self?.gesture($0) }
    }

    /// Three-finger swipes, like a Mac trackpad or a Windows precision touchpad.
    func gesture(_ gesture: TrackpadGesture) {
        if isWindows {
            switch gesture {
            case .swipeLeft: press(HIDKey.right, [.control, .command])    // next virtual desktop
            case .swipeRight: press(HIDKey.left, [.control, .command])    // previous virtual desktop
            case .swipeUp: press(HIDKey.tab, .command)                    // Task View
            case .swipeDown: press(HIDKey.d, .command)                    // show desktop
            }
        } else {
            switch gesture {
            case .swipeLeft: press(HIDKey.right, .control)                // next Space
            case .swipeRight: press(HIDKey.left, .control)                // previous Space
            case .swipeUp: press(HIDKey.up, .control)                     // Mission Control
            case .swipeDown: press(HIDKey.down, .control)                 // App Exposé
            }
        }
    }

    // MARK: Clipboard

    private func receivedClipboard(_ text: String) {
        guard clipboardFromComputer else { return }
        UIPasteboard.general.string = text
        show(toast: isWindows ? "Copied from PC" : "Copied from Mac")
    }

    /// Puts the iPhone's clipboard on the computer and pastes it there.
    func pasteOnComputer(_ text: String) {
        guard !text.isEmpty, text.utf16.count <= Deskport.maxClipboardChars else { return }
        client.send(ClipboardMessage(text: text, paste: true))
    }

    func show(toast text: String, icon: String = "doc.on.clipboard", seconds: Double = 1.6) {
        let id = UUID()
        toastID = id
        toast = text
        toastIcon = icon
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.toastID == id { self?.toast = nil }
        }
    }

    // MARK: Files

    /// Send files (from the Files picker or Photos) to the computer, one after another.
    func sendFiles(_ urls: [URL]) {
        guard client.status == .connected else { return show(toast: "Not connected", icon: "exclamationmark.triangle") }
        for url in urls {
            var sender: FileSender!
            sender = FileSender.send(url, send: { [client] in client.sendRaw($0, $1) },
                                     pending: { [client] in client.pendingSends() },
                                     progress: { [weak self] sent, total in
                                         self?.transfer = (sender.name, total > 0 ? Double(sent) / Double(total) : 1, false)
                                     },
                                     done: { [weak self] error in self?.fileFinished(sender.id, error: error) })
            outgoing[sender.id] = sender
        }
    }

    func cancelTransfers() {
        outgoing.values.forEach { $0.cancel() }
        outgoing.removeAll()
        transfer = nil
    }

    private func fileFinished(_ id: UInt32, error: String?) {
        guard let sender = outgoing.removeValue(forKey: id) else { return }
        if outgoing.isEmpty { transfer = nil }
        let computer = isWindows ? "PC" : "Mac"
        if let error {
            show(toast: "\(sender.name): \(error)", icon: "exclamationmark.triangle", seconds: 3)
        } else {
            show(toast: "Sent \(sender.name) to the \(computer)'s Downloads › Deskport", icon: "checkmark.circle", seconds: 3)
        }
    }

    // MARK: Input helpers

    func send(_ event: InputEvent) {
        client.send(event)
        switch event {
        case let .pointerMove(dx, dy): client.cursor.predictMove(dx: dx, dy: dy)
        case let .pointerAbsolute(x, y): client.cursor.predictAbsolute(x: x, y: y)
        default: break
        }
    }

    /// Consumes the armed modifiers (used by clicks).
    func takeModifiers() -> Modifiers {
        let m = armed
        if !m.isEmpty { DispatchQueue.main.async { self.armed = [] } }
        return m
    }

    /// `hid` is a USB HID usage (see HIDKey).
    func press(_ hid: UInt16, _ modifiers: Modifiers = []) {
        client.send(.keyPress(hid: hid, modifiers: modifiers.union(takeModifiers())))
    }

    /// The shortcut modifier: ⌘ on a Mac, Ctrl on Windows.
    var primary: Modifiers { isWindows ? .control : .command }

    func toggle(_ modifier: Modifiers) {
        if armed.contains(modifier) { armed.remove(modifier) } else { armed.insert(modifier) }
    }

    /// Text from the on-screen keyboard. With a modifier armed, a single character becomes a shortcut.
    func typed(_ text: String) {
        if text == "\n" { press(HIDKey.returnKey); return }
        if !armed.isEmpty, text.count == 1, let ch = text.first, let stroke = HIDKey.usKeystroke(for: ch) {
            press(stroke.hid, stroke.shift ? [.shift] : [])
            return
        }
        client.send(.text(string: text))
    }
}

enum LaptopMode: String, CaseIterable, Identifiable {
    /// On iPhone Duo when it's partly folded (tabletop), like a tiny laptop.
    case automatic
    /// Also whenever the screen is big enough (iPad, iPhone Duo opened flat).
    case always
    case off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: return "When Folded"
        case .always: return "Always on Large Screens"
        case .off: return "Off"
        }
    }
}
