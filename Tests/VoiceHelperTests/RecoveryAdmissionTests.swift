import XCTest
@testable import VoiceHelper

final class RecoveryAdmissionTests: XCTestCase {
    func testRecoveryBudgetIsReservedBeforeCaptureAndReleasedOnDiscard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh11-admit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, maxAudioBytes: 6400, maxVolatileBytes: 12800)
        let config = SavedRecognitionConfig(provider: .local, model: "tiny", language: "en")
        let first = try await store.begin(config: config), second = try await store.begin(config: config)
        do { _ = try await store.begin(config: config); XCTFail("No space reserved for third recording") }
        catch { XCTAssertEqual(error as? SessionStoreError, .recoveryCapacity) }
        store.discardRecording(second.id); await store.flush()
        let third = try await store.begin(config: config)
        let audio = AudioRecorder.Recording(samples: [Float](repeating: 0.1, count: 3200), duration: 0.2)
        store.endFailure(first.id, recording: audio, code: "limit")
        store.endFailure(third.id, recording: audio, code: "limit")
        await store.flush()
        let a = try await store.audio(first.id), b = try await store.audio(third.id)
        XCTAssertEqual(a.samples.count, 3200); XCTAssertEqual(b.samples.count, 3200)
        do { _ = try await store.begin(config: config); XCTFail("Full history admitted new capture") }
        catch { XCTAssertEqual(error as? SessionStoreError, .recoveryCapacity) }
    }

    @MainActor
    func testFullRecoveryHistoryCannotStartMicrophoneOrLoseExistingAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh11-full-history-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, maxAudioBytes: 6400, maxVolatileBytes: 6400)
        let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
        store.endFailure(row.id, recording: .init(samples: [Float](repeating: 0.1, count: 3200), duration: 0.2), code: "fixture")
        await store.flush()
        let recorder = AdmissionRecorder()
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false, sessionStore: store)
        state.startDictation(); await state.waitForStartup()
        XCTAssertEqual(recorder.starts, 0); XCTAssertEqual(state.phase, .idle); XCTAssertTrue(state.hudIsError)
        XCTAssertTrue(state.hudMessage.contains("recovery memory is full"))
        await store.flush()
        let rows = try await store.list(), audio = try await store.audio(row.id)
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(audio.samples.count, 3200)
        state.shutdown()
    }

    func testDiskFailureStillReservesFallbackForEveryActiveCapture() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh11-fallback-reserve-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(),
            maxAudioBytes: 6400, maxVolatileBytes: 12800, fault: { point, _ in
                if point == .atomicWrite { throw SessionStoreError.unavailable }
            })
        let config = SavedRecognitionConfig(provider: .local, model: "tiny", language: "en")
        let first = try await store.begin(config: config), second = try await store.begin(config: config)
        XCTAssertFalse(first.isDurable); XCTAssertFalse(second.isDurable)
        do { _ = try await store.begin(config: config); XCTFail("Third fallback admitted") }
        catch { XCTAssertEqual(error as? SessionStoreError, .recoveryCapacity) }
        let audio = AudioRecorder.Recording(samples: [Float](repeating: 0.1, count: 3200), duration: 0.2)
        store.endFailure(first.id, recording: audio, code: "fixture")
        store.endFailure(second.id, recording: audio, code: "fixture")
        await store.flush()
        let a = try await store.audio(first.id), b = try await store.audio(second.id)
        XCTAssertEqual(a.samples.count, 3200); XCTAssertEqual(b.samples.count, 3200)
    }

    func testSuccessfulDurableCheckpointReleasesFallbackReservation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh11-durable-admit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), maxAudioBytes: 6400, maxVolatileBytes: 6400)
        let config = SavedRecognitionConfig(provider: .local, model: "tiny", language: "en")
        let first = try await store.begin(config: config)
        _ = try await store.finishAudio(first.id, recording: .init(samples: [Float](repeating: 0.1, count: 3200), duration: 0.2))
        _ = try await store.begin(config: config)
        let audio = try await store.audio(first.id); XCTAssertEqual(audio.samples.count, 3200)
    }
}

private final class AdmissionRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    var starts = 0
    func start() throws { starts += 1 }
    func stop() -> AudioRecorder.Recording { .init(samples: [], duration: 0) }
    func cancel() {}
}
