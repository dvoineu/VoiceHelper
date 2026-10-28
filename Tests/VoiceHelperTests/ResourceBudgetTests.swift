import XCTest
import AVFoundation
@testable import VoiceHelper

final class ResourceBudgetTests: XCTestCase {
    func testCaptureStopsAtExactBudgetAndRejectsAllLaterFrames() throws {
        for budget in [3200, 3500] {
            var reasons: [AudioInterruption] = [], pcm = Data()
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let capture = try AudioCaptureBuffer(format: format, maxSamples: budget,
                onLevel: nil, onChunk: { pcm.append($0) }, onInterruption: { reasons.append($0) })
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            buffer.frameLength = 1600; buffer.floatChannelData![0].update(repeating: 0.25, count: 1600)
            for _ in 0..<18000 { capture.consume(buffer) } // 30 minutes of source audio
            let audio = capture.finish()
            XCTAssertEqual(audio.samples.count, budget)
            XCTAssertEqual(audio.duration, Double(budget) / 16000)
            XCTAssertEqual(audio.interruption, .recordingLimit)
            XCTAssertEqual(reasons, [.recordingLimit]); XCTAssertEqual(pcm.count, budget * 2)
            XCTAssertTrue(capture.finish().samples.isEmpty)
        }
    }

    @MainActor
    func testStreamLimitPreservesAllCapturedAudioAndDoesNotInsertInterimText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh11-backlog-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root)
        let backend = BudgetCaptureEngine(), recorder = AudioRecorder(makeEngine: { backend })
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
            insertText: { _, _, _, _, _ in XCTFail("Backlog inserted partial transcript"); return .attemptedUnverified },
            makeStream: { config in DeepgramStream(config: config, queueLimits: .init(maxBytes: 6400), makeTransport: { _ in BudgetStalledTransport() }) }, sessionStore: store)
        state.provider = .deepgram; state.deepgramKey = "fixture"
        state.startDictation(); await state.waitForStartup()
        backend.emit(frames: 3200); backend.emit(frames: 3200)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while state.phase != .idle, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(state.phase, .idle); XCTAssertTrue(state.hudIsError)
        await store.flush()
        let rows = try await store.list()
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.status, .failed); XCTAssertEqual(row.failureCode, "resource-limit")
        XCTAssertEqual(row.audioBytes, 12800); XCTAssertNil(row.text)
        let recovered = try await store.audio(row.id); XCTAssertEqual(recovered.samples.count, 6400)
        state.startDictation(); await state.waitForStartup(); XCTAssertTrue(recorder.isRunning)
        state.cancelDictation(); state.shutdown()
    }

    func testResamplerDrainCannotGrowPastBudgetOrReplaceLimitReason() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        var reasons: [AudioInterruption] = []
        let capture = try AudioCaptureBuffer(format: format, maxSamples: 15990,
            onLevel: nil, onChunk: nil, onInterruption: { reasons.append($0) })
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        for channel in 0..<2 { buffer.floatChannelData![channel].update(repeating: 0.2, count: 48000) }
        capture.consume(buffer)
        let audio = capture.finish()
        XCTAssertEqual(audio.samples.count, 15990); XCTAssertEqual(audio.interruption, .recordingLimit)
        XCTAssertLessThanOrEqual(reasons.count, 1)
    }

    @MainActor
    func testRecordingLimitPreservesPrefixWithoutRecognitionInBothRetentionModes() async throws {
        for retention in [DictationRetention.off, .oneDay] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh11-limit-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = SessionStore(directory: root, retention: retention, keyProvider: FixtureSessionKey())
            let backend = BudgetCaptureEngine()
            let recorder = AudioRecorder(maxSamples: 3200, makeEngine: { backend })
            let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
                recognize: { _, _ in XCTFail("Limited capture reached recognition"); return "" },
                insertText: { _, _, _, _, _ in XCTFail("Limited capture inserted text"); return .attemptedUnverified }, sessionStore: store)
            state.startDictation(); await state.waitForStartup()
            backend.emit(frames: 3200)
            // Stop may win the race with the queued interruption callback.
            state.finishDictation(); await state.waitForCompletion(); await store.flush()
            let rows = try await store.list(), row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.status, .interrupted); XCTAssertTrue(row.isPartial)
            XCTAssertEqual(row.audioBytes, 6400); XCTAssertEqual(row.failureCode, "audio-recordingLimit")
            let recovered = try await store.audio(row.id)
            XCTAssertEqual(recovered.samples.count, 3200)
            await store.release(row.id)
            XCTAssertEqual(state.phase, .idle)
            state.startDictation(); await state.waitForStartup(); XCTAssertTrue(recorder.isRunning)
            state.cancelDictation(); state.shutdown()
            if retention == .off { XCTAssertFalse(FileManager.default.fileExists(atPath: root.path)) }
        }
    }
}

private final class BudgetCaptureEngine: AudioCaptureEngine {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    var tap: ((AVAudioPCMBuffer) -> Void)?
    func configure(deviceID: UInt32?) throws -> AVAudioFormat { format }
    func installTap(_ consume: @escaping (AVAudioPCMBuffer) -> Void, configurationChanged: @escaping () -> Void) { tap = consume }
    func start() throws {}
    func stop() { tap = nil }
    func emit(frames: AVAudioFrameCount) {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames; buffer.floatChannelData![0].update(repeating: 0.25, count: Int(frames))
        tap?(buffer)
    }
}

private final class BudgetStalledTransport: DeepgramTransport, @unchecked Sendable {
    func resume() {}
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {}
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {}
    func cancel() {}
}
