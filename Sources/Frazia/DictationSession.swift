import Foundation
import CryptoKit
import Security
import LocalAuthentication

enum DictationRetention: String, CaseIterable, Identifiable, Sendable {
    case off, oneDay, sevenDays
    var id: Self { self }
    var title: String {
        switch self {
        case .off: return String(localized: "Off — memory only")
        case .oneDay: return String(localized: "Audio and text for 24 hours")
        case .sevenDays: return String(localized: "Text for 7 days, audio for 24 hours")
        }
    }
    var textLifetime: TimeInterval { self == .sevenDays ? 7 * 86400 : 86400 }
}

struct SavedRecognitionConfig: Codable, Equatable, Sendable {
    let provider: STTProvider
    let model: String
    let language: String
    let endpoint: String?
    let endpointWasRedacted: Bool

    init(provider: STTProvider, model: String, language: String, endpoint: String? = nil) {
        self.provider = provider; self.model = model; self.language = language
        if let endpoint {
            var parts = URLComponents(string: endpoint)
            let sensitive = parts?.user != nil || parts?.password != nil || parts?.query != nil || parts?.fragment != nil
            parts?.user = nil; parts?.password = nil; parts?.query = nil; parts?.fragment = nil
            self.endpoint = parts?.url?.absoluteString
            endpointWasRedacted = sensitive || parts?.host == nil
        } else { self.endpoint = nil; endpointWasRedacted = false }
    }
}

struct SavedDictation: Codable, Identifiable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case recording, recorded, recognizing, ready, interrupted, failed, cancelled, insertionRequested
        var title: String {
            switch self {
            case .recording: return String(localized: "Recording")
            case .recorded: return String(localized: "Audio ready")
            case .recognizing: return String(localized: "Recognizing")
            case .ready: return String(localized: "Text ready")
            case .interrupted: return String(localized: "Dictation interrupted")
            case .failed: return String(localized: "Recognition failed")
            case .cancelled: return String(localized: "Recognition cancelled")
            case .insertionRequested: return String(localized: "Insertion requested")
            }
        }
    }
    var schemaVersion = 2
    let id: UUID
    let createdAt: Date
    var updatedAt: Date
    let config: SavedRecognitionConfig
    var status: Status = .recording
    var rawText: String?
    var text: String?
    var audioBytes = 0
    var attempts = 0
    var isPartial = false
    var failureCode: String?
    var insertionCode: String?
    var insertionReason: InsertionReason?
    var typingProgress: TypingProgress?
    /// The app that was frontmost when the dictation started (name and bundle
    /// ID only, never document content).
    var targetApp: TargetApp?
    /// How many times the text was pasted again with Paste Last Dictation.
    var repeatPastes = 0
    /// Non-empty final text, or the raw transcript when processing failed.
    var bestText: String? {
        for candidate in [text, rawText] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return candidate }
        }
        return nil
    }
    var insertionOutcome: InsertionOutcome? {
        switch insertionCode {
        case "inserted": return .inserted
        case "attemptedUnverified": return .attemptedUnverified
        case "requiresManualCopy": return .requiresManualCopy(insertionReason ?? .unknownTarget)
        case "failed": return .failed(insertionReason ?? .unknownTarget)
        case "typingInterrupted":
            guard let typingProgress, typingProgress.isValid else { return .attemptedUnverified }
            return .typingInterrupted(typingProgress, insertionReason ?? .unknownTarget)
        default: return nil
        }
    }
    var displayStatus: String {
        if failureCode == "speech-review", insertionOutcome == nil { return String(localized: "Review text") }
        switch insertionOutcome {
        case .inserted: return String(localized: "Text inserted")
        case .attemptedUnverified: return String(localized: "Insertion not confirmed")
        case .typingInterrupted: return String(localized: "Typing stopped")
        case .requiresManualCopy, .failed: return String(localized: "Copy text manually")
        default: return status.title
        }
    }
    enum HistoryStatus: Equatable, Sendable {
        case inserted, notInserted, interrupted, failed, unconfirmed, inProgress, ready
        var title: String {
            switch self {
            case .inserted: return String(localized: "Inserted")
            case .notInserted: return String(localized: "Not inserted")
            case .interrupted: return String(localized: "Interrupted")
            case .failed: return String(localized: "Error")
            case .unconfirmed: return String(localized: "Unconfirmed")
            case .inProgress: return String(localized: "In progress")
            case .ready: return String(localized: "Text ready")
            }
        }
    }
    /// One status per history row: the insertion result wins over the
    /// recognition state, so a recovered-then-pasted dictation reads Inserted.
    var historyStatus: HistoryStatus {
        switch insertionOutcome {
        case .inserted?: return .inserted
        case .attemptedUnverified?: return .unconfirmed
        case .requiresManualCopy?, .failed?: return .notInserted
        case .typingInterrupted?: return .interrupted
        case nil: break
        }
        switch status {
        case .interrupted, .cancelled: return .interrupted
        case .failed: return .failed
        case .recording, .recorded, .recognizing: return .inProgress
        case .ready, .insertionRequested: return .ready
        }
    }
    // Runtime flags are deliberately excluded from the on-disk schema.
    var isDurable = false
    var storageWarning: String?
    var duration: TimeInterval { Double(audioBytes) / 32000 }

    init(id: UUID, createdAt: Date, config: SavedRecognitionConfig) {
        self.id = id; self.createdAt = createdAt; updatedAt = createdAt; self.config = config
    }
    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, createdAt, updatedAt, config, status, rawText, text, audioBytes, attempts, isPartial, failureCode, insertionCode, insertionReason, typingProgress
        case targetApp, repeatPastes
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard (1...2).contains(version) else { throw SessionStoreError.futureSchema }
        schemaVersion = version
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        config = try c.decode(SavedRecognitionConfig.self, forKey: .config)
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .interrupted
        rawText = try c.decodeIfPresent(String.self, forKey: .rawText)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        audioBytes = try c.decodeIfPresent(Int.self, forKey: .audioBytes) ?? 0
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        isPartial = try c.decodeIfPresent(Bool.self, forKey: .isPartial) ?? false
        failureCode = try c.decodeIfPresent(String.self, forKey: .failureCode)
        insertionCode = try c.decodeIfPresent(String.self, forKey: .insertionCode)
        insertionReason = try c.decodeIfPresent(String.self, forKey: .insertionReason).flatMap(InsertionReason.init(rawValue:))
        typingProgress = try? c.decodeIfPresent(TypingProgress.self, forKey: .typingProgress)
        targetApp = try? c.decodeIfPresent(TargetApp.self, forKey: .targetApp)
        repeatPastes = (try? c.decodeIfPresent(Int.self, forKey: .repeatPastes)) ?? 0
    }
}

