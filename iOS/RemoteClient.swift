import Foundation
import Network
import UIKit

/// Connects to a computer (Mac or PC) over protocol v2, keeps the connection alive and routes messages.
/// Published properties change on the main thread; networking runs on `queue`.
final class RemoteClient: ObservableObject {
    enum Status: Equatable {
        case idle, connecting, connected
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var serverInfo: ServerInfo?
    @Published private(set) var latencyMs: Int?
    @Published private(set) var videoSize: CGSize = .zero

    let video = VideoSink()
    /// The computer's pointer drawn locally (main thread).
    let cursor = CursorOverlay()
    /// Ask the host to leave the pointer out of the video and stream it instead. Read on `queue`.
    private var wantsLocalCursor = true

    private let queue = DispatchQueue(label: "deskport.client", qos: .userInteractive)
    private var connection: SecureConnection?
    private var computer: SavedComputer?
    private let identity: IdentitySigner
    private var wantsConnection = false
    private var attempt = 0
    private var pingTimer: DispatchSourceTimer?
    private var racers: [SecureConnection] = []
    private let deviceName = UIDevice.current.name

    /// Called on the main thread when the host accepts a new pairing.
    var onPaired: ((String) -> Void)?
    /// The connected computer reported its info: current addresses and adapter MACs (computer id, info).
    var onServerInfo: ((String, ServerInfo) -> Void)?
    /// Called on the main thread with text the computer just copied.
    var onClipboard: ((String) -> Void)?

    init(identity: IdentitySigner) {
        self.identity = identity
        video.onDimensions = { [weak self] size in
            DispatchQueue.main.async { self?.videoSize = size }
        }
        video.onDecodeFailure = { [weak self] in self?.send(.requestKeyframe) }
    }

    // MARK: Public

    func connect(to computer: SavedComputer) {
        queue.async {
            if self.computer?.id != computer.id || self.computer?.paired != computer.paired {
                self.dropAll()
            }
            self.computer = computer
            self.wantsConnection = true
            if self.connection == nil, self.racers.isEmpty { self.startAttempt() }
        }
    }

    func disconnect() {
        queue.async {
            self.wantsConnection = false
            self.dropAll()
            self.publish(status: .idle, info: nil)
        }
    }

    /// On queue.
    private func dropAll() {
        attempt += 1
        let racers = self.racers
        self.racers = []
        racers.forEach { $0.cancel() }
        if let c = connection {
            c.send(.input, json: InputEvent.releaseAll)
            connection = nil
            // Let releaseAll leave before closing.
            queue.asyncAfter(deadline: .now() + 0.2) { c.cancel() }
        }
        stopPing()
    }

    func retryNow() {
        queue.async {
            guard self.connection == nil, self.computer != nil else { return }
            self.wantsConnection = true
            self.racers.forEach { $0.cancel() }
            self.racers = []
            self.startAttempt()
        }
    }

    func send(_ event: InputEvent) {
        queue.async { self.connection?.send(.input, json: event) }
    }

    func send(_ command: ControlCommand) {
        queue.async { self.connection?.send(.control, json: command) }
    }

    func setLocalCursor(_ enabled: Bool) {
        queue.async {
            self.wantsLocalCursor = enabled
            self.connection?.send(.control, json: ControlCommand.localCursor(enabled: enabled))
        }
        if !enabled { cursor.reset() }
    }

    func send(_ clipboard: ClipboardMessage) {
        queue.async { self.connection?.send(.clipboard, json: clipboard) }
    }

    // MARK: Connecting (on queue)

    private func candidates(for info: PairingInfo) -> [NWEndpoint] {
        var list: [NWEndpoint] = []
        if info.os == .macos {
            list.append(.service(name: info.name, type: Deskport.serviceType, domain: "local.", interface: nil))
        }
        if let port = NWEndpoint.Port(rawValue: info.port) {
            list += info.hosts.map { .hostPort(host: NWEndpoint.Host($0), port: port) }
        }
        return list
    }

