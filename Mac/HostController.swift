import AppKit
import Combine

/// Owns the Mac side: pairing secret, listener, capture, input and power.
/// Published state is changed on the main thread; input and power run on the server queue.
final class HostController: ObservableObject {
    @Published var isSharing = false
    @Published private(set) var connectedDevice: String?
    @Published private(set) var screenRecordingAllowed = Permissions.screenRecording
    @Published private(set) var accessibilityAllowed = Permissions.accessibility
    @Published private(set) var displays: [DisplayInfo] = Displays.list()
    @Published private(set) var addresses: [NetworkAddress] = NetworkInfo.addresses()
    @Published private(set) var pairing: PairingInfo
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
    @Published var keepAwake: Bool {
        didSet { defaults.set(keepAwake, forKey: "keepAwake"); power.setKeepAwake(keepAwake && isSharing) }
    }

    private let defaults = UserDefaults.standard
    private let server = HostServer()
    private let streamer = ScreenStreamer()
    private let injector = InputInjector()
    private let power = PowerManager()
    private var psk: Data
    private var timer: Timer?
    private static let pskService = "tether.host.psk"

    init() {
        if let saved = Keychain.get(service: Self.pskService) {
            psk = saved
        } else {
            psk = TetherSecurity.newSecret()
            Keychain.set(psk, service: Self.pskService)
        }
        let hostID: String
        if let id = defaults.string(forKey: "hostID") { hostID = id } else {
            hostID = UUID().uuidString; defaults.set(hostID, forKey: "hostID")
        }
        let name = Host.current().localizedName ?? "Mac"
        pairing = PairingInfo(id: hostID, name: name, port: Tether.defaultPort, psk: psk.base64EncodedString(), hosts: [])

        let savedDisplay = UInt32(defaults.integer(forKey: "displayID"))
        selectedDisplayID = Displays.list().contains { $0.id == savedDisplay } ? savedDisplay : CGMainDisplayID()
        quality = StreamQuality(rawValue: defaults.string(forKey: "quality") ?? "") ?? .balanced
        allowRemoteInput = defaults.object(forKey: "allowInput") as? Bool ?? true
        keepAwake = defaults.object(forKey: "keepAwake") as? Bool ?? true

        injector.displayID = selectedDisplayID
        injector.enabled = allowRemoteInput
        wireUp()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        if defaults.object(forKey: "sharing") as? Bool ?? true { startSharing() }
    }

    // MARK: Sharing

    func startSharing() {
        do {
            try server.start(psk: psk, port: pairing.port, serviceName: pairing.name)
            isSharing = true
            statusMessage = nil
            defaults.set(true, forKey: "sharing")
            power.setKeepAwake(keepAwake)
        } catch {
            statusMessage = "Could not listen on port \(pairing.port): \(error.localizedDescription)"
        }
    }

    func stopSharing() {
        server.stop()
        isSharing = false
        defaults.set(false, forKey: "sharing")
        power.setKeepAwake(false)
        Task { @MainActor in await streamer.stop() }
    }

    /// New secret: every paired device must scan again.
    func resetPairing() {
        psk = TetherSecurity.newSecret()
        Keychain.set(psk, service: Self.pskService)
        pairing.psk = psk.base64EncodedString()
        rebuildQR()
        if isSharing { stopSharing(); startSharing() }
    }

    func copyPairingLink() {
        guard let url = pairing.url() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func requestScreenRecording() { Permissions.requestScreenRecording() }
    func requestAccessibility() { Permissions.requestAccessibility() }

    // MARK: Private

    private func refresh() {
        screenRecordingAllowed = Permissions.screenRecording
        accessibilityAllowed = Permissions.accessibility
        let newDisplays = Displays.list()
        if newDisplays != displays { displays = newDisplays; sendServerInfo() }
        let newAddresses = NetworkInfo.addresses()
        if newAddresses != addresses || pairingQR == nil {
            addresses = newAddresses
            rebuildQR()
        }
    }

    private func rebuildQR() {
        pairing.hosts = addresses.map(\.ip)
        pairingQR = pairing.url().flatMap { QRCode.image(for: $0.absoluteString) }
    }

    private func wireUp() {
        server.onClientChange = { [weak self] name in
            guard let self else { return }
            self.injector.releaseAll()   // on server queue
            Task { @MainActor in
                self.connectedDevice = name
                if name != nil {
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
        streamer.shouldDropFrame = { [server] in server.pendingSends > 2 }
        streamer.onStopped = { [weak self] message in
            Task { @MainActor in self?.statusMessage = "Capture stopped: \(message)" }
        }
    }

    /// Runs on the server queue.
    private func handle(_ kind: MessageKind, _ data: Data) {
        switch kind {
        case .input:
            if let event = try? JSONDecoder().decode(InputEvent.self, from: data) { injector.handle(event) }
        case .control:
            guard let command = try? JSONDecoder().decode(ControlCommand.self, from: data) else { return }
            handle(command)
        case .ping:
            server.send(.pong, data)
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
        }
    }

    private func sendServerInfo() {
        guard connectedDevice != nil else { return }
        let info = ServerInfo(macName: pairing.name, displays: displays, activeDisplayID: selectedDisplayID,
                              inputAllowed: allowRemoteInput && accessibilityAllowed, quality: quality)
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
                try await streamer.start(displayID: display, quality: quality)
                statusMessage = nil
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}
