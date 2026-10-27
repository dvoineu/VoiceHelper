import XCTest
import AppKit
@testable import VoiceHelper

final class DictationRecoveryTests: XCTestCase {
    @MainActor
    func testCancellationWhileStopCheckpointIsBlockedKeepsFullAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh-stop-cancel-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let entered = expectation(description: "checkpoint entered")
        let gate = CheckpointGate(entered: entered)
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), fault: { try gate.check($0, $1) })
        let state = AppState(recorder: RecoveryRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in XCTFail("Cancelled checkpoint reached recognition"); return "" }, sessionStore: store)
        state.startDictation(); await state.waitForStartup(); gate.enable(); state.finishDictation()
        await fulfillment(of: [entered], timeout: 2)
        state.cancelDictation(); gate.unblock()
        await state.waitForCompletion(); await store.flush()
        let rows = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(rows.first?.audioBytes, 32000); XCTAssertEqual(rows.first?.status, .cancelled)
        state.shutdown()
    }

    @MainActor
    func testRAMOnlyResultCanBeCopiedToRealPasteboard() async throws {
        let board = NSPasteboard.general
        let original = board.pasteboardItems?.map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } } ?? []
        defer {
            board.clearContents()
            let items = original.map { data in let item = NSPasteboardItem(); for (type, bytes) in data { item.setData(bytes, forType: type) }; return item }
            board.writeObjects(items)
        }
        let library = DictationLibrary(store: nil)
        var row = SavedDictation(id: UUID(), createdAt: Date(), config: .init(provider: .local, model: "tiny", language: "en"))
        row.text = "Unsaved result survives for copy."
        await library.copyText(row)
        XCTAssertEqual(board.string(forType: .string), row.text); XCTAssertNil(library.error)
    }
    @MainActor
    func testImmediateRetryCancellationDoesNotReacquireSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh-cancel-retry-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.finishAudio(row.id, recording: .init(samples: [Float](repeating: 0.1, count: 16000), duration: 1))
        await store.release(row.id)
        var calls = 0
        let state = AppState(systemIntegration: false, recognize: { _, _ in calls += 1; return "retry" }, sessionStore: store)
        for _ in 0..<100 {
            state.retryDictation(row); state.cancelDictation(); await state.waitForCompletion()
        }
        XCTAssertEqual(calls, 0)
        try await store.delete(row.id)
        let records = try await store.list(); XCTAssertTrue(records.isEmpty)
        state.shutdown()
    }
    @MainActor
    func testAllProviderErrorsKeepAudioWithoutAutomaticRetry() async throws {
        let errors: [Error] = [TranscriptionError.http(401, "private"), TranscriptionError.http(429, "private"),
                               TranscriptionError.http(503, "private"), URLError(.notConnectedToInternet)]
        for error in errors {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh-network-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
            var calls = 0
            let state = AppState(recorder: RecoveryRecorder(), requestMicrophone: { true }, systemIntegration: false,
                recognize: { _, _ in calls += 1; throw error }, sessionStore: store)
            state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
            let rows = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
            XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows.first?.audioBytes, 32000); XCTAssertEqual(calls, 1)
            state.shutdown()
        }
    }

    @MainActor
    func testProcessingFailurePreservesRawCheckpoint() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh-process-text-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let state = AppState(recorder: RecoveryRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "raw checkpoint" }, processText: { _ in throw URLError(.timedOut) },
            insertText: { _, _, _, _, _ in XCTFail("Processing failed but text inserted"); return .attemptedUnverified }, sessionStore: store)
        state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
        let rows = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(rows.first?.rawText, "raw checkpoint"); state.shutdown()
    }

    @MainActor
    func testFailedDictationRetriesSameUUIDAndOriginalConfigWithoutInsertion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voicehelper-retry-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let firstStore = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        var calls = 0
        let first = AppState(recorder: RecoveryRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in calls += 1; throw TranscriptionError.http(503, "private-response-marker") }, sessionStore: firstStore)
        first.provider = .openai; first.openAIModel = "original-model"; first.openAIBaseURL = "https://original.invalid/v1"
        first.openAIKey = "old-fixture-key"
        first.startDictation(); await first.waitForStartup(); first.finishDictation(); await first.waitForCompletion()
        await first.dictations.refresh()
        let failed = try XCTUnwrap(first.dictations.records.first)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.failureCode, "http-503")
        XCTAssertEqual(calls, 1)

        let reopened = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        var inserted = false
        let next = AppState(recorder: RecoveryRecorder(), systemIntegration: false, recognize: { _, config in
            calls += 1
            XCTAssertEqual(config.provider, .openai)
            XCTAssertEqual(config.openAI.model, "original-model")
            XCTAssertEqual(config.openAI.baseURL, "https://original.invalid/v1")
            XCTAssertEqual(config.openAI.apiKey, "current-fixture-key")
            return "recovered text"
        }, insertText: { _, _, _, _, _ in inserted = true; return .attemptedUnverified }, sessionStore: reopened)
        next.openAIKey = "current-fixture-key"
        await next.dictations.refresh()
        XCTAssertEqual(calls, 1, "Relaunch must not issue an automatic paid retry")
        next.retryDictation(try XCTUnwrap(next.dictations.records.first))
        next.retryDictation(failed) // second click must not create a second request
        await next.waitForCompletion(); await next.dictations.refresh()
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(inserted)
        XCTAssertEqual(next.dictations.records.count, 1)
        XCTAssertEqual(next.dictations.records.first?.id, failed.id)
        XCTAssertEqual(next.dictations.records.first?.text, "recovered text")
        XCTAssertEqual(next.dictations.records.first?.attempts, 2)
        first.shutdown(); next.shutdown()
    }

    @MainActor
    func testInsertionFailureKeepsCompletedTranscriptBeforeError() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voicehelper-insert-recovery-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let state = AppState(recorder: RecoveryRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "ready before insertion" }, insertText: { _, _, _, _, _ in throw CocoaError(.fileWriteNoPermission) }, sessionStore: store)
        state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
        await state.dictations.refresh()
        let row = try XCTUnwrap(state.dictations.records.first)
        XCTAssertEqual(row.text, "ready before insertion")
        XCTAssertEqual(row.failureCode, "insertion")
        let recovered = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(recovered.first?.text, row.text)
        state.shutdown()
    }
}

private final class CheckpointGate: @unchecked Sendable {
    private let lock = NSLock(), semaphore = DispatchSemaphore(value: 0)
    private let entered: XCTestExpectation
    private var enabled = false
    init(entered: XCTestExpectation) { self.entered = entered }
    func enable() { lock.withLock { enabled = true } }
    func unblock() { semaphore.signal() }
    func check(_ point: SessionIOPoint, _ url: URL) throws {
        guard point == .atomicWrite, url.lastPathComponent == "state.bin" else { return }
        let block = lock.withLock { if !enabled { return false }; enabled = false; return true }
        if block { entered.fulfill(); _ = semaphore.wait(timeout: .now() + 3) }
    }
}

private final class RecoveryRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws { onChunk?(SessionStore.pcm([Float](repeating: 0.1, count: 16000))) }
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0.1, count: 16000), duration: 1) }
    func cancel() {}
}