    /// Races Bonjour, every LAN address and every Tailscale address; the first to finish the
    /// authenticated handshake (so it really is the paired computer) wins.
    private func startAttempt() {
        guard wantsConnection, connection == nil, let computer, let hostKey = computer.info.hostKeyData else { return }
        attempt += 1
        let id = attempt
        publish(status: .connecting, info: nil)
        racers = []
        var sawHostMismatch = false

        for endpoint in candidates(for: computer.info) {
            let channel = SecureConnection(NWConnection(to: endpoint, using: SecureConnection.tcpParameters()),
                                           role: .client(signer: identity, expectedHostKey: hostKey), queue: queue)
            racers.append(channel)
            channel.onReady = { [weak self, weak channel] _ in
                guard let self, let channel else { return }
                guard id == self.attempt, self.connection == nil else { channel.cancel(); return }
                let losers = self.racers.filter { $0 !== channel }
                self.racers = []
                losers.forEach { $0.cancel() }
                self.adopt(channel, computer: computer)
            }
            channel.onClosed = { [weak self, weak channel] error in
                guard let self, let channel else { return }
                if let e = error as? ChannelError, case .hostMismatch = e { sawHostMismatch = true }
                if channel === self.connection {
                    self.connectionLost()
                } else if self.racers.contains(where: { $0 === channel }) {
                    self.racers.removeAll { $0 === channel }
                    if self.racers.isEmpty, self.connection == nil, id == self.attempt {
                        self.scheduleRetry(reason: sawHostMismatch
                            ? "A different computer answered at that address. Pair again if you reset Deskport there."
                            : "Can't reach \(computer.name). Is Deskport running there, and are you on the same Wi-Fi or Tailscale?")
                    }
                }
            }
            channel.start()
        }

        queue.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, id == self.attempt, self.connection == nil else { return }
            // Each cancelled racer removes itself; the last one schedules a retry.
            self.racers.forEach { $0.cancel() }
        }
    }

    private func adopt(_ channel: SecureConnection, computer: SavedComputer) {
        connection = channel
        channel.onMessage = { [weak self] kind, data in self?.handle(kind, data) }
        video.reset()
        if computer.paired {
            channel.send(.hello, json: Hello(protocolVersion: Deskport.protocolVersion, deviceName: deviceName))
        } else {
            channel.send(.pair, json: PairRequest(token: computer.info.token, deviceName: deviceName))
        }
        channel.send(.control, json: ControlCommand.localCursor(enabled: wantsLocalCursor))
        DispatchQueue.main.async { self.cursor.reset() }
        startPing()
        publish(status: .connected, info: nil)
    }

    private func connectionLost() {
        connection = nil
        stopPing()
        scheduleRetry(reason: "Connection lost. Reconnecting…")
    }

    private func scheduleRetry(reason: String) {
        publish(status: .failed(reason), info: nil)
        guard wantsConnection else { return }
        let id = attempt
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, id == self.attempt, self.connection == nil else { return }
            self.startAttempt()
        }
    }

    private func handle(_ kind: MessageKind, _ data: Data) {
        switch kind {
        case .serverInfo:
            if let info = JSON.decode(ServerInfo.self, data) {
                let id = computer?.id
                DispatchQueue.main.async {
                    self.serverInfo = info
                    if let id { self.onServerInfo?(id, info) }
                }
            }
        case .pairResult:
            guard let result = JSON.decode(PairResult.self, data), result.ok, var computer else { return }
            computer.paired = true
            computer.info.token = ""   // used up
            self.computer = computer
            let id = computer.id
            DispatchQueue.main.async { self.onPaired?(id) }
        case .error:
            // The host refused us (not paired, expired code, ...). Retrying won't help.
            let message = JSON.decode(ErrorMessage.self, data)?.message ?? "The computer refused the connection."
            wantsConnection = false
            dropAll()
            publish(status: .failed(message), info: nil)
        case .clipboard:
            if let message = JSON.decode(ClipboardMessage.self, data), !message.text.isEmpty,
               message.text.utf16.count <= Deskport.maxClipboardChars {
                DispatchQueue.main.async { self.onClipboard?(message.text) }
            }
        case .cursor:
            if let p = JSON.decode(CursorPosition.self, data), wantsLocalCursor {
                DispatchQueue.main.async { self.cursor.hostMoved(p) }
            }
        case .cursorShape:
            if let s = JSON.decode(CursorShape.self, data), wantsLocalCursor {
                DispatchQueue.main.async { self.cursor.hostShape(s) }
            }
        case .videoFormat:
            video.handleFormat(data)
        case .videoFrame:
            video.handleFrame(data)
        case .pong:
            guard data.count == 8 else { return }
            let sent = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.bigEndian
            let rtt = Int((DispatchTime.now().uptimeNanoseconds &- sent) / 1_000_000)
            DispatchQueue.main.async { self.latencyMs = rtt }
        default:
            break
        }
    }

    private func startPing() {
        stopPing()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 2)
        timer.setEventHandler { [weak self] in
            var now = DispatchTime.now().uptimeNanoseconds.bigEndian
            self?.connection?.send(.ping, Data(bytes: &now, count: 8))
        }
        timer.resume()
        pingTimer = timer
    }

    private func stopPing() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func publish(status: Status, info: ServerInfo?) {
        DispatchQueue.main.async {
            self.status = status
            if status != .connected { self.serverInfo = info; self.latencyMs = nil }
        }
    }
}
