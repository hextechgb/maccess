import Foundation
import Network
import CryptoKit

/// Listens for phones. Every connection runs the v2 handshake; then its first record must be
/// `hello` from a paired device or `pair` with the current one-time token. One active client at a time:
/// a newly authorized client replaces the old one.
final class HostServer {
    let queue = DispatchQueue(label: "deskport.server", qos: .userInteractive)

    /// Called on `queue`.
    var onMessage: ((MessageKind, Data) -> Void)?
    /// Called on `queue` with the device, or nil when the client goes away.
    var onClientChange: ((PairedDevice?, _ newlyPaired: Bool) -> Void)?
    var onListenerState: ((String?) -> Void)?

    private let identity: IdentityHolder
    private let devices: PairedDeviceStore
    private let pairing: PairingWindow

    private var listener: NWListener?
    private var client: SecureConnection?
    private var clientDeviceID: String?
    private var pending: [ObjectIdentifier: SecureConnection] = [:]

    var pendingSends: Int { client?.pendingSends ?? 0 }

    init(identity: IdentityHolder, devices: PairedDeviceStore, pairing: PairingWindow) {
        self.identity = identity
        self.devices = devices
        self.pairing = pairing
    }

    /// `onlyAddress`: listen on one local IP (e.g. the Tailscale address) instead of every interface.
    func start(port: UInt16, serviceName: String, onlyAddress: String?) throws {
        stop()
        let params = SecureConnection.tcpParameters()
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let listener: NWListener
        if let onlyAddress {
            params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(onlyAddress), port: nwPort)
            params.includePeerToPeer = false
            listener = try NWListener(using: params)
        } else {
            listener = try NWListener(using: params, on: nwPort)
            listener.service = NWListener.Service(name: serviceName, type: Deskport.serviceType)
        }
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error): self?.onListenerState?(error.localizedDescription)
            case .ready: self?.onListenerState?(nil)
            default: break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            guard let self else { return }
            self.pending.values.forEach { $0.cancel() }
            self.pending.removeAll()
            self.dropClient()
        }
    }

    /// Disconnects the current client if it is this device (used when a device is removed).
    func disconnect(deviceID: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            if deviceID == nil || deviceID == self.clientDeviceID { self.dropClient() }
        }
    }

    func send(_ kind: MessageKind, _ payload: Data = Data()) {
        queue.async { [weak self] in self?.client?.send(kind, payload) }
    }

    func send<T: Encodable>(_ kind: MessageKind, json value: T) {
        send(kind, JSON.encode(value))
    }

    // MARK: - Private (all on `queue`)

    private func dropClient() {
        guard let old = client else { return }
        client = nil
        clientDeviceID = nil
        onClientChange?(nil, false)   // releases held input from the old client
        old.cancel()
    }

    private func accept(_ conn: NWConnection) {
        let channel = SecureConnection(conn, role: .server(signer: identity.current), queue: queue)
        let key = ObjectIdentifier(channel)
        pending[key] = channel
        var peerKey = Data()

        channel.onReady = { peer in peerKey = peer }
        channel.onMessage = { [weak self, weak channel] kind, data in
            guard let self, let channel else { return }
            if channel === self.client {
                self.onMessage?(kind, data)
            } else if self.pending[key] != nil {
                self.authorize(channel, peerKey: peerKey, kind: kind, data: data)
            }
        }
        channel.onClosed = { [weak self, weak channel] _ in
            guard let self, let channel else { return }
            self.pending[key] = nil
            if channel === self.client {
                self.client = nil
                self.clientDeviceID = nil
                self.onClientChange?(nil, false)
            }
        }
        channel.start()

        // The handshake has its own 10 s limit; the first record must also arrive in time.
        queue.asyncAfter(deadline: .now() + 15) { [weak self, weak channel] in
            guard let self, let channel, self.pending[key] != nil else { return }
            channel.cancel()
        }
    }

    private func authorize(_ channel: SecureConnection, peerKey: Data, kind: MessageKind, data: Data) {
        let id = HandshakeMath.deviceID(peerKey)
        switch kind {
        case .hello:
            guard let device = devices.device(id: id) else {
                return reject(channel, "This device isn't paired with this computer.")
            }
            guard let hello = JSON.decode(Hello.self, data), hello.protocolVersion == Deskport.protocolVersion else {
                return reject(channel, "Update the app: protocol version mismatch.")
            }
            promote(channel, device: device, newlyPaired: false)
        case .pair:
            guard let request = JSON.decode(PairRequest.self, data),
                  let token = Data(base64Encoded: request.token),
                  pairing.consume(token) else {
                return reject(channel, "Pairing code expired. Choose “Pair new device” on the computer and scan again.")
            }
            let trimmed = request.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let device = PairedDevice(id: id, name: trimmed.isEmpty ? "Device" : String(trimmed.prefix(64)),
                                      publicKey: peerKey.base64EncodedString(), added: Date())
            devices.add(device)
            channel.send(.pairResult, json: PairResult(ok: true, message: nil))
            promote(channel, device: device, newlyPaired: true)
        default:
            reject(channel, "This device isn't paired with this computer.")
        }
    }

    private func reject(_ channel: SecureConnection, _ message: String) {
        pending[ObjectIdentifier(channel)] = nil
        channel.send(.error, json: ErrorMessage(message: message))
        // Give the error record a moment to leave before closing.
        queue.asyncAfter(deadline: .now() + 0.5) { channel.cancel() }
    }

    private func promote(_ channel: SecureConnection, device: PairedDevice, newlyPaired: Bool) {
        pending[ObjectIdentifier(channel)] = nil
        dropClient()
        client = channel
        clientDeviceID = device.id
        onClientChange?(device, newlyPaired)
    }
}
