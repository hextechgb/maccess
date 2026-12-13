import Foundation
import Network

/// Listens for the phone. One active client at a time: a newly authenticated client replaces the old one.
final class HostServer {
    let queue = DispatchQueue(label: "tether.server", qos: .userInteractive)

    /// Called on `queue`.
    var onMessage: ((MessageKind, Data) -> Void)?
    /// Called on `queue` with the device name, or nil when the client goes away.
    var onClientChange: ((String?) -> Void)?
    var onListenerState: ((String?) -> Void)?

    private var listener: NWListener?
    private var client: FramedConnection?
    private var pending: [ObjectIdentifier: FramedConnection] = [:]

    var pendingSends: Int { client?.pendingSends ?? 0 }
    var hasClient: Bool { client != nil }

    func start(psk: Data, port: UInt16, serviceName: String) throws {
        stop()
        let params = TetherSecurity.parameters(psk: psk)
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: serviceName, type: Tether.serviceType)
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
            if let client = self.client {
                client.cancel()
                self.client = nil
                self.onClientChange?(nil)
            }
        }
    }

    func send(_ kind: MessageKind, _ payload: Data = Data()) {
        queue.async { [weak self] in self?.client?.send(kind, payload) }
    }

    func send<T: Encodable>(_ kind: MessageKind, json value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        send(kind, data)
    }

    // MARK: - Private (all on `queue`)

    private func accept(_ conn: NWConnection) {
        let framed = FramedConnection(conn, queue: queue)
        let key = ObjectIdentifier(framed)
        pending[key] = framed

        framed.onMessage = { [weak self, weak framed] kind, data in
            guard let self, let framed else { return }
            if framed === self.client {
                self.onMessage?(kind, data)
            } else if kind == .hello,
                      let hello = try? JSONDecoder().decode(Hello.self, from: data),
                      hello.protocolVersion == Tether.protocolVersion {
                self.promote(framed, name: hello.deviceName)
            }
        }
        framed.onStateChange = { [weak self, weak framed] state in
            guard let self, let framed else { return }
            switch state {
            case .failed, .cancelled:
                self.pending[ObjectIdentifier(framed)] = nil
                if framed === self.client {
                    self.client = nil
                    self.onClientChange?(nil)
                }
            default: break
            }
        }
        framed.start()

        // Drop connections that never authenticate and say hello.
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak framed] in
            guard let self, let framed, framed !== self.client else { return }
            if self.pending[ObjectIdentifier(framed)] != nil { framed.cancel() }
        }
    }

    private func promote(_ framed: FramedConnection, name: String) {
        pending[ObjectIdentifier(framed)] = nil
        if let old = client {
            client = nil
            onClientChange?(nil)   // releases held input from the old client
            old.cancel()
        }
        client = framed
        onClientChange?(name)
    }
}
