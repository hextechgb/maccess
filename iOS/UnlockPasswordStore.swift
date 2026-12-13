import Foundation
import LocalAuthentication
import Security

/// The Mac login password, kept only on this device and released only after Face ID / Touch ID / passcode.
enum UnlockPasswordStore {
    private static let service = "deskport.unlock"

    static func save(_ password: String, account: String) -> Bool {
        delete(account: account)
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .userPresence, &error) else { return false }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: Data(password.utf8),
            kSecAttrAccessControl: access,
        ]
        let ok = SecItemAdd(query as CFDictionary, nil) == errSecSuccess
        if ok { UserDefaults.standard.set(true, forKey: flagKey(account)) }
        return ok
    }

    static func hasPassword(account: String) -> Bool {
        UserDefaults.standard.bool(forKey: flagKey(account))
    }

    /// Prompts for Face ID. Returns nil if cancelled or missing.
    static func read(account: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let context = LAContext()
                context.localizedReason = "Unlock your Mac"
                let query: [CFString: Any] = [
                    kSecClass: kSecClassGenericPassword,
                    kSecAttrService: service,
                    kSecAttrAccount: account,
                    kSecReturnData: true,
                    kSecMatchLimit: kSecMatchLimitOne,
                    kSecUseAuthenticationContext: context,
                ]
                var out: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &out)
                let password = status == errSecSuccess ? (out as? Data).flatMap { String(data: $0, encoding: .utf8) } : nil
                continuation.resume(returning: password)
            }
        }
    }

    static func delete(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: flagKey(account))
    }

    private static func flagKey(_ account: String) -> String { "unlockPasswordSaved.\(account)" }
}
