import Foundation
import CryptoKit
import Security

/// The Mac's long-term P-256 identity. Phones pin its public key when they pair.
enum HostIdentity {
    private static let service = "deskport.host.identity.v2"

    static func loadOrCreate() -> P256.Signing.PrivateKey {
        if let raw = Keychain.get(service: service), let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }
        return reset()
    }

    /// New identity: every paired device must pair again.
    @discardableResult
    static func reset() -> P256.Signing.PrivateKey {
        let key = P256.Signing.PrivateKey()
        Keychain.set(key.rawRepresentation, service: service)
        return key
    }
}

/// The current identity key, swappable at runtime (reset). Thread-safe.
final class IdentityHolder {
    private let lock = NSLock()
    private var key: P256.Signing.PrivateKey
    init(_ key: P256.Signing.PrivateKey) { self.key = key }
    var current: P256.Signing.PrivateKey {
        get { lock.lock(); defer { lock.unlock() }; return key }
        set { lock.lock(); key = newValue; lock.unlock() }
    }
}

struct PairedDevice: Codable, Identifiable, Hashable {
    var id: String          // first 16 bytes of SHA256(public key), hex
    var name: String
    var publicKey: String   // base64 65 bytes
    var added: Date
}

/// Paired devices, persisted in UserDefaults. Thread-safe.
final class PairedDeviceStore {
    private let key = "pairedDevices.v2"
    private let lock = NSLock()
    private var devices: [PairedDevice]

    init() {
        devices = (UserDefaults.standard.data(forKey: key)).flatMap { JSON.decode([PairedDevice].self, $0) } ?? []
    }

    var all: [PairedDevice] { lock.lock(); defer { lock.unlock() }; return devices }

    func device(id: String) -> PairedDevice? { all.first { $0.id == id } }

    func add(_ device: PairedDevice) {
        mutate { $0.removeAll { $0.id == device.id }; $0.append(device) }
    }

    func remove(id: String) { mutate { $0.removeAll { $0.id == id } } }
    func removeAll() { mutate { $0.removeAll() } }

    private func mutate(_ change: (inout [PairedDevice]) -> Void) {
        lock.lock()
        change(&devices)
        let data = JSON.encode(devices)
        lock.unlock()
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// A short window during which one new device may pair with a one-time token. Thread-safe.
final class PairingWindow {
    private let lock = NSLock()
    private var token: Data?
    private(set) var expires = Date.distantPast

    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return token != nil && Date() < expires }

    func open(for duration: TimeInterval) -> Data {
        lock.lock(); defer { lock.unlock() }
        let t = HandshakeMath.randomBytes(16)
        token = t
        expires = Date().addingTimeInterval(duration)
        return t
    }

    func close() { lock.lock(); token = nil; lock.unlock() }

    /// Single use: a matching token closes the window.
    func consume(_ candidate: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let token, Date() < expires, candidate.count == token.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(token, candidate) { diff |= a ^ b }
        guard diff == 0 else { return false }
        self.token = nil
        return true
    }
}
