import Foundation
import Security

/// Keys the user pasted for services such as OpenAI. They are kept nowhere else.
nonisolated protocol KeyStore: Sendable {
    /// Does not read the key, so the system does not ask the user.
    func hasKey(named name: String) throws -> Bool
    func key(named name: String) throws -> String?
    /// Nil removes the key.
    func save(_ key: String?, named name: String) throws
}

/// The login keychain of the user.
nonisolated struct Keychain: KeyStore {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? ?? "\(status)" }
    }

    var service = "co.vstorm.noter.keys"

    private func item(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }

    func hasKey(named name: String) throws -> Bool {
        let status = SecItemCopyMatching(item(name) as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
        return status == errSecSuccess
    }

    func key(named name: String) throws -> String? {
        var found: CFTypeRef?
        let query = item(name).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Failure(status: status) }
        return String(data: data, encoding: .utf8)
    }

    func save(_ key: String?, named name: String) throws {
        guard let key else {
            let status = SecItemDelete(item(name) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
            return
        }
        let value = [kSecValueData: Data(key.utf8)]
        var status = SecItemUpdate(item(name) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var new = item(name).merging(value) { $1 }
            #if os(iOS)
            // A recording can end on the lock screen, and its transcript needs the key. The key does not leave this device.
            new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #endif
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