struct TargetApp: Codable, Equatable, Sendable {
    var name: String?
    var bundleID: String?
}

enum SessionStoreError: Error, LocalizedError {
    case unavailable, deletionFailed, keyUnavailable, futureSchema, missing, busy, quota, audioLimit, unsafeEndpoint, recoveryCapacity
    var errorDescription: String? {
        switch self {
        case .deletionFailed: return String(localized: "Some dictations could not be deleted. Check disk access and try again; their files may remain on this Mac.")
        case .keyUnavailable: return String(localized: "Saved dictations could not be unlocked. Check Keychain access; existing files have been preserved.")
        case .futureSchema: return String(localized: "Some dictations use a newer format. Update Frazia to open them; their files have been preserved.")
        case .missing: return String(localized: "This dictation or its audio is no longer available.")
        case .busy: return String(localized: "Finish or cancel the active dictation before changing saved data.")
        case .quota: return String(localized: "Dictation storage is full. Delete unneeded dictations or turn saving off. Copy unsaved text before quitting.")
        case .recoveryCapacity: return String(localized: "Recording cannot start because recovery memory is full. Delete dictations you no longer need, then try again.")
        case .audioLimit: return String(localized: "This dictation reached the 64 MB audio limit. Its confirmed portion remains available.")
        case .unsafeEndpoint: return String(localized: "The original endpoint included credentials or URL parameters and cannot be reused safely. Start a new dictation with a credential-free endpoint.")
        case .unavailable: return String(localized: "This dictation could not be saved. Keep Frazia open and copy its text before quitting.")
        }
    }
}

protocol SessionKeyProviding: Sendable {
    func key(createIfMissing: Bool) throws -> SymmetricKey
}

/// Revoked synchronously on MainActor, checked on the persistence queue before
/// acquiring a retry. A cancelled Task must never re-acquire a saved UUID.
final class SessionLease: @unchecked Sendable {
    private let lock = NSLock()
    private var revoked = false
    func cancel() { lock.withLock { revoked = true } }
    func check() throws { if lock.withLock({ revoked }) { throw CancellationError() } }
    func withActive<T>(_ work: () -> T) throws -> T {
        try lock.withLock { if revoked { throw CancellationError() }; return work() }
    }
}

struct SystemSessionKey: SessionKeyProviding {
    static let account = "dictation-encryption-v1"
    private let client: any KeychainClient

    init(client: any KeychainClient = SystemKeychainClient()) {
        self.client = client
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainStore.service,
            kSecAttrAccount as String: Self.account,
        ]
    }

    private func silentQuery(returnData: Bool = false) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = baseQuery()
        query[kSecUseAuthenticationContext as String] = context
        if returnData {
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
        }
        return query
    }

    private func isACLRejection(_ status: OSStatus) -> Bool {
        status == errSecInteractionNotAllowed
            || status == errSecAuthFailed
            || status == errSecInvalidOwnerEdit
            || status == errSecNoAccessForItem
    }

    private func addNewKey() throws -> (key: SymmetricKey, status: OSStatus) {
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        var attributes = baseQuery()
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = client.add(attributes as CFDictionary)
        return (key, status)
    }

    private func replaceOrphanedKey() throws -> SymmetricKey {
        var deleted = client.delete(silentQuery() as CFDictionary)
        if isACLRejection(deleted) {
            deleted = client.delete(baseQuery() as CFDictionary)
        }
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
            throw SessionStoreError.keyUnavailable
        }
        let created = try addNewKey()
        guard created.status == errSecSuccess else { throw SessionStoreError.keyUnavailable }
        return created.key
    }

    func key(createIfMissing: Bool) throws -> SymmetricKey {
        var result: CFTypeRef?
        let status = client.copy(silentQuery(returnData: true) as CFDictionary, result: &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        // Existing encrypted files on disk must never be orphaned by rotating the key.
        guard createIfMissing else { throw SessionStoreError.keyUnavailable }

        if isACLRejection(status) {
            return try replaceOrphanedKey()
        }
        guard status == errSecItemNotFound else { throw SessionStoreError.keyUnavailable }

        let created = try addNewKey()
        if created.status == errSecDuplicateItem {
            var retryResult: CFTypeRef?
            let retryStatus = client.copy(silentQuery(returnData: true) as CFDictionary, result: &retryResult)
            if retryStatus == errSecSuccess, let data = retryResult as? Data, data.count == 32 {
                return SymmetricKey(data: data)
            }
            if isACLRejection(retryStatus) {
                return try replaceOrphanedKey()
            }
            throw SessionStoreError.keyUnavailable
        }
        guard created.status == errSecSuccess else { throw SessionStoreError.keyUnavailable }
        return created.key
    }
}
