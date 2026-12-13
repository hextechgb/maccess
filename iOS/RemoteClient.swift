import Foundation
import Network
import UIKit

/// Connects to the Mac, keeps the connection alive and routes messages.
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

    private let queue = DispatchQueue(label: "tether.client", qos: .userInteractive)
    private var connection: FramedConnection?
    private var pairing: PairingInfo?
    private var wantsConnection = false
    private var attempt = 0
    private var pingTimer: DispatchSourceTimer?
    private var racers: [FramedConnection] = []
    private let deviceName = UIDevice.current.name

    init() {
        video.onDimensions = { [weak self] size in
            DispatchQueue.main.async { self?.videoSize = size }
        }
        video.onDecodeFailure = { [weak self] in self?.send(.requestKeyframe) }
    }

    // MARK: Public

    func connect(to pairing: PairingInfo) {
        queue.async {
            self.pairing = pairing
            self.wantsConnection = true
            if self.connection == nil, self.racers.isEmpty { self.startAttempt() }
        }
    }

    func disconnect() {
        queue.async {
            self.wantsConnection = false
            self.attempt += 1
            let racers = self.racers
            self.racers = []
            racers.forEach { $0.cancel() }
            if let c = self.connection {
                c.send(.input, json: InputEvent.releaseAll)
                self.connection = nil
                c.cancel()
            }
            self.stopPing()
            self.publish(status: .idle, info: nil)
        }
    }

    func retryNow() {
        queue.async {
            guard self.connection == nil, self.pairing != nil else { return }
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

    // MARK: Connecting (on queue)

    private func candidates(for pairing: PairingInfo) -> [NWEndpoint] {
        var list: [NWEndpoint] = [.service(name: pairing.name, type: Tether.serviceType, domain: "local.", interface: nil)]
        if let port = NWEndpoint.Port(rawValue: pairing.port) {
            list += pairing.hosts.map { .hostPort(host: NWEndpoint.Host($0), port: port) }
        }
        return list
    }

    /// Races Bonjour, every LAN address and every Tailscale address; the first to finish TLS wins.
    private func startAttempt() {
        guard wantsConnection, connection == nil, let pairing, let psk = pairing.pskData else { return }
        attempt += 1
        let id = attempt
        publish(status: .connecting, info: nil)

        let endpoints = candidates(for: pairing)
        racers = []

        for endpoint in endpoints {
            let framed = FramedConnection(NWConnection(to: endpoint, using: TetherSecurity.parameters(psk: psk)), queue: queue)
            racers.append(framed)
            framed.onStateChange = { [weak self, weak framed] state in
                guard let self, let framed else { return }
                guard id == self.attempt else { framed.cancel(); return }
                switch state {
                case .ready:
                    if self.connection == nil {
                        self.adopt(framed)
                        let losers = self.racers.filter { $0 !== framed }
                        self.racers = []
                        losers.forEach { $0.cancel() }
                    }
                case .waiting:
                    framed.cancel()
                case .failed, .cancelled:
                    if framed === self.connection {
                        self.connectionLost()
                    } else {
                        guard self.racers.contains(where: { $0 === framed }) else { return }
                        self.racers.removeAll { $0 === framed }
                        if self.racers.isEmpty, self.connection == nil {
                            self.scheduleRetry(reason: "Can't reach your Mac. Is Tether sharing, and are you on the same Wi-Fi or Tailscale?")
                        }
                    }
                default:
                    break
                }
            }
            framed.start()
        }

        queue.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, id == self.attempt, self.connection == nil else { return }
            // Each cancelled racer removes itself; the last one schedules a retry.
            self.racers.forEach { $0.cancel() }
        }
    }

    private func adopt(_ framed: FramedConnection) {
        connection = framed
        framed.onMessage = { [weak self] kind, data in self?.handle(kind, data) }
        video.reset()
        framed.send(.hello, json: Hello(protocolVersion: Tether.protocolVersion, deviceName: deviceName))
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
            if let info = try? JSONDecoder().decode(ServerInfo.self, from: data) {
                DispatchQueue.main.async { self.serverInfo = info }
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
