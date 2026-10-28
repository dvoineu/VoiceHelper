import XCTest
@testable import VoiceHelper

final class SpeechRecoveryTests: XCTestCase {
    @MainActor
    func testEmptyRecognitionRetainsAudioAndCanBeRetriedWithoutInsertion() async throws {
        for retention in [DictationRetention.off, .oneDay] {
            for initial in ["", " \n\t"] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh12-empty-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                let store = SessionStore(directory: root, retention: retention, keyProvider: FixtureSessionKey())
                var response = initial, calls = 0
                let state = AppState(recorder: SpeechFixtureRecorder(), requestMicrophone: { true }, systemIntegration: false,
                    recognize: { _, _ in calls += 1; return response },
                    insertText: { _, _, _, _, _ in XCTFail("Empty/explicit retry must not insert"); return .attemptedUnverified }, sessionStore: store)
                state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
                await store.flush(); await state.dictations.refresh()
                let row = try XCTUnwrap(state.dictations.records.first)
                XCTAssertEqual(row.status, .failed); XCTAssertEqual(row.failureCode, "speech-empty")
                XCTAssertEqual(row.audioBytes, 32000); XCTAssertTrue(state.hudIsError)
                let audio = try await store.audio(row.id); XCTAssertEqual(audio.samples.count, 16000)
                response = "Recovered words"
                state.retryDictation(row); await state.waitForCompletion(); await store.flush()
                let rows = try await store.list()
                XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows.first?.id, row.id)
                XCTAssertEqual(rows.first?.text, "Recovered words"); XCTAssertEqual(calls, 2)
                if retention == .off { XCTAssertEqual(rows.first?.audioBytes, 0); XCTAssertFalse(FileManager.default.fileExists(atPath: root.path)) }
                state.shutdown()
            }
        }
    }

    func testPersistenceBoundaryRefusesBlankTranscriptWithoutDeletingPCM() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh12-store-blank-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root)
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        _ = try await store.finishAudio(row.id, recording: .init(samples: [Float](repeating: 0.1, count: 16000), duration: 1))
        do { _ = try await store.saveTranscript(row.id, raw: " ", text: ""); XCTFail("Blank checkpoint accepted") }
        catch { XCTAssertEqual(error as? SpeechRecognitionFailure, .empty) }
        let audio = try await store.audio(row.id)
        XCTAssertEqual(audio.samples.count, 16000)
    }

    @MainActor
    func testEmptyPostprocessorKeepsRawTextAndPCMForCopyAndRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh12-processing-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root)
        let state = AppState(recorder: SpeechFixtureRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "Original words" }, processText: { _ in " \n" },
            insertText: { _, _, _, _, _ in XCTFail("Empty processed result inserted"); return .attemptedUnverified }, sessionStore: store)
        state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion(); await store.flush()
        let rows = try await store.list(), row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.status, .failed); XCTAssertEqual(row.failureCode, "speech-empty")
        XCTAssertEqual(row.rawText, "Original words"); XCTAssertEqual(row.text, "Original words")
        XCTAssertEqual(row.audioBytes, 32000)
        let audio = try await store.audio(row.id); XCTAssertEqual(audio.samples.count, 16000)
        state.shutdown()
    }
}

private final class SpeechFixtureRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws {}
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0.2, count: 16000), duration: 1) }
    func cancel() {}
}
