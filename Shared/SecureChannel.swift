import Foundation
import Network
import CryptoKit

// Protocol v2 secure channel (docs/PROTOCOL.md). Must produce exactly the bytes in docs/protocol-v2-vectors.json.

enum ChannelError: LocalizedError {
    case protocolViolation(String)
    case hostMismatch
    case authentication

    var errorDescription: String? {
        switch self {
        case .protocolViolation(let s): return s
        case .hostMismatch: return "This isn't the paired computer (its key doesn't match)."
        case .authentication: return "Secure connection failed."
        }
    }
}

/// Something that can sign with a P-256 key: a software key (computers) or a Secure Enclave key (phones).
protocol IdentitySigner {
    var publicKeyX963: Data { get }
    func sign(_ data: Data) throws -> Data   // raw r||s, 64 bytes
}

extension P256.Signing.PrivateKey: IdentitySigner {
    var publicKeyX963: Data { publicKey.x963Representation }
    func sign(_ data: Data) throws -> Data { try signature(for: data).rawRepresentation }
}

extension SecureEnclave.P256.Signing.PrivateKey: IdentitySigner {
    var publicKeyX963: Data { publicKey.x963Representation }
    func sign(_ data: Data) throws -> Data { try signature(for: data).rawRepresentation }
}

enum HandshakeMath {
    static let magic = Data("DKP2".utf8)
    static let clientHelloLength = 4 + 65 + 65 + 32
    static let serverHelloLength = 65 + 32 + 64

    static func sha256(_ parts: Data...) -> Data {
        var h = SHA256()
        for p in parts { h.update(data: p) }
        return Data(h.finalize())
    }

    static func th1(clientHello: Data, hostStaticPub: Data, hostEphPub: Data, hostNonce: Data) -> Data {
        sha256(Data("deskport-v2/server".utf8), clientHello, hostStaticPub, hostEphPub, hostNonce)
    }

    static func th2(th1: Data, hostSig: Data) -> Data {
        sha256(Data("deskport-v2/client".utf8), th1, hostSig)
    }

