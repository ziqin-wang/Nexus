import Foundation
import Security

/// Storage for the few secrets NEXUS may hold (e.g. an HTTP check's auth header).
/// Secrets never enter JSON files, exports or logs.
public protocol SecretStore: Sendable {
    func secret(for key: String) -> String?
    func setSecret(_ value: String?, for key: String) throws
}

/// macOS Keychain, device-only, available after first unlock.
public struct KeychainSecretStore: SecretStore {
    public let service: String

    public init(service: String) {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func secret(for key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String?, for key: String) throws {
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(query(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw SQLiteError(code:status,message:"Keychain delete failed") }
            return
        }
        let update = SecItemUpdate(query(key) as CFDictionary,[kSecValueData as String:Data(value.utf8)] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw SQLiteError(code:update,message:"Keychain update failed") }
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw SQLiteError(code: status, message: "Keychain write failed") }
    }
}

public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let storage = LockedValue<[String: String]>([:])
    public init() {}
    public func secret(for key: String) -> String? { storage.value[key] }
    public func setSecret(_ value: String?, for key: String) throws {
        storage.withLock { $0[key] = value }
    }
}
