import XCTest
@testable import VoiceHelper

final class SpeechReviewTests: XCTestCase {
    @MainActor
    func testQuitBetweenCheckpointsPreservesUncertaintyAfterRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh12-review-quit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let processing = expectation(description: "between checkpoints")
        var release: CheckedContinuation<Void, Never>?
        let state = AppState(recorder: SilentReviewRecorder(), requestMicrophone: { true }, systemIntegration: false,
            processText: { text in
                await withCheckedContinuation { release = $0; processing.fulfill() }
                return text
            }, insertText: { _, _, _, _, _ in XCTFail("Unconfirmed checkpoint inserted"); return .attemptedUnverified },
            makeStream: { config in DeepgramStream(config: config, makeTransport: { _ in ReviewTransport() }) }, sessionStore: store)
        state.provider = .deepgram; state.deepgramKey = "fixture"
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        await fulfillment(of: [processing], timeout: 2)
        state.shutdown(); release?.resume(); await state.waitForCompletion(); await store.flush()
        let reopened = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let rows = try await reopened.list(), row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.failureCode, "speech-review")
        XCTAssertEqual(row.displayStatus, "Review text")
        XCTAssertEqual(row.rawText, "Possible words"); XCTAssertEqual(row.text, "Possible words")
        XCTAssertEqual(row.audioBytes, 32000); XCTAssertNil(row.insertionOutcome)
        let audio = try await reopened.audio(row.id); XCTAssertEqual(audio.samples.count, 16000)
    }

    @MainActor
    func testExistingLiveTextSurvivesNoSpeechAssessmentWithoutInsertionOrAudioLoss() async throws {
        for retention in [DictationRetention.off, .oneDay] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh12-review-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = SessionStore(directory: root, retention: retention, keyProvider: FixtureSessionKey())
            let state = AppState(recorder: SilentReviewRecorder(), requestMicrophone: { true }, systemIntegration: false,
                insertText: { _, _, _, _, _ in XCTFail("Unconfirmed text inserted"); return .attemptedUnverified },
                makeStream: { config in DeepgramStream(config: config, makeTransport: { _ in ReviewTransport() }) }, sessionStore: store)
            state.provider = .deepgram; state.deepgramKey = "fixture"
            state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion(); await store.flush()
            let rows = try await store.list(), row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.text, "Possible words"); XCTAssertEqual(row.rawText, "Possible words")
            XCTAssertEqual(row.failureCode, "speech-review"); XCTAssertEqual(row.audioBytes, 32000)
            XCTAssertEqual(row.status, .ready); XCTAssertNil(row.insertionOutcome)
            let audio = try await store.audio(row.id); XCTAssertEqual(audio.samples.count, 16000)
            if retention == .oneDay {
                let reopened = try await SessionStore(directory: root, retention: retention, keyProvider: FixtureSessionKey()).list()
                XCTAssertEqual(reopened.first?.failureCode, "speech-review"); XCTAssertEqual(reopened.first?.text, "Possible words")
            } else { XCTAssertFalse(FileManager.default.fileExists(atPath: root.path)) }
            state.shutdown()
        }
    }
}

private final class SilentReviewRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws {}
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0, count: 16000), duration: 1) }
    func cancel() {}
}

/// Deepgram operations are serialized by the real stream; this fixture only
/// substitutes the network and supplies protocol messages, not pipeline policy.
private final class ReviewTransport: DeepgramTransport, @unchecked Sendable {
    private var delivered = false
    private var receiver: (@Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)?
    func resume() {}
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        completion(nil)
        if case .string = message { receiver?(.success(.string(#"{"type":"Metadata"}"#))); receiver = nil }
    }
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {
        if !delivered {
            delivered = true
            completion(.success(.string(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"Possible words"}]}}"#)))
        } else { receiver = completion }
    }
    func cancel() { receiver = nil }
}
