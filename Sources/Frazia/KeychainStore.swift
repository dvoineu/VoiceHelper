import Foundation
import Security
import LocalAuthentication

protocol KeychainClient {
    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus
    func add(_ attributes: CFDictionary) -> OSStatus
    func delete(_ query: CFDictionary) -> OSStatus
    func copy(_ query: CFDictionary, result: UnsafeMutablePointer<CFTypeRef?>) -> OSStatus
}

struct SystemKeychainClient: KeychainClient {
    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus { SecItemUpdate(query, attributes) }
    func add(_ attributes: CFDictionary) -> OSStatus { SecItemAdd(attributes, nil) }
    func delete(_ query: CFDictionary) -> OSStatus { SecItemDelete(query) }
    func copy(_ query: CFDictionary, result: UnsafeMutablePointer<CFTypeRef?>) -> OSStatus { SecItemCopyMatching(query, result) }
}

enum KeychainStore {
    static var service: String { AppIdentity.keychainService() }
    struct StorageError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? String(localized: "Error \(status)")
            return String(localized: "Could not save the API key to Keychain. \(detail)")
        }
    }

    private static func query(for key: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: key,
                kSecUseAuthenticationContext as String: context]
    }

    /// Update atomically. A failed replacement must leave the old key intact.
    static func set(_ value: String, forKey key: String, client: any KeychainClient = SystemKeychainClient()) throws {
        let lookup = query(for: key)
        if value.isEmpty {
            let status = client.delete(lookup as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError(status: status) }
            return
        }
        let data = Data(value.utf8)
        var status = client.update(lookup as CFDictionary, attributes: [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = lookup
            attributes.removeValue(forKey: kSecUseAuthenticationContext as String)
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = client.add(attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw StorageError(status: status) }
    }

    static func get(_ key: String, client: any KeychainClient = SystemKeychainClient()) -> String {
        var lookup = query(for: key)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = client.copy(lookup as CFDictionary, result: &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status != errSecItemNotFound { log("keychain: read failed (status \(status))") }
            return ""
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
