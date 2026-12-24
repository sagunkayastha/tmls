import Foundation
import Security

struct StoredKey: Codable {
    let privateKey: String
    let publicKey: String
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        "Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error") (\(status))"
    }
}

/// This iPad's SSH key in the app's own Keychain group: no entitlement needed, never in a backup
/// for another device, readable only while the iPad is unlocked.
enum KeyStore {
    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "tmls.ssh-key",
        kSecAttrAccount as String: "ed25519",
    ]

    static func load() throws -> StoredKey? {
        var query = item
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(StoredKey.self, from: data)
    }

    static func save(_ key: StoredKey) throws {
        var new = item
        new[kSecValueData as String] = try JSONEncoder().encode(key)
        new[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(new as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
