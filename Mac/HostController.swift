import AppKit
import Combine

import CryptoKit

/// Owns the Mac side: identity key, paired devices, listener, capture, input and power.
/// Published state is changed on the main thread; input and power run on the server queue.
final class HostController: ObservableObject {
    @Published var isSharing = false
    @Published private(set) var connectedDevice: String?
    @Published private(set) var pairedDevices: [PairedDevice] = []
    /// While non-nil, the QR code is shown and one new device may pair.
    @Published private(set) var pairingExpires: Date?
    @Published private(set) var screenRecordingAllowed = Permissions.screenRecording
    @Published private(set) var accessibilityAllowed = Permissions.accessibility
    @Published private(set) var displays: [DisplayInfo] = Displays.list()
    @Published private(set) var addresses: [NetworkAddress] = NetworkInfo.addresses()
    @Published private(set) var pairing: PairingInfo?
    @Published private(set) var pairingQR: CGImage?
    @Published var statusMessage: String?

    @Published var selectedDisplayID: UInt32 {
        didSet {
            defaults.set(Int(selectedDisplayID), forKey: "displayID")
            server.queue.async { [injector, selectedDisplayID] in injector.displayID = selectedDisplayID }
            restartStreamIfConnected()
        }
    }
    @Published var quality: StreamQuality {
        didSet { defaults.set(quality.rawValue, forKey: "quality"); restartStreamIfConnected() }
    }
    @Published var allowRemoteInput: Bool {
        didSet {
            defaults.set(allowRemoteInput, forKey: "allowInput")
            server.queue.async { [injector, allowRemoteInput] in
                injector.enabled = allowRemoteInput
                if !allowRemoteInput { injector.releaseAll() }
            }
            sendServerInfo()
        }
    }
    /// Listen only on the Tailscale address, and don't advertise on the local network.
    @Published var tailscaleOnly: Bool {
        didSet { defaults.set(tailscaleOnly, forKey: "tailscaleOnly"); if isSharing { stopSharing(); startSharing() } }
    }
    /// Copy on the Mac, paste on the phone (and back).
    @Published var syncClipboard: Bool {
        didSet { defaults.set(syncClipboard, forKey: "syncClipboard") }
    }
    @Published var keepAwake: Bool {
        didSet { defaults.set(keepAwake, forKey: "keepAwake"); power.setKeepAwake(keepAwake && isSharing) }
    }

    private let defaults = UserDefaults.standard
    private let devices = PairedDeviceStore()
    private let pairingWindow = PairingWindow()
    private lazy var server = HostServer(identity: identity, devices: devices, pairing: pairingWindow)
    private let streamer = ScreenStreamer()
    private let injector = InputInjector()
    private let power = PowerManager()
    private let identity = IdentityHolder(HostIdentity.loadOrCreate())
    private var timer: Timer?
    private var clipboardTimer: Timer?
    /// Files from the phone land in ~/Downloads/Deskport. Server queue only.
    private lazy var files: FileReceiver = {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        let receiver = FileReceiver(folder: downloads.appendingPathComponent("Deskport")) { [server] result in
            server.send(.fileResult, json: result)
        }
        receiver.onSaved = { [weak self] url in
            Task { @MainActor in
                let device = self?.connectedDevice ?? "iPhone"
                Notifier.post("Received \(url.lastPathComponent)", "From \(device). Saved in Downloads › Deskport.")
            }
        }
        return receiver
    }()
    /// Files going to the phone, by transfer id (main thread).
    private var outgoing: [UInt32: FileSender] = [:]
    @Published private(set) var sendingFile: String?
    /// The phone draws the pointer itself: leave it out of the video and send its position and image.
    private var localCursor = false
    /// The phone plays the Mac's sound (ScreenCaptureKit audio capture is on).
    private var audio = false
    private var cursorTimer: DispatchSourceTimer?      // on server.queue
    private var cursorShapeTimer: Timer?
    private var lastCursor: CursorPosition?
    private var lastCursorImage: Int?
    private var clipboardChangeCount = NSPasteboard.general.changeCount
    let computerName = Host.current().localizedName ?? "Mac"
    let port = Deskport.defaultPort
    static let pairingDuration: TimeInterval = 120

