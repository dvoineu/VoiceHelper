import Foundation
import Security
import LocalAuthentication

protocol KeychainClient: Sendable {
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

    private static func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    private static func silentQuery(for key: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = baseQuery(for: key)
        query[kSecUseAuthenticationContext as String] = context
        return query
    }

    private static func isACLRejection(_ status: OSStatus) -> Bool {
        status == errSecInteractionNotAllowed
            || status == errSecAuthFailed
            || status == errSecInvalidOwnerEdit
            || status == errSecNoAccessForItem
    }

    private static func silentCopyStatus(for key: String, client: any KeychainClient) -> OSStatus {
        var lookup = silentQuery(for: key)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return client.copy(lookup as CFDictionary, result: &result)
    }

    /// Update atomically. A failed replacement must leave the old key intact, while an explicit
    /// user save or clear after a code-signature transition can recover from a stale Keychain ACL.
    static func set(_ value: String, forKey key: String, client: any KeychainClient = SystemKeychainClient()) throws {
        let silentLookup = silentQuery(for: key)
        let interactiveLookup = baseQuery(for: key)
        if value.isEmpty {
            var status = client.delete(silentLookup as CFDictionary)
            if isACLRejection(status) {
                status = client.delete(interactiveLookup as CFDictionary)
            }
            guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError(status: status) }
            return
        }

        let data = Data(value.utf8)
        let updateAttributes = [kSecValueData as String: data] as CFDictionary
        var addAttributes = interactiveLookup
        addAttributes[kSecValueData as String] = data
        addAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        var status = client.update(silentLookup as CFDictionary, attributes: updateAttributes)
        if status == errSecItemNotFound {
            status = client.add(addAttributes as CFDictionary)
            if status != errSecDuplicateItem {
                guard status == errSecSuccess else { throw StorageError(status: status) }
                return
            }
            status = errSecInteractionNotAllowed
        }

        if isACLRejection(status) {
            status = client.update(interactiveLookup as CFDictionary, attributes: updateAttributes)
            if status == errSecSuccess {
                let verifyStatus = silentCopyStatus(for: key, client: client)
                if isACLRejection(verifyStatus) {
                    let deleted = client.delete(interactiveLookup as CFDictionary)
                    if deleted == errSecSuccess || deleted == errSecItemNotFound {
                        status = client.add(addAttributes as CFDictionary)
                    }
                }
            } else if status == errSecAuthFailed || status == errSecInvalidOwnerEdit || status == errSecNoAccessForItem {
                let deleted = client.delete(interactiveLookup as CFDictionary)
                guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
                    throw StorageError(status: status)
                }
                status = client.add(addAttributes as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw StorageError(status: status) }
    }

    static func get(_ key: String, client: any KeychainClient = SystemKeychainClient()) -> String {
        var lookup = silentQuery(for: key)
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
