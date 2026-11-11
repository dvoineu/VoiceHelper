import XCTest
import CryptoKit
import LocalAuthentication
import Security
@testable import Frazia

final class KeychainStoreTests: XCTestCase {
    func testGetAlwaysUsesNonInteractiveContextAndNeverThrowsOnACLRejection() {
        for failure in [errSecInteractionNotAllowed, errSecAuthFailed] {
            let client = RecordingKeychainClient()
            client.onCopy = { query in
                XCTAssertTrue(Self.hasNonInteractiveContext(query), "Startup reads must forbid Keychain prompts")
                return (failure, nil)
            }
            XCTAssertEqual(KeychainStore.get("openai_api_key", client: client), "")
            XCTAssertEqual(client.operations, [.copy(silent: true)])
        }
    }

    func testSetSameSignatureUpdatesSilentlyWithoutPromptsOrRecreation() throws {
        let client = RecordingKeychainClient()
        try KeychainStore.set("sk-live-key", forKey: "openai_api_key", client: client)
        XCTAssertEqual(client.operations, [.update(silent: true)])
        XCTAssertEqual(client.lastStoredString, "sk-live-key")
    }

    func testSetRecoversViaInteractiveUpdateWhenAlwaysAllowGrantsSilentRead() throws {
        let client = RecordingKeychainClient()
        var interactiveApproved = false
        client.onUpdate = { query, _ in
            if Self.hasNonInteractiveContext(query) {
                return errSecInteractionNotAllowed
            }
            interactiveApproved = true
            return errSecSuccess
        }
        client.onCopy = { _ in
            interactiveApproved ? (errSecSuccess, Data("sk-updated".utf8)) : (errSecInteractionNotAllowed, nil)
        }

        try KeychainStore.set("sk-updated", forKey: "openai_api_key", client: client)
        XCTAssertEqual(
            client.operations,
            [.update(silent: true), .update(silent: false), .copy(silent: true)]
        )
        XCTAssertEqual(client.lastStoredString, "sk-updated")
    }

    func testSetReanchorsACLWhenOneTimeAllowLeavesSilentReadBlocked() throws {
        let client = RecordingKeychainClient()
        var recreated = false
        client.onUpdate = { query, _ in
            Self.hasNonInteractiveContext(query) ? errSecInteractionNotAllowed : errSecSuccess
        }
        client.onCopy = { _ in
            recreated ? (errSecSuccess, Data("sk-reanchored".utf8)) : (errSecInteractionNotAllowed, nil)
        }
        client.onAdd = { _ in
            recreated = true
            return errSecSuccess
        }

        try KeychainStore.set("sk-reanchored", forKey: "openai_api_key", client: client)
        XCTAssertEqual(
            client.operations,
            [
                .update(silent: true),
                .update(silent: false),
                .copy(silent: true),
                .delete(silent: false),
                .add,
            ]
        )
        XCTAssertEqual(client.lastStoredString, "sk-reanchored")
    }

    func testSetReplacesUnreadableLegacyItemWhenInteractiveUpdateFailsWithAuthError() throws {
        for interactiveFailure in [errSecAuthFailed, errSecInvalidOwnerEdit, errSecNoAccessForItem] {
            let client = RecordingKeychainClient()
            client.onUpdate = { query, _ in
                Self.hasNonInteractiveContext(query) ? errSecInteractionNotAllowed : interactiveFailure
            }
            try KeychainStore.set("dg-fresh-key", forKey: "deepgram_api_key", client: client)
            XCTAssertEqual(
                client.operations,
                [
                    .update(silent: true),
                    .update(silent: false),
                    .delete(silent: false),
                    .add,
                ]
            )
            XCTAssertEqual(client.lastStoredString, "dg-fresh-key")
        }
    }

    func testSetPreservesExistingItemWhenUserCancelsInteractivePrompt() {
        let client = RecordingKeychainClient()
        client.onUpdate = { query, _ in
            Self.hasNonInteractiveContext(query) ? errSecInteractionNotAllowed : errSecUserCanceled
        }
        XCTAssertThrowsError(try KeychainStore.set("sk-cancelled", forKey: "openai_api_key", client: client)) { error in
            XCTAssertEqual((error as? KeychainStore.StorageError)?.status, errSecUserCanceled)
        }
        XCTAssertEqual(client.operations, [.update(silent: true), .update(silent: false)])
    }

