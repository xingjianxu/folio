import Foundation
import Security

/// Opaque secrets never pass through SettingsDocument, including during migration.
/// Keychain access can block, so keep it off the UI actor.
actor ProfileCredentials {
    static let shared = ProfileCredentials()

    enum Failure: LocalizedError {
        case unavailable

        var errorDescription: String? { "无法访问钥匙串中的连接凭据。" }
    }

    struct Account: Hashable {
        let profile: UUID
        let connection: UUID

        var query: [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "cn.bixlab.Folio.Native.connections",
                kSecAttrAccount as String: "\(profile.uuidString)/\(connection.uuidString)"
            ]
        }
    }

    func read(_ account: Account) throws -> Data? {
        var query = account.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure.unavailable }
        return data
    }

    func save(_ secret: Data, for account: Account) throws {
        let changes = [kSecValueData as String: secret]
        let status = SecItemUpdate(account.query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = account.query
            item[kSecValueData as String] = secret
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
        } else if status != errSecSuccess {
            throw Failure.unavailable
        }
    }

    func remove(_ account: Account) throws {
        let status = SecItemDelete(account.query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
}
