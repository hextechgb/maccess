import Foundation
import Network
import CryptoKit
import Security

// MARK: - Constants

enum Tether {
    static let serviceType = "_tether._tcp"
    static let defaultPort: UInt16 = 52_700
    static let protocolVersion = 1
    static let urlScheme = "tether"
}

// MARK: - Wire messages
//
// Every frame on the wire is: [UInt32 big-endian length][UInt8 kind][payload].
// `length` counts the kind byte plus the payload.
// Video is binary; everything else is small JSON.

enum MessageKind: UInt8 {
    case hello = 1          // phone -> Mac: Hello (JSON)
    case serverInfo = 2     // Mac -> phone: ServerInfo (JSON)
    case videoFormat = 10   // Mac -> phone: H.264 parameter sets, each [UInt16 len][bytes]
    case videoFrame = 11    // Mac -> phone: [UInt8 flags][Int64 pts µs][AVCC NAL units]
    case input = 20         // phone -> Mac: InputEvent (JSON)
    case control = 30       // phone -> Mac: ControlCommand (JSON)
    case ping = 40          // phone -> Mac: 8-byte timestamp
    case pong = 41          // Mac -> phone: echo of ping payload
}

struct Hello: Codable {
    var protocolVersion: Int
    var deviceName: String
}

struct DisplayInfo: Codable, Hashable, Identifiable {
    var id: UInt32
    var name: String
    var width: Int   // points
    var height: Int  // points
}

struct ServerInfo: Codable {
    var macName: String
    var displays: [DisplayInfo]
    var activeDisplayID: UInt32
    var inputAllowed: Bool
    var quality: StreamQuality
}

enum StreamQuality: String, Codable, CaseIterable, Identifiable {
    case saver, balanced, sharp, native
    var id: String { rawValue }

    var label: String {
        switch self {
        case .saver: return "Data saver"
        case .balanced: return "Balanced"
        case .sharp: return "Sharp"
        case .native: return "Native"
        }
    }
    /// Longest edge in pixels the stream is scaled down to.
    var maxDimension: Int {
        switch self {
        case .saver: return 1280
        case .balanced: return 1920
        case .sharp: return 2560
        case .native: return 3456
        }
    }
    var fps: Int { self == .saver ? 30 : 60 }
    var bitrate: Int {
        switch self {
        case .saver: return 2_500_000
        case .balanced: return 8_000_000
        case .sharp: return 14_000_000
        case .native: return 24_000_000
        }
    }
}

enum MouseButton: String, Codable { case left, right, middle }

struct Modifiers: OptionSet, Codable, Hashable {
    let rawValue: UInt8
    static let command = Modifiers(rawValue: 1 << 0)
    static let option  = Modifiers(rawValue: 1 << 1)
    static let control = Modifiers(rawValue: 1 << 2)
    static let shift   = Modifiers(rawValue: 1 << 3)
    static let function = Modifiers(rawValue: 1 << 4)
}

enum InputEvent: Codable {
    /// Relative pointer move in Mac points (trackpad).
    case pointerMove(dx: Double, dy: Double)
    /// Absolute pointer position, normalized 0...1 on the shared display (touch the picture).
    case pointerAbsolute(x: Double, y: Double)
    case mouseDown(button: MouseButton)
    case mouseUp(button: MouseButton)
    case click(button: MouseButton, count: Int, modifiers: Modifiers)
    /// Scroll in pixels. Positive dy scrolls content down (reveals what is above).
    case scroll(dx: Double, dy: Double)
    /// Raw key transition (hardware keyboard). `code` is a macOS virtual key code.
    case key(code: UInt16, down: Bool)
    /// Full key press with modifiers held around it (toolbar keys, shortcuts).
    case keyPress(code: UInt16, modifiers: Modifiers)
    /// Literal text, typed character by character.
    case text(String)
    /// Release every held button, key and modifier.
    case releaseAll
}

enum ControlCommand: Codable {
    case selectDisplay(id: UInt32)
    case setQuality(StreamQuality)
    case requestKeyframe
    case sleepDisplay
    case wake
    case lock
    case unlock(password: String)
}