    func testClearKeyFallsBackToInteractiveDeleteAfterSignatureChange() throws {
        for aclStatus in [errSecInteractionNotAllowed, errSecAuthFailed] {
            let client = RecordingKeychainClient()
            client.onDelete = { query in
                Self.hasNonInteractiveContext(query) ? aclStatus : errSecSuccess
            }
            try KeychainStore.set("", forKey: "openai_api_key", client: client)
            XCTAssertEqual(client.operations, [.delete(silent: true), .delete(silent: false)])
        }
    }

    func testSystemSessionKeyNeverDeletesOrRotatesWhenEncryptedFilesExist() {
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecItemNotFound] {
            let client = RecordingKeychainClient()
            client.onCopy = { _ in (status, nil) }
            let provider = SystemSessionKey(client: client)

            XCTAssertThrowsError(try provider.key(createIfMissing: false)) { error in
                XCTAssertEqual(error as? SessionStoreError, .keyUnavailable)
            }
            XCTAssertEqual(client.operations, [.copy(silent: true)], "Existing encrypted sessions must never lose their key")
        }
    }

    func testSystemSessionKeyRecoversOrphanedACLItemWhenSessionDirectoryIsEmpty() throws {
        for copyFailure in [errSecInteractionNotAllowed, errSecAuthFailed] {
            let client = RecordingKeychainClient()
            client.onCopy = { _ in (copyFailure, nil) }
            client.onDelete = { query in
                Self.hasNonInteractiveContext(query) ? errSecInteractionNotAllowed : errSecSuccess
            }
            let provider = SystemSessionKey(client: client)

            let recovered = try provider.key(createIfMissing: true)
            XCTAssertEqual(recovered.withUnsafeBytes { $0.count }, 32)
            XCTAssertEqual(
                client.operations,
                [
                    .copy(silent: true),
                    .delete(silent: true),
                    .delete(silent: false),
                    .add,
                ]
            )
        }
    }

    func testSystemSessionKeyRecoversWhenAddCollidesWithStaleDuplicateItem() throws {
        let client = RecordingKeychainClient()
        var copyAttempt = 0
        var addAttempt = 0
        client.onCopy = { _ in
            copyAttempt += 1
            return copyAttempt == 1 ? (errSecItemNotFound, nil) : (errSecInteractionNotAllowed, nil)
        }
        client.onAdd = { _ in
            addAttempt += 1
            return addAttempt == 1 ? errSecDuplicateItem : errSecSuccess
        }
        client.onDelete = { query in
            Self.hasNonInteractiveContext(query) ? errSecInteractionNotAllowed : errSecSuccess
        }

        let recovered = try SystemSessionKey(client: client).key(createIfMissing: true)
        XCTAssertEqual(recovered.withUnsafeBytes { $0.count }, 32)
        XCTAssertEqual(
            client.operations,
            [
                .copy(silent: true),
                .add,
                .copy(silent: true),
                .delete(silent: true),
                .delete(silent: false),
                .add,
            ]
        )
    }

    func testSessionStoreReenablesDurableEncryptionAfterOptOutClearsUnreadableSessions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("frazia-acl-session-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        // Seed an opaque session folder encrypted under a former app signature's key.
        let orphanID = UUID()
        let orphanDir = root.appendingPathComponent(orphanID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        try Data("opaque".utf8).write(to: orphanDir.appendingPathComponent("state.bin"))

        let client = StatefulSessionKeychain(initialState: .staleSignature)
        let provider = SystemSessionKey(client: client)
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: provider)

        // With existing encrypted data on disk, SessionStore must NOT overwrite the key; it falls back to RAM.
        let whileLocked = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        XCTAssertFalse(whileLocked.isDurable)
        await store.release(whileLocked.id)
        XCTAssertEqual(client.deleteCalls, 0)

        // User explicitly turns retention Off (clearing opaque files) and turns retention back On.
        try await store.changeRetention(.off)
        try await store.changeRetention(.oneDay)
        XCTAssertGreaterThan(client.deleteCalls, 0)

        let fresh = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        XCTAssertTrue(fresh.isDurable)
        _ = try await store.markRecognizing(fresh.id)
        _ = try await store.saveTranscript(fresh.id, raw: "recovered", text: "recovered")
        await store.release(fresh.id)

        let reopened = try await SessionStore(directory: root, retention: .oneDay, keyProvider: provider).list()
        XCTAssertEqual(reopened.map(\.text), ["recovered"])
    }

    fileprivate static func hasNonInteractiveContext(_ query: CFDictionary) -> Bool {
        let dict = query as NSDictionary
        guard let context = dict[kSecUseAuthenticationContext as String] as? LAContext else {
            return false
        }
        return context.interactionNotAllowed
    }
}

