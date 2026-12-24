import XCTest
import CryptoKit
@testable import Frazia

final class SessionStoreTests: XCTestCase {
    func testQuotaMatchesFilesAfterAppendReplacementExpiryDeletionAndReload() async throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = SessionTestClock()
        let store = SessionStore(directory: root, retention: .sevenDays, keyProvider: FixtureSessionKey(), now: { clock.date })
        let config = SavedRecognitionConfig(provider: .local, model: "tiny", language: "en")
        let row = try await store.begin(config: config)
        store.appendPCM(Data(repeating: 1, count: 32000), to: row.id)
        await store.flush()
        try await assertDiskAccounting(store, scans: 1)
        let recording = AudioRecorder.Recording(samples: [Float](repeating: 0.1, count: 32000), duration: 2)
        _ = try await store.finishAudio(row.id, recording: recording)
        for size in [300, 8000, 100, 2] {
            _ = try await store.saveTranscript(row.id, raw: "raw", text: String(repeating: "a", count: size))
            try await assertDiskAccounting(store, scans: 1)
        }
        await store.release(row.id)
        clock.advance(86401)
        let expired = try await store.list()
        XCTAssertEqual(expired.first?.audioBytes, 0)
        try await assertDiskAccounting(store, scans: 1)
        // A restart must include unrecognized files in the quota. Only files
        // inside the deleted session may be subtracted when it is removed.
        let nested = root.appendingPathComponent(row.id.uuidString).appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 123).write(to: nested.appendingPathComponent("state.bin"))
        try Data(repeating: 2, count: 456).write(to: root.appendingPathComponent("other"))
        let reopened = SessionStore(directory: root, retention: .sevenDays, keyProvider: FixtureSessionKey(), now: { clock.date })
        let restored = try await reopened.list()
        XCTAssertEqual(restored.first?.text, "aa")
        try await assertDiskAccounting(reopened, scans: 1)
        try await reopened.delete(row.id)
        try await assertDiskAccounting(reopened, scans: 1)
        XCTAssertEqual(try onDiskBytes(root), 456)
        let draft = try await reopened.begin(config: config)
        reopened.discardRecording(draft.id)
        try await assertDiskAccounting(reopened, scans: 1)
    }

    func testQuotaReconcilesAfterAmbiguousWriteAndKeepsPriorHistory() async throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = SavedRecognitionConfig(provider: .local, model: "tiny", language: "en")
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), maxBytes: 24000,
                                 fault: { point, _ in
            if point == .afterAppend { throw CocoaError(.fileWriteOutOfSpace) }
        })
        let first = try await store.begin(config: config)
        _ = try await store.saveTranscript(first.id, raw: "keep", text: "keep")
        await store.release(first.id)
        let second = try await store.begin(config: config)
        store.appendPCM(Data(repeating: 0, count: 16000), to: second.id)
        await store.flush()
        let invalidated = try await store.quotaScanMetrics()
        XCTAssertNil(invalidated.used)
        await store.release(second.id)
        let third = try await store.begin(config: config)
        XCTAssertTrue(third.isDurable)
        try await assertDiskAccounting(store, scans: 2)
        let large = String(repeating: "x", count: 10000)
        let fallback = try await store.saveTranscript(third.id, raw: large, text: large)
        XCTAssertFalse(fallback.isDurable)
        XCTAssertEqual(fallback.bestText, large)
        XCTAssertNotNil(fallback.storageWarning)
        await store.release(third.id)
        let restored = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(restored.first(where: { $0.id == first.id })?.bestText, "keep")
        XCTAssertEqual(restored.first(where: { $0.id == second.id })?.audioBytes, 16000)
        XCTAssertLessThanOrEqual(try onDiskBytes(root), 24000)
    }

    private func onDiskBytes(_ root: URL) throws -> Int {
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var total = 0
        for case let file as URL in files {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            if attributes[.type] as? FileAttributeType == .typeRegular { total += (attributes[.size] as? NSNumber)?.intValue ?? 0 }
        }
        return total
    }

    private func assertDiskAccounting(_ store: SessionStore, scans: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        let metrics = try await store.quotaScanMetrics()
        XCTAssertEqual(metrics.count, scans, file: file, line: line)
        XCTAssertEqual(metrics.used, try onDiskBytes(store.directory), file: file, line: line)
    }

    func testStoppedAudioAndTranscriptSurviveNewStoreWithoutCredentials() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let item = try await store.begin(config: .init(provider: .openai, model: "original-model", language: "ru", endpoint: "https://example.invalid/v1"))
        _ = try await store.finishAudio(item.id, recording: audio)
        _ = try await store.markRecognizing(item.id)
        _ = try await store.saveTranscript(item.id, raw: "исходный", text: "Готовый текст")
        await store.release(item.id)
        let reopened = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let rows = try await reopened.list()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id, item.id)
        XCTAssertEqual(rows[0].text, "Готовый текст")
        XCTAssertEqual(rows[0].config.model, "original-model")
        let restoredAudio = try await reopened.audio(item.id)
        XCTAssertEqual(restoredAudio.samples.count, audio.samples.count)
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path)
        for file in files {
            let path = root.appendingPathComponent(file)
            if let bytes = try? Data(contentsOf: path) {
                XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("Готовый текст"))
                XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("original-model"))
            }
        }
    }

    func testCrashDuringRecordingRecoversConfirmedPrefixAsInterrupted() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        store.appendPCM(Data(repeating: 1, count: 32000), to: row.id)
        await store.flush()
        let other = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let recovered = try await other.list()
        XCTAssertEqual(recovered.first?.status, .interrupted)
        XCTAssertEqual(recovered.first?.id, row.id)
        let prefix = try await other.audio(row.id)
        XCTAssertEqual(prefix.samples.count, 16000)
    }

    func testOffModeWritesNoDirectoryOrKeyAndStillAllowsRAMCopy() async throws {
        let root = tempRoot()
        let store = SessionStore(directory: root, retention: .off, keyProvider: RejectSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.finishAudio(row.id, recording: audio)
        let ready = try await store.saveTranscript(row.id, raw: "raw", text: "copy me")
        XCTAssertFalse(ready.isDurable)
        XCTAssertEqual(ready.text, "copy me")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testTornAudioAndCorruptStateRecoverHeaderAndAuthenticatedPrefix() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        store.appendPCM(Data(repeating: 3, count: 32000), to: row.id); await store.flush()
        let folder = root.appendingPathComponent(row.id.uuidString)
        try Data("corrupt state".utf8).write(to: folder.appendingPathComponent("state.bin"))
        let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("audio.bin"))
        try handle.seekToEnd(); try handle.write(contentsOf: Data([0xff, 0xff, 0xff])); try handle.close()
        let recovered = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(recovered.first?.id, row.id)
        XCTAssertEqual(recovered.first?.audioBytes, 32000)
        XCTAssertEqual(recovered.first?.status, .interrupted)
        XCTAssertEqual(recovered.first?.isPartial, true)
    }

    func testDiskFullKeepsPreviousTextAndRAMCopyOfNewResult() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let failures = SessionFaultSwitch()
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), fault: { try failures.check($0, $1) })
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.finishAudio(row.id, recording: audio)
        _ = try await store.saveTranscript(row.id, raw: "first", text: "first")
        failures.enable()
        let fallback = try await store.saveTranscript(row.id, raw: "new", text: "new copy")
        XCTAssertEqual(fallback.text, "new copy")
        XCTAssertFalse(fallback.isDurable)
        XCTAssertNotNil(fallback.storageWarning)
        let reopened = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(reopened.first?.text, "first")
    }

    func testRetentionExpiresAudioBeforeTextAndShorterPolicyDeletesFiles() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let clock = SessionTestClock()
        let store = SessionStore(directory: root, retention: .sevenDays, keyProvider: FixtureSessionKey(), now: { clock.date })
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.finishAudio(row.id, recording: audio)
        _ = try await store.saveTranscript(row.id, raw: "text", text: "text"); await store.release(row.id)
        clock.advance(2 * 86400)
        let textOnly = try await store.list()
        XCTAssertEqual(textOnly.first?.text, "text")
        XCTAssertEqual(textOnly.first?.audioBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(row.id.uuidString + "/audio.bin").path))
        try await store.changeRetention(.oneDay)
        let expired = try await store.list()
        XCTAssertTrue(expired.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(row.id.uuidString).path))
    }

    func testMissingKeyDoesNotRegenerateOrEraseFiles() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        let state = root.appendingPathComponent(row.id.uuidString + "/state.bin")
        let before = try Data(contentsOf: state)
        do { _ = try await SessionStore(directory: root, retention: .oneDay, keyProvider: MissingSessionKey()).list(); XCTFail("Missing key was ignored") }
        catch { XCTAssertTrue(error is SessionStoreError) }
        XCTAssertEqual(try Data(contentsOf: state), before)
    }

    func testLegacySchemaMigratesAndFutureSchemaIsPreserved() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        var row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        let state = root.appendingPathComponent(row.id.uuidString + "/state.bin")
        let key = try FixtureSessionKey().key(createIfMissing: false)
        row.schemaVersion = 1
        try AES.GCM.seal(JSONEncoder().encode(row), using: key).combined!.write(to: state)
        let migrated = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(migrated.first?.schemaVersion, 2)
        let persisted = try JSONDecoder().decode(SavedDictation.self, from: AES.GCM.open(AES.GCM.SealedBox(combined: Data(contentsOf: state)), using: key))
        XCTAssertEqual(persisted.schemaVersion, 2)
        row.schemaVersion = 99
        let future = try AES.GCM.seal(JSONEncoder().encode(row), using: key).combined!
        try future.write(to: state)
        let newStore = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let unsupported = try await newStore.list()
        XCTAssertTrue(unsupported.isEmpty)
        let warnings = await newStore.warnings()
        XCTAssertFalse(warnings.isEmpty)
        XCTAssertEqual(try Data(contentsOf: state), future)
    }

    func testCancelledDraftCannotBeResurrectedByQueuedAudio() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        store.appendPCM(Data(repeating: 1, count: 32000), to: row.id)
        store.discardRecording(row.id)
        store.appendPCM(Data(repeating: 1, count: 32000), to: row.id)
        await store.flush()
        let reopened = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertTrue(reopened.isEmpty)
    }

    func testEndpointSnapshotNeverKeepsURLCredentialsOrQuery() {
        let config = SavedRecognitionConfig(provider: .openai, model: "fixture", language: "en", endpoint: "https://user:private@example.invalid/v1?api_key=secret#private")
        XCTAssertEqual(config.endpoint, "https://example.invalid/v1")
        XCTAssertTrue(config.endpointWasRedacted)
    }

    func testQuotaAndUnavailableKeyStillAllowUnsavedResult() async throws {
        for quota in [1, 256 * 1024 * 1024] {
            let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
            let keyProvider: any SessionKeyProviding = quota == 1 ? FixtureSessionKey() : RejectSessionKeyForFallback()
            let store = SessionStore(directory: root, retention: .oneDay, keyProvider: keyProvider, maxBytes: quota)
            let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
            _ = try await store.finishAudio(row.id, recording: audio)
            _ = try await store.markRecognizing(row.id)
            let text = try await store.saveTranscript(row.id, raw: "copy", text: "copy")
            XCTAssertEqual(text.text, "copy"); XCTAssertFalse(text.isDurable)
            let visible = try await store.list()
            XCTAssertEqual(visible.first?.id, row.id)
        }
    }

    func testOptOutDeletesFilesAndPreventsLateAudio() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.finishAudio(row.id, recording: audio); await store.release(row.id)
        try await store.changeRetention(.off)
        store.appendPCM(Data(repeating: 1, count: 32000), to: row.id); await store.flush()
        let rows = try await store.list()
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testCorruptCurrentStateNeverReplacesLastGoodFallbackOnWriteFailure() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.saveTranscript(row.id, raw: "safe text", text: "safe text")
        await store.release(row.id, insertionRequested: true) // rotates text into previous
        try Data("corrupt".utf8).write(to: root.appendingPathComponent(row.id.uuidString + "/state.bin"))
        let failing = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), fault: { point, url in
            if point == .atomicWrite, url.lastPathComponent == "state.bin" { throw CocoaError(.fileWriteOutOfSpace) }
        })
        _ = try await failing.markRecognizing(row.id)
        let recovered = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(recovered.first?.text, "safe text")
    }

    func testUnreadableAudioDoesNotHideSavedText() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.finishAudio(row.id, recording: audio)
        _ = try await store.saveTranscript(row.id, raw: "available", text: "available"); await store.release(row.id)
        let failing = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), fault: { point, url in
            if point == .read, url.lastPathComponent == "audio.bin" { throw CocoaError(.fileReadNoPermission) }
        })
        let recovered = try await failing.list()
        XCTAssertEqual(recovered.first?.text, "available"); XCTAssertEqual(recovered.first?.audioBytes, 0)
    }

    func testExpiredUndeletableRowDoesNotBlockNewRAMResult() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let clock = SessionTestClock()
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), now: { clock.date })
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        await store.release(row.id); clock.advance(2 * 86400)
        let failing = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), now: { clock.date }, fault: { point, _ in
            if point == .remove { throw CocoaError(.fileWriteNoPermission) }
        })
        let next = try await failing.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await failing.markRecognizing(next.id)
        _ = try await failing.saveTranscript(next.id, raw: "new", text: "new")
        let records = try await failing.list(); XCTAssertTrue(records.contains { $0.id == next.id && $0.text == "new" })
    }

    func testCancelledLeaseCannotSaveReleaseOrAcquireNewRetry() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        let oldLease = SessionLease(); oldLease.cancel()
        do { _ = try await store.markRecognizing(row.id, lease: oldLease); XCTFail("Stale lease acquired") } catch { XCTAssertTrue(error is CancellationError) }
        _ = try await store.markRecognizing(row.id)
        do { _ = try await store.saveTranscript(row.id, raw: "late", text: "late", lease: oldLease); XCTFail("Stale lease saved") } catch { XCTAssertTrue(error is CancellationError) }
        await store.release(row.id, lease: oldLease)
        // An old release must not release the currently running attempt.
        do { _ = try await store.markRecognizing(row.id); XCTFail("Old release cleared active") } catch { XCTAssertTrue(error is SessionStoreError) }
        let rows = try await store.list(); XCTAssertNil(rows.first?.text)
    }

    func testAdmissionDropFreezesJournalInsteadOfConcatenatingAcrossGap() async throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        store.appendPCM(Data(repeating: 1, count: 32000), to: row.id); await store.flush()
        store.appendPCM(Data(repeating: 2, count: 300000), to: row.id) // exceeds admission limit
        store.appendPCM(Data(repeating: 3, count: 32000), to: row.id); await store.flush()
        let restored = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(restored.first?.audioBytes, 32000)
        XCTAssertTrue(restored.first?.isPartial == true)
    }

    func testPermissionsBackupExclusionAndCheckpointFaultBoundaries() async throws {
        for point in [SessionIOPoint.atomicWrite, .afterAtomicWrite] {
            let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
            let switcher = SessionFaultSwitch()
            let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), fault: { p, u in
                if p == point { try switcher.check(.atomicWrite, u) }
            })
            let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
            _ = try await store.finishAudio(row.id, recording: audio)
            _ = try await store.saveTranscript(row.id, raw: "old", text: "old")
            switcher.enable()
            let fallback = try await store.saveTranscript(row.id, raw: "new", text: "new")
            XCTAssertEqual(fallback.text, "new")
            let metrics = try await store.quotaScanMetrics()
            XCTAssertNil(metrics.used)
            let recovered = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
            XCTAssertEqual(recovered.first?.text, point == .atomicWrite ? "old" : "new")
            let folder = root.appendingPathComponent(row.id.uuidString)
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("state.bin").path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
    }

    private var audio: AudioRecorder.Recording { .init(samples: [Float](repeating: 0.1, count: 16000), duration: 1) }
    private func tempRoot() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("frazia-session-\(UUID())") }
}

