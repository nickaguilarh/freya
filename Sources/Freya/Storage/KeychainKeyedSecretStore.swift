import Foundation
import Security

/// Adapter: `KeyedSecretStore` backed by the login Keychain (one generic password per key).
@MainActor
final class KeychainKeyedSecretStore: KeyedSecretStore {
    private let service: String

    init(service: String = "com.freya.app.mcp-servers") {
        self.service = service
    }

    private func identity(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service,
         kSecAttrAccount: key]
    }

    func secret(for key: String) -> String? {
        var query = identity(key)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setSecret(_ value: String, for key: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(identity(key) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = identity(key)
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    func removeSecret(for key: String) {
        SecItemDelete(identity(key) as CFDictionary)
    }
}