    /// Returns (phoneToHost, hostToPhone) AES-256 keys.
    static func keys(shared: SharedSecret, th2: Data) -> (SymmetricKey, SymmetricKey) {
        let okm = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: th2,
                                                 sharedInfo: Data("deskport-v2/keys".utf8), outputByteCount: 64)
        let bytes = okm.withUnsafeBytes { Data($0) }
        return (SymmetricKey(data: bytes.prefix(32)), SymmetricKey(data: bytes.suffix(32)))
    }

    static func verify(publicKey: Data, signature: Data, data: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(sig, for: data)
    }

    static func nonce(_ counter: UInt64) -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try! AES.GCM.Nonce(data: bytes)
    }

    static func randomBytes(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    static func deviceID(_ publicKey: Data) -> String {
        Data(SHA256.hash(data: publicKey)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Length-framed, mutually authenticated, encrypted connection over plain TCP.
/// Callbacks fire on `queue`. Call `send` from any thread.
final class SecureConnection {
    enum Role {
        case client(signer: IdentitySigner, expectedHostKey: Data)
        case server(signer: IdentitySigner)
    }

    let connection: NWConnection
    let queue: DispatchQueue
    private let role: Role

    /// Handshake finished. The argument is the peer's static public key (65 bytes).
    var onReady: ((Data) -> Void)?
    var onMessage: ((MessageKind, Data) -> Void)?
    /// The connection ended (error, cancel or authentication failure). Fires once.
    var onClosed: ((Error?) -> Void)?

    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private var closed = false
    private var pending: [(MessageKind, Data)] = []

    private let lock = NSLock()
    private var _pendingSends = 0
    /// Records handed to the network and not yet sent. Used for video backpressure.
    var pendingSends: Int { lock.lock(); defer { lock.unlock() }; return _pendingSends }

    static func tcpParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }

    init(_ connection: NWConnection, role: Role, queue: DispatchQueue) {
        self.connection = connection
        self.role = role
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if case .client = self.role { self.beginClientHandshake() } else { self.beginServerHandshake() }
            case .failed(let error):
                self.finish(error)
            case .waiting(let error):
                self.finish(error)
            case .cancelled:
                self.finish(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func cancel() {
        connection.cancel()
    }

    /// Thread-safe. Messages sent before the handshake completes are queued.
    func send(_ kind: MessageKind, _ payload: Data = Data()) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            guard self.sendKey != nil else { self.pending.append((kind, payload)); return }
            self.sendRecord(kind, payload)
        }
    }

    func send<T: Encodable>(_ kind: MessageKind, json value: T) {
        send(kind, JSON.encode(value))
    }

    // MARK: Handshake (on queue)

    private var clientHello = Data()
    private var ephemeral = P256.KeyAgreement.PrivateKey()

    private func beginClientHandshake() {
        guard case let .client(signer, expectedHostKey) = role else { return }
        clientHello = HandshakeMath.magic + signer.publicKeyX963 + ephemeral.publicKey.x963Representation + HandshakeMath.randomBytes(32)
        writeFrame(clientHello)
        readFrame(max: 1024) { [weak self] serverHello in
            guard let self else { return }
            guard serverHello.count == HandshakeMath.serverHelloLength else { return self.fail(.protocolViolation("Bad ServerHello")) }
            let hostEph = serverHello.prefix(65)
            let hostNonce = serverHello.dropFirst(65).prefix(32)
            let hostSig = serverHello.suffix(64)
            let th1 = HandshakeMath.th1(clientHello: self.clientHello, hostStaticPub: expectedHostKey,
                                        hostEphPub: Data(hostEph), hostNonce: Data(hostNonce))
            guard HandshakeMath.verify(publicKey: expectedHostKey, signature: Data(hostSig), data: th1) else {
                return self.fail(.hostMismatch)
            }
            let th2 = HandshakeMath.th2(th1: th1, hostSig: Data(hostSig))
            guard let finish = try? signer.sign(th2),
                  let hostEphKey = try? P256.KeyAgreement.PublicKey(x963Representation: hostEph),
                  let shared = try? self.ephemeral.sharedSecretFromKeyAgreement(with: hostEphKey) else {
                return self.fail(.authentication)
            }
            self.writeFrame(finish)
            let (p2h, h2p) = HandshakeMath.keys(shared: shared, th2: th2)
            self.established(sendKey: p2h, receiveKey: h2p, peer: expectedHostKey)
        }
    }

    private func beginServerHandshake() {
        guard case let .server(signer) = role else { return }
        // A device has 10 seconds to authenticate.
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            if let self, self.receiveKey == nil { self.fail(.protocolViolation("Handshake timeout")) }
        }
        readFrame(max: 1024) { [weak self] hello in
            guard let self else { return }
            guard hello.count == HandshakeMath.clientHelloLength, hello.prefix(4) == HandshakeMath.magic else {
                return self.fail(.protocolViolation("Bad ClientHello"))
            }
            let devicePub = Data(hello.dropFirst(4).prefix(65))
            let deviceEph = Data(hello.dropFirst(69).prefix(65))
            guard (try? P256.Signing.PublicKey(x963Representation: devicePub)) != nil,
                  let deviceEphKey = try? P256.KeyAgreement.PublicKey(x963Representation: deviceEph),
                  let shared = try? self.ephemeral.sharedSecretFromKeyAgreement(with: deviceEphKey) else {
                return self.fail(.protocolViolation("Bad device key"))
            }
            let ephPub = self.ephemeral.publicKey.x963Representation
            let nonce = HandshakeMath.randomBytes(32)
            let th1 = HandshakeMath.th1(clientHello: Data(hello), hostStaticPub: signer.publicKeyX963, hostEphPub: ephPub, hostNonce: nonce)
            guard let hostSig = try? signer.sign(th1) else { return self.fail(.authentication) }
            self.writeFrame(ephPub + nonce + hostSig)

            self.readFrame(max: 1024) { [weak self] deviceSig in
                guard let self else { return }
                let th2 = HandshakeMath.th2(th1: th1, hostSig: hostSig)
                guard deviceSig.count == 64, HandshakeMath.verify(publicKey: devicePub, signature: deviceSig, data: th2) else {
                    return self.fail(.authentication)
                }
                let (p2h, h2p) = HandshakeMath.keys(shared: shared, th2: th2)
                self.established(sendKey: h2p, receiveKey: p2h, peer: devicePub)
            }
        }
    }

    private func established(sendKey: SymmetricKey, receiveKey: SymmetricKey, peer: Data) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
        ephemeral = P256.KeyAgreement.PrivateKey() // drop the used ephemeral key
        onReady?(peer)
        let queued = pending
        pending.removeAll()
        for (kind, payload) in queued { sendRecord(kind, payload) }
        receiveRecords()
    }

    // MARK: Records (on queue)

    private func sendRecord(_ kind: MessageKind, _ payload: Data) {
        guard let key = sendKey else { return }
        var plaintext = Data([kind.rawValue])
        plaintext.append(payload)
        guard let box = try? AES.GCM.seal(plaintext, using: key, nonce: HandshakeMath.nonce(sendCounter)) else { return }
        sendCounter += 1
        writeFrame(box.ciphertext + box.tag)
    }

    private func receiveRecords() {
        readFrame(max: Deskport.maxFrame) { [weak self] record in
            guard let self, let key = self.receiveKey else { return }
            guard record.count >= 17,
                  let box = try? AES.GCM.SealedBox(nonce: HandshakeMath.nonce(self.receiveCounter),
                                                   ciphertext: record.dropLast(16), tag: record.suffix(16)),
                  let plaintext = try? AES.GCM.open(box, using: key) else {
                return self.fail(.authentication)
            }
            self.receiveCounter += 1
            let bytes = Data(plaintext)
            if let kind = MessageKind(rawValue: bytes[bytes.startIndex]) {
                self.onMessage?(kind, Data(bytes.dropFirst()))
            }
            if !self.closed { self.receiveRecords() }
        }
    }

    // MARK: Framing (on queue)

    private func writeFrame(_ body: Data) {
        var frame = Data(capacity: body.count + 4)
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { frame.append(contentsOf: $0) }
        frame.append(body)
        lock.lock(); _pendingSends += 1; lock.unlock()
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.lock.lock(); self._pendingSends -= 1; self.lock.unlock()
            if let error { self.queue.async { self.finish(error) } }
        })
    }

    private func readFrame(max: Int, _ handler: @escaping (Data) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] header, _, isComplete, error in
            guard let self else { return }
            guard error == nil, let header, header.count == 4 else { return self.finish(error) }
            let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian)
            guard length <= max else { return self.fail(.protocolViolation("Frame too large")) }
            if length == 0 { return handler(Data()) }
            self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                guard error == nil, let body, body.count == length else { return self.finish(error) }
                handler(Data(body))
            }
            _ = isComplete
        }
    }

    private func fail(_ error: ChannelError) {
        finish(error)
    }

    private func finish(_ error: Error?) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClosed?(error)
    }
}