private struct MissingSessionKey: SessionKeyProviding {
    func key(createIfMissing: Bool) throws -> SymmetricKey {
        XCTAssertFalse(createIfMissing, "Existing data must never silently get a new key")
        throw SessionStoreError.keyUnavailable
    }
}
private struct RejectSessionKeyForFallback: SessionKeyProviding {
    func key(createIfMissing: Bool) throws -> SymmetricKey { throw SessionStoreError.keyUnavailable }
}
private final class SessionFaultSwitch: @unchecked Sendable {
    private let lock = NSLock(); private var enabled = false
    func enable() { lock.withLock { enabled = true } }
    func check(_ point: SessionIOPoint, _ url: URL) throws {
        if lock.withLock({ enabled }), point == .atomicWrite, url.lastPathComponent == "state.bin" { throw CocoaError(.fileWriteOutOfSpace) }
    }
}
private final class SessionTestClock: @unchecked Sendable {
    private let lock = NSLock(); private var value = Date(timeIntervalSince1970: 1800000000)
    var date: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

struct FixtureSessionKey: SessionKeyProviding {
    func key(createIfMissing: Bool) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: 42, count: 32)) }
}
private struct RejectSessionKey: SessionKeyProviding {
    func key(createIfMissing: Bool) throws -> SymmetricKey { XCTFail("Off mode accessed Keychain"); throw CocoaError(.fileReadNoPermission) }
}
