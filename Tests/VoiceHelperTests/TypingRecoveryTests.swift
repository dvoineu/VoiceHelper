import XCTest
@testable import VoiceHelper

final class TypingRecoveryTests: XCTestCase {
    @MainActor
    func testCancelBeforeFirstPostKeepsFullTextWithoutClaimingPartialDispatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh13-zero-\(UUID())")
        let store = SessionStore(directory: root, retention: .off, keyProvider: FixtureSessionKey())
        let f = TypingFixture(), gate = TypingCaptureGate()
        var client = f.client; client.capture = { await gate.wait(); return f.current }
        let state = makeState(store: store, f: f, client: client, text: "before first post")
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        await waitFor { gate.waiting }
        state.cancelDictation(); gate.resume(); await state.waitForCompletion(); await store.flush()
        let rows = try await store.list()
        XCTAssertEqual(rows.first?.text, "before first post")
        XCTAssertEqual(rows.first?.insertionOutcome, .requiresManualCopy(.cancelled))
        XCTAssertTrue(f.received.isEmpty); state.shutdown()
    }

    @MainActor
    func testCancelAfterAllChunksDuringVerificationNeverClaimsDelivery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh13-all-\(UUID())")
        let store = SessionStore(directory: root, retention: .off, keyProvider: FixtureSessionKey())
        let f = TypingFixture(), gate = TypingCaptureGate()
        var client = f.client
        client.waitForNextKeystroke = { await Task.yield() }
        client.verify = { _, _, _ in await gate.wait(); return false }
        let text = String(repeating: "z", count: 72)
        let state = makeState(store: store, f: f, client: client, text: text)
        state.verifyInsertedText = true
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        await waitFor { gate.waiting }
        XCTAssertEqual(f.received.count, 72)
        state.cancelDictation(); gate.resume(); await state.waitForCompletion(); await store.flush()
        let rows = try await store.list()
        XCTAssertEqual(rows.first?.insertionOutcome, .typingInterrupted(.init(sentUTF16: 72, totalUTF16: 72), .cancelled))
        XCTAssertEqual(rows.first?.text, text); state.shutdown()
    }

    @MainActor
    func testCancelThenRestartKeepsStoppedPrefixAndCannotMutateNextSession() async throws {
        for retention in [DictationRetention.off, .oneDay] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh13-cancel-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = SessionStore(directory: root, retention: retention, keyProvider: FixtureSessionKey())
            let f = TypingFixture(), gate = TypingCaptureGate()
            var client = f.client
            client.waitForNextKeystroke = { await gate.wait() }
            let text = String(repeating: "я🙂EN\n", count: 99) + "я🙂EN!"
            let state = makeState(store: store, f: f, client: client, text: text)
            state.startDictation(); await state.waitForStartup(); state.finishDictation()
            await waitFor { gate.waiting }
            let rows = try await store.list(), id = try XCTUnwrap(rows.first?.id)
            let start = ContinuousClock.now
            state.cancelDictation()
            XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
            state.startDictation(); await state.waitForStartup()
            gate.resume(); await state.waitForCompletion(); await store.flush()
            XCTAssertEqual(state.phase, .recording)
            XCTAssertEqual(f.received.count, 24)
            let saved = try await store.list(), row = try XCTUnwrap(saved.first { $0.id == id })
            XCTAssertEqual(row.insertionOutcome, .typingInterrupted(.init(sentUTF16: 24, totalUTF16: 600), .cancelled))
            XCTAssertEqual(row.text, text); XCTAssertEqual(row.rawText, text)
            XCTAssertEqual(row.displayStatus, "Typing stopped")
            if retention == .oneDay {
                let restored = try await SessionStore(directory: root, retention: retention, keyProvider: FixtureSessionKey()).list()
                XCTAssertEqual(restored.first { $0.id == id }?.insertionOutcome, row.insertionOutcome)
            } else { XCTAssertFalse(FileManager.default.fileExists(atPath: root.path)) }
            state.cancelDictation(); state.shutdown()
        }
    }

    @MainActor
    func testQuitDuringTypingPersistsStoppedStatusAndWholeText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh13-quit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let f = TypingFixture(), gate = TypingCaptureGate()
        var client = f.client; client.waitForNextKeystroke = { await gate.wait() }
        let text = String(repeating: "q", count: 24000)
        let state = makeState(store: store, f: f, client: client, text: text)
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        await waitFor { gate.waiting }
        state.shutdown(); gate.resume(); await state.waitForCompletion(); await store.flush()
        let rows = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(rows.first?.text, text)
        XCTAssertEqual(rows.first?.insertionOutcome, .typingInterrupted(.init(sentUTF16: 24, totalUTF16: 24000), .cancelled))
        XCTAssertEqual(f.received.count, 24)
    }

    @MainActor
    func testTurningVerificationOffDoesNotRevokeTypingExecution() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh13-consent-\(UUID())")
        let store = SessionStore(directory: root, retention: .off, keyProvider: FixtureSessionKey())
        let f = TypingFixture(), gate = TypingCaptureGate()
        var client = f.client, pauses = 0, reads = 0
        client.waitForNextKeystroke = { pauses += 1; if pauses == 1 { await gate.wait() } }
        client.verify = { _, _, _ in reads += 1; return false }
        let text = String(repeating: "v", count: 72)
        let state = makeState(store: store, f: f, client: client, text: text)
        state.verifyInsertedText = true
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        await waitFor { gate.waiting }
        state.verifyInsertedText = false; gate.resume(); await state.waitForCompletion()
        XCTAssertEqual(String(decoding: f.received, as: UTF16.self), text)
        XCTAssertEqual(reads, 0)
        let rows = try await store.list(); XCTAssertEqual(rows.first?.insertionOutcome, .attemptedUnverified)
        state.shutdown()
    }

    func testStoppedTypingProgressAndWholeTranscriptSurviveEncryptedRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh13-progress-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "ru"))
        _ = try await store.finishAudio(row.id, recording: .init(samples: [0.1], duration: 1.0 / 16000))
        _ = try await store.saveTranscript(row.id, raw: "full original", text: "whole result")
        let outcome = InsertionOutcome.typingInterrupted(.init(sentUTF16: 24, totalUTF16: 100), .focusChanged)
        try await store.recordInsertion(row.id, outcome: outcome); await store.release(row.id)
        let rows = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        let restored = try XCTUnwrap(rows.first)
        XCTAssertEqual(restored.insertionOutcome, outcome)
        XCTAssertEqual(restored.displayStatus, "Typing stopped")
        XCTAssertEqual(restored.text, "whole result"); XCTAssertEqual(restored.rawText, "full original")
    }

    func testMissingOrInvalidProgressNeverClaimsCompletedDeliveryOrDropsText() throws {
        var row = SavedDictation(id: UUID(), createdAt: Date(), config: .init(provider: .local, model: "tiny", language: "en"))
        row.text = "preserved"; row.insertionCode = "typingInterrupted"
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
        for malformed: Any in [NSNull(), ["sentUTF16": -1, "totalUTF16": 20], ["sentUTF16": 40, "totalUTF16": 20], ["sentUTF16": "bad", "totalUTF16": 20]] {
            object["typingProgress"] = malformed
            let decoded = try JSONDecoder().decode(SavedDictation.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(decoded.insertionOutcome, .attemptedUnverified)
            XCTAssertEqual(decoded.text, "preserved")
        }
        object.removeValue(forKey: "typingProgress"); object["insertionCode"] = "inserted"
        let legacy = try JSONDecoder().decode(SavedDictation.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.insertionOutcome, .inserted)
    }

    @MainActor private func makeState(store: SessionStore, f: TypingFixture, client: InsertionClient, text: String) -> AppState {
        let state = AppState(recorder: TypingRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in text }, insertionClient: client,
            captureInsertionTarget: { .target(f.target()) }, sessionStore: store)
        state.insertMethod = .type
        return state
    }
    @MainActor private func waitFor(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(condition(), "Typing stage did not start")
    }
}

private final class TypingRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws {}
    func stop() -> AudioRecorder.Recording { .init(samples: [0.1], duration: 1.0 / 16000) }
    func cancel() {}
}