private final class RecordingKeychainClient: KeychainClient, @unchecked Sendable {
    enum Operation: Equatable {
        case copy(silent: Bool)
        case update(silent: Bool)
        case delete(silent: Bool)
        case add
    }

    private let lock = NSLock()
    private(set) var operations: [Operation] = []
    private(set) var lastStoredData: Data?
    var lastStoredString: String? { lastStoredData.flatMap { String(data: $0, encoding: .utf8) } }

    var onCopy: ((CFDictionary) -> (OSStatus, Data?))?
    var onUpdate: ((CFDictionary, CFDictionary) -> OSStatus)?
    var onDelete: ((CFDictionary) -> OSStatus)?
    var onAdd: ((CFDictionary) -> OSStatus)?

    func copy(_ query: CFDictionary, result: UnsafeMutablePointer<CFTypeRef?>) -> OSStatus {
        let silent = KeychainStoreTests.hasNonInteractiveContext(query)
        lock.withLock { operations.append(.copy(silent: silent)) }
        if let onCopy {
            let (status, data) = onCopy(query)
            if status == errSecSuccess, let data {
                result.pointee = data as CFData
            }
            return status
        }
        return errSecItemNotFound
    }

    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
        let silent = KeychainStoreTests.hasNonInteractiveContext(query)
        lock.withLock { operations.append(.update(silent: silent)) }
        let status = onUpdate?(query, attributes) ?? errSecSuccess
        if status == errSecSuccess, let data = (attributes as NSDictionary)[kSecValueData as String] as? Data {
            lock.withLock { lastStoredData = data }
        }
        return status
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        let silent = KeychainStoreTests.hasNonInteractiveContext(query)
        lock.withLock { operations.append(.delete(silent: silent)) }
        return onDelete?(query) ?? errSecSuccess
    }

    func add(_ attributes: CFDictionary) -> OSStatus {
        lock.withLock { operations.append(.add) }
        let status = onAdd?(attributes) ?? errSecSuccess
        if status == errSecSuccess, let data = (attributes as NSDictionary)[kSecValueData as String] as? Data {
            lock.withLock { lastStoredData = data }
        }
        return status
    }
}

private final class StatefulSessionKeychain: KeychainClient, @unchecked Sendable {
    enum State {
        case empty
        case staleSignature
        case owned(Data)
    }

    private let lock = NSLock()
    private var state: State
    private(set) var deleteCalls = 0

    init(initialState: State) {
        self.state = initialState
    }

    func copy(_ query: CFDictionary, result: UnsafeMutablePointer<CFTypeRef?>) -> OSStatus {
        lock.withLock {
            switch state {
            case .empty:
                return errSecItemNotFound
            case .staleSignature:
                return errSecInteractionNotAllowed
            case .owned(let data):
                result.pointee = data as CFData
                return errSecSuccess
            }
        }
    }

    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
        errSecUnimplemented
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        let silent = KeychainStoreTests.hasNonInteractiveContext(query)
        return lock.withLock {
            switch state {
            case .empty:
                return errSecItemNotFound
            case .staleSignature:
                if silent { return errSecInteractionNotAllowed }
                deleteCalls += 1
                state = .empty
                return errSecSuccess
            case .owned:
                deleteCalls += 1
                state = .empty
                return errSecSuccess
            }
        }
    }

    func add(_ attributes: CFDictionary) -> OSStatus {
        lock.withLock {
            switch state {
            case .staleSignature, .owned:
                return errSecDuplicateItem
            case .empty:
                guard let data = (attributes as NSDictionary)[kSecValueData as String] as? Data else {
                    return errSecParam
                }
                state = .owned(data)
                return errSecSuccess
            }
        }
    }
}
