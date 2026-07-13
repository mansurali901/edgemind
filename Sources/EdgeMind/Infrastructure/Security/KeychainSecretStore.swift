import Foundation
import Security

/// Keychain-backed `SecretStore`. Items use
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so secrets are readable
/// by background tasks after first unlock but never migrate off the device.
public struct KeychainSecretStore: SecretStore {

    private let service: String

    public init(service: String = "com.edgemind.secrets") {
        self.service = service
    }

    public func setSecret(_ data: Data, for key: String) throws {
        // Delete any existing item first for a clean upsert.
        try? deleteSecret(for: key)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw EdgeMindError.keychainFailure(status: status)
        }
    }

    public func secret(for key: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw EdgeMindError.keychainFailure(status: status)
        }
        return item as? Data
    }

    public func deleteSecret(for key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw EdgeMindError.keychainFailure(status: status)
        }
    }
}
