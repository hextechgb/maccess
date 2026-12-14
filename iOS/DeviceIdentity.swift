import Foundation
import CryptoKit

/// This phone's long-term P-256 identity. Lives in the Secure Enclave when the hardware has one
/// (the private key never leaves the chip); otherwise a software key in the Keychain.
enum DeviceIdentity {
    private static let enclaveService = "deskport.device.identity.se"
    private static let softwareService = "deskport.device.identity.sw"

    static func loadOrCreate() -> IdentitySigner {
        if let blob = Keychain.get(service: enclaveService),
           let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob) {
            return key
        }
        if let raw = Keychain.get(service: softwareService),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }
        if SecureEnclave.isAvailable, let key = try? SecureEnclave.P256.Signing.PrivateKey() {
            Keychain.set(key.dataRepresentation, service: enclaveService)
            return key
        }
        let key = P256.Signing.PrivateKey()
        Keychain.set(key.rawRepresentation, service: softwareService)
        return key
    }
}

/// A computer this phone knows. `paired` turns true once the host accepted our pair request;
/// until then the one-time token in `info` is sent on connect.
struct SavedComputer: Codable, Identifiable, Equatable {
    var info: PairingInfo
    var paired: Bool
    /// The computer's network adapter addresses, for Wake-on-LAN (learned from ServerInfo).
    var macs: [String]? = nil
    var id: String { info.id }
    var name: String { info.name }
}

enum ComputerStore {
    private static let service = "deskport.computers.v2"

    static func load() -> [SavedComputer] {
        Keychain.get(service: service).flatMap { JSON.decode([SavedComputer].self, $0) } ?? []
    }

    static func save(_ computers: [SavedComputer]) {
        Keychain.set(JSON.encode(computers), service: service)
    }
}