// MARK: - Pairing

/// Everything the phone needs to find and authenticate with the Mac. Shown as a QR code.
struct PairingInfo: Codable, Equatable {
    var v: Int = 1
    var id: String          // stable host id
    var name: String        // Mac name, also the Bonjour service name
    var port: UInt16
    var psk: String         // base64, 32 random bytes
    var hosts: [String]     // LAN and Tailscale IPv4 addresses

    var pskData: Data? { Data(base64Encoded: psk) }

    func url() -> URL? {
        guard let json = try? JSONEncoder().encode(self) else { return nil }
        var comps = URLComponents()
        comps.scheme = Tether.urlScheme
        comps.host = "pair"
        comps.queryItems = [URLQueryItem(name: "d", value: json.base64URLEncoded())]
        return comps.url
    }

    /// Accepts a tether://pair?d=... URL, or the raw JSON.
    static func parse(_ string: String) -> PairingInfo? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comps = URLComponents(string: trimmed), comps.scheme == Tether.urlScheme,
           let d = comps.queryItems?.first(where: { $0.name == "d" })?.value,
           let data = Data(base64URLEncoded: d) {
            return try? JSONDecoder().decode(PairingInfo.self, from: data)
        }
        return try? JSONDecoder().decode(PairingInfo.self, from: Data(trimmed.utf8))
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    init?(base64URLEncoded s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        self.init(base64Encoded: b)
    }
}

// MARK: - Security: TLS with a pre-shared key
//
// Both sides derive the TLS PSK from the 32-byte secret in the QR code. Only a device
// that scanned the code can complete the handshake; all traffic is encrypted.
// Same approach as Apple's "Building a custom peer-to-peer protocol" sample.

enum TetherSecurity {
    static func parameters(psk: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = SymmetricKey(data: psk)
        let derived = HMAC<SHA256>.authenticationCode(for: Data("tether-psk-v1".utf8), using: key)
        let keyData = derived.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("tether".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions,
                                                keyData as __DispatchData,
                                                identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            tls.securityProtocolOptions,
            tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3

        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }

    static func newSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

// MARK: - Framed connection

/// Length-prefixed message framing on top of an NWConnection. Used by both apps.
final class FramedConnection {
    let connection: NWConnection
    let queue: DispatchQueue
    var onMessage: ((MessageKind, Data) -> Void)?
    var onStateChange: ((NWConnection.State) -> Void)?

    private let lock = NSLock()
    private var _pendingSends = 0
    /// Messages handed to the network that it has not yet taken. Used for video backpressure.
    var pendingSends: Int { lock.lock(); defer { lock.unlock() }; return _pendingSends }

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            self?.onStateChange?(state)
        }
        connection.start(queue: queue)
        receiveHeader()
    }

    func cancel() {
        connection.cancel()
    }

    func send(_ kind: MessageKind, _ payload: Data = Data()) {
        var frame = Data(capacity: payload.count + 5)
        var length = UInt32(payload.count + 1).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(kind.rawValue)
        frame.append(payload)

        lock.lock(); _pendingSends += 1; lock.unlock()
        connection.send(content: frame, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self._pendingSends -= 1; self.lock.unlock()
        })
    }

    func send<T: Encodable>(_ kind: MessageKind, json value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        send(kind, data)
    }

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard error == nil, let data, data.count == 4 else {
                if isComplete || error != nil { self.connection.cancel() }
                return
            }
            let length = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
            guard length >= 1, length <= 64 * 1024 * 1024 else {
                self.connection.cancel()
                return
            }
            self.receiveBody(Int(length))
        }
    }

    private func receiveBody(_ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard error == nil, let data, data.count == length else {
                if isComplete || error != nil { self.connection.cancel() }
                return
            }
            let bytes = Data(data) // reset indices
            if let kind = MessageKind(rawValue: bytes[bytes.startIndex]) {
                self.onMessage?(kind, Data(bytes.dropFirst()))
            }
            self.receiveHeader()
        }
    }
}