    init() {
        Notifier.requestPermission()
        let savedDisplay = UInt32(defaults.integer(forKey: "displayID"))
        selectedDisplayID = Displays.list().contains { $0.id == savedDisplay } ? savedDisplay : CGMainDisplayID()
        quality = StreamQuality(rawValue: defaults.string(forKey: "quality") ?? "") ?? .balanced
        allowRemoteInput = defaults.object(forKey: "allowInput") as? Bool ?? true
        keepAwake = defaults.object(forKey: "keepAwake") as? Bool ?? true
        tailscaleOnly = defaults.object(forKey: "tailscaleOnly") as? Bool ?? false
        syncClipboard = defaults.object(forKey: "syncClipboard") as? Bool ?? true
        pairedDevices = devices.all

        injector.displayID = selectedDisplayID
        injector.enabled = allowRemoteInput
        wireUp()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollClipboard() }
        }
        if defaults.object(forKey: "sharing") as? Bool ?? true { startSharing() }
    }

    // MARK: Sharing

    func startSharing() {
        do {
            var only: String?
            if tailscaleOnly {
                guard let ts = NetworkInfo.addresses().first(where: \.isTailscale) else {
                    statusMessage = "Tailscale-only is on, but Tailscale isn't connected."
                    return
                }
                only = ts.ip
            }
            try server.start(port: port, serviceName: computerName, onlyAddress: only)
            isSharing = true
            statusMessage = nil
            defaults.set(true, forKey: "sharing")
            power.setKeepAwake(keepAwake)
        } catch {
            statusMessage = "Could not listen on port \(port): \(error.localizedDescription)"
        }
    }

    func stopSharing() {
        server.stop()
        isSharing = false
        defaults.set(false, forKey: "sharing")
        power.setKeepAwake(false)
        Task { @MainActor in await streamer.stop() }
    }

    // MARK: Pairing and devices

    /// Shows a QR code for 2 minutes. The code works once.
    func openPairing() {
        if !isSharing { startSharing() }
        let token = pairingWindow.open(for: Self.pairingDuration)
        pairingExpires = pairingWindow.expires
        pairing = PairingInfo(id: HandshakeMath.deviceID(publicKey), name: computerName, os: .macos, port: port,
                              hostKey: publicKey.base64EncodedString(), token: token.base64EncodedString(), hosts: [])
        rebuildQR()
    }

    func closePairing() {
        pairingWindow.close()
        pairingExpires = nil
        pairing = nil
        pairingQR = nil
    }

    func removeDevice(_ device: PairedDevice) {
        devices.remove(id: device.id)
        pairedDevices = devices.all
        server.disconnect(deviceID: device.id)
    }

    /// New identity key: forgets every device; each must pair again.
    func resetIdentity() {
        let key = HostIdentity.reset()
        identity.current = key
        devices.removeAll()
        pairedDevices = []
        closePairing()
        server.disconnect(deviceID: nil)
    }

    private var publicKey: Data {
        identity.current.publicKey.x963Representation
    }

    func copyPairingLink() {
        guard let url = pairing?.url() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func requestScreenRecording() { Permissions.requestScreenRecording() }
    func requestAccessibility() { Permissions.requestAccessibility() }

    // MARK: Local cursor

    private func setLocalCursor(_ enabled: Bool) {
        localCursor = enabled
        cursorShapeTimer?.invalidate()
        cursorShapeTimer = nil
        lastCursorImage = nil
        server.queue.async { [weak self] in
            guard let self else { return }
            self.cursorTimer?.cancel()
            self.cursorTimer = nil
            self.lastCursor = nil
            guard enabled else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.server.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.sampleCursor() }
            timer.resume()
            self.cursorTimer = timer
        }
        if enabled {
            sendCursorShapeIfChanged()
            cursorShapeTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.sendCursorShapeIfChanged() }
            }
        }
        if connectedDevice != nil { startStream() }
    }

    /// Server queue, ~60 Hz. Global coordinates are top-left based, like CGDisplayBounds.
    private func sampleCursor() {
        guard let location = CGEvent(source: nil)?.location else { return }
        let bounds = CGDisplayBounds(injector.displayID)
        guard bounds.width > 0, bounds.height > 0 else { return }
        let position = CursorPosition(
            x: ((location.x - bounds.minX) / bounds.width * 100_000).rounded() / 100_000,
            y: ((location.y - bounds.minY) / bounds.height * 100_000).rounded() / 100_000,
            visible: bounds.contains(location),
            w: bounds.width, h: bounds.height)
        guard position != lastCursor else { return }
        lastCursor = position
        server.send(.cursor, json: position)
    }

    /// Main thread. The system cursor's image (arrow, I-beam, hand…) whenever it changes.
    private func sendCursorShapeIfChanged() {
        guard localCursor, connectedDevice != nil, let cursor = NSCursor.currentSystem,
              let tiff = cursor.image.tiffRepresentation else { return }
        let fingerprint = tiff.hashValue ^ Int(cursor.hotSpot.x * 1000) ^ Int(cursor.hotSpot.y)
        guard fingerprint != lastCursorImage,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        lastCursorImage = fingerprint
        let size = cursor.image.size
        server.send(.cursorShape, json: CursorShape(png: png.base64EncodedString(), width: size.width, height: size.height,
                                                    hotX: cursor.hotSpot.x, hotY: cursor.hotSpot.y))
    }

    // MARK: Files

    /// Pick files and send them to the connected phone.
    func chooseFilesToSend() {
        guard connectedDevice != nil else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Send"
        panel.message = "Send to \(connectedDevice ?? "iPhone")"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(sendFile)
    }

    private func sendFile(_ url: URL) {
        let server = self.server
        var sender: FileSender!
        sender = FileSender.send(url, send: { server.send($0, $1) },
                                 pending: { server.queue.sync { server.pendingSends } },
                                 progress: { [weak self] sent, total in
                                     self?.sendingFile = "\(sender.name) — \(total > 0 ? Int(Double(sent) / Double(total) * 100) : 100)%"
                                 },
                                 done: { [weak self] error in self?.fileDone(sender.id, error) })
        outgoing[sender.id] = sender
    }

    private func fileDone(_ id: UInt32, _ error: String?) {
        guard let sender = outgoing.removeValue(forKey: id) else { return }
        if outgoing.isEmpty { sendingFile = nil }
        if let error { Notifier.post("Couldn't send \(sender.name)", error) }
    }

    private func cancelOutgoingFiles() {
        outgoing.values.forEach { $0.cancel() }
        outgoing.removeAll()
        sendingFile = nil
    }

    // MARK: Clipboard

    /// Main thread. Sends the Mac's clipboard text to the phone whenever it changes.
    private func pollClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != clipboardChangeCount else { return }
        clipboardChangeCount = pasteboard.changeCount
        guard syncClipboard, connectedDevice != nil,
              let text = pasteboard.string(forType: .string), !text.isEmpty,
              text.utf16.count <= Deskport.maxClipboardChars else { return }
        server.send(.clipboard, json: ClipboardMessage(text: text))
    }

    /// Any thread. The phone's clipboard: put it on the Mac's, and paste it if asked.
    private func receiveClipboard(_ message: ClipboardMessage) {
        guard !message.text.isEmpty, message.text.utf16.count <= Deskport.maxClipboardChars else { return }
        Task { @MainActor in
            guard self.syncClipboard else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(message.text, forType: .string)
            self.clipboardChangeCount = pasteboard.changeCount   // don't echo it back
            if message.paste {
                self.server.queue.async { [injector] in
                    if injector.enabled { injector.keyPress(MacKey.v, modifiers: .command) }
                }
            }
        }
    }

    // MARK: Private

    private func refresh() {
        screenRecordingAllowed = Permissions.screenRecording
        accessibilityAllowed = Permissions.accessibility
        let newDisplays = Displays.list()
        if newDisplays != displays { displays = newDisplays; sendServerInfo() }
        if let expires = pairingExpires, (expires <= Date() || !pairingWindow.isOpen) { closePairing() }
        let newAddresses = NetworkInfo.addresses()
        if newAddresses != addresses {
            addresses = newAddresses
            if pairing != nil { rebuildQR() }
            sendServerInfo()   // the phone saves new addresses (e.g. Tailscale just connected)
        }
    }

    private func rebuildQR() {
        guard var info = pairing else { return }
        info.hosts = (tailscaleOnly ? addresses.filter(\.isTailscale) : addresses).map(\.ip)
        pairing = info
        pairingQR = info.url().flatMap { QRCode.image(for: $0.absoluteString) }
    }

    private func wireUp() {
        server.onClientChange = { [weak self] device, newlyPaired in
            guard let self else { return }
            self.injector.releaseAll()   // on server queue
            self.files.cancelAll()
            Task { @MainActor in
                self.connectedDevice = nil
                if self.localCursor { self.setLocalCursor(false) }   // each phone opts in again
                self.audio = false
                self.unfitDisplay()
                self.cancelOutgoingFiles()
                self.connectedDevice = device?.name
                if newlyPaired { self.closePairing(); self.pairedDevices = self.devices.all }
                if let device {
                    Notifier.connected(device.name)
                    self.sendServerInfo()
                    self.startStream()
                } else {
                    await self.streamer.stop()
                }
            }
        }
        server.onListenerState = { [weak self] error in
            Task { @MainActor in self?.statusMessage = error.map { "Listener: \($0)" } }
        }
        server.onMessage = { [weak self] kind, data in
            self?.handle(kind, data)   // on server queue
        }

        streamer.onFormat = { [server] data in server.send(.videoFormat, data) }
        streamer.onFrame = { [server] data in server.send(.videoFrame, data) }
        streamer.onAudio = { [server] data in server.send(.audio, data) }
        streamer.shouldDropFrame = { [server] in server.pendingSends > 2 }
        streamer.onStopped = { [weak self] message in
            Task { @MainActor in self?.statusMessage = "Capture stopped: \(message)" }
        }
    }

    /// Runs on the server queue.
    private func handle(_ kind: MessageKind, _ data: Data) {
        switch kind {
        case .input:
            if let event = JSON.decode(InputEvent.self, data) { injector.handle(event) }
        case .control:
            guard let command = JSON.decode(ControlCommand.self, data) else { return }
            handle(command)
        case .ping:
            server.send(.pong, data)
        case .clipboard:
            if let message = JSON.decode(ClipboardMessage.self, data) { receiveClipboard(message) }
        case .fileOffer, .fileChunk, .fileEnd:
            files.handle(kind, data)
        case .fileResult:
            if let result = JSON.decode(FileResult.self, data) {
                Task { @MainActor in self.fileDone(result.id, result.ok ? nil : result.message ?? "The iPhone couldn't save it.") }
            }
        default:
            break
        }
    }

    private func handle(_ command: ControlCommand) {
        switch command {
        case .selectDisplay(let id):
            Task { @MainActor in if self.displays.contains(where: { $0.id == id }) { self.selectedDisplayID = id } }
        case .setQuality(let q):
            Task { @MainActor in self.quality = q }
        case .requestKeyframe:
            Task { @MainActor in self.startStream() }
        case .sleepDisplay:
            power.sleepDisplay()
        case .wake:
            power.wake()
        case .lock:
            if injector.enabled { power.lock(using: injector) }
        case .unlock(let password):
            if injector.enabled { power.unlock(password: password, using: injector, on: server.queue) }
        case .localCursor(let enabled):
            Task { @MainActor in self.setLocalCursor(enabled) }
        case .audio(let enabled):
            Task { @MainActor in
                guard self.audio != enabled else { return }
                self.audio = enabled
                if self.connectedDevice != nil { self.startStream() }
            }
        case .fitDisplay(let enabled, let longSide):
            Task { @MainActor in
                if enabled { self.fitDisplay(phoneLongSide: longSide) } else { self.unfitDisplay(restart: true) }
            }
        }
    }

    // MARK: Phone-sized resolution (opt-in from the phone)

    private var displayFitted = false

    private func fitDisplay(phoneLongSide: Int) {
        guard connectedDevice != nil else { return }
        if displayFitted { DisplayFitter.restore() }   // a different phone size: start from the real mode
        guard let size = DisplayFitter.fit(displayID: selectedDisplayID, phoneLongSide: phoneLongSide) else {
            if displayFitted { displayFitted = false; restartAfterModeChange() }
            return
        }
        displayFitted = true
        Notifier.post("Resolution changed for \(connectedDevice ?? "your iPhone")",
                      "Now \(size.width) × \(size.height). It switches back when the phone disconnects.")
        restartAfterModeChange()
    }

    private func unfitDisplay(restart: Bool = false) {
        guard displayFitted else { return }
        displayFitted = false
        DisplayFitter.restore()
        if restart { restartAfterModeChange() }
    }

    /// The capture has to start again at the new size; give the display a moment to settle first.
    private func restartAfterModeChange() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            self.restartStreamIfConnected()
        }
    }

    private func sendServerInfo() {
        guard connectedDevice != nil else { return }
        let info = ServerInfo(macName: computerName, os: .macos, displays: displays, activeDisplayID: selectedDisplayID,
                              inputAllowed: allowRemoteInput && accessibilityAllowed, quality: quality,
                              hosts: (tailscaleOnly ? addresses.filter(\.isTailscale) : addresses).map(\.ip),
                              macs: NetworkInfo.hardwareAddresses())
        server.send(.serverInfo, json: info)
    }

    private func restartStreamIfConnected() {
        sendServerInfo()
        if connectedDevice != nil { startStream() }
    }

    /// (Re)starting the capture always begins with a keyframe, so this also serves keyframe requests.
    private func startStream() {
        guard screenRecordingAllowed else {
            statusMessage = "Allow Screen Recording to share the screen."
            return
        }
        let display = selectedDisplayID
        let quality = self.quality
        Task { @MainActor in
            do {
                try await streamer.start(displayID: display, quality: quality, showsCursor: !localCursor, captureAudio: audio)
                statusMessage = nil
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}
