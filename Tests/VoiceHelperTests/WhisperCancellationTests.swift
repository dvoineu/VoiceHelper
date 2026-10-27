import XCTest
@testable import VoiceHelper

final class WhisperCancellationTests: XCTestCase {
    func testCancellationBeforeContinuationInstallationWinsOverLateCompletion() async {
        let job = InferenceJob()
        job.cancel()
        do {
            let _: String = try await withCheckedThrowingContinuation { continuation in
                job.install(continuation)
                job.complete(.success("late"))
                job.cancel()
            }
            XCTFail("Pre-install cancellation was lost")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(job.shouldAbort)
    }

    func testCancellationAfterCompletionDoesNotRewriteResultOrAbortSignal() async throws {
        let job = InferenceJob()
        job.complete(.success("completed"))
        job.cancel()
        let result = try await withCheckedThrowingContinuation { job.install($0) }
        job.complete(.failure(TranscriptionTimeout.local))
        XCTAssertEqual(result, "completed")
        XCTAssertFalse(job.shouldAbort)
        XCTAssertNoThrow(try job.checkCancellation())
    }

    func testActiveInferenceCancellationReleasesWaiterAndWorker() async throws {
        let entered = expectation(description: "native entered")
        let stopped = expectation(description: "native stopped")
        let engine = WhisperEngine(inference: { _, _, _, job in
            entered.fulfill()
            while !job.shouldAbort { Thread.sleep(forTimeInterval: 0.001) }
            stopped.fulfill()
            try job.checkCancellation()
            return "must not insert"
        })
        let work = Task { try await engine.transcribe(samples: Self.audio, modelPath: "fixture", language: "en") }
        await fulfillment(of: [entered], timeout: 1)
        let start = ContinuousClock.now
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled inference returned text") }
        catch { XCTAssertTrue(error is CancellationError) }
        await fulfillment(of: [stopped], timeout: 0.5)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        XCTAssertTrue(engine.shutdownAndWait())
    }

    func testCancelledQueuedJobNeverEntersBackend() async throws {
        let entered = expectation(description: "first entered")
        let hold = DispatchSemaphore(value: 0)
        let calls = LockedCalls()
        let engine = WhisperEngine(inference: { _, path, _, _ in
            calls.append(path)
            if path == "first" { entered.fulfill(); _ = hold.wait(timeout: .now() + 2) }
            return path
        })
        let first = Task { try await engine.transcribe(samples: Self.audio, modelPath: "first", language: "en") }
        await fulfillment(of: [entered], timeout: 1)
        let second = Task { try await engine.transcribe(samples: Self.audio, modelPath: "second", language: "en") }
        while engine.pendingJobCount < 2 { await Task.yield() }
        second.cancel()
        do { _ = try await second.value; XCTFail("Queued job was not cancelled") }
        catch { XCTAssertTrue(error is CancellationError) }
        hold.signal()
        _ = try await first.value
        XCTAssertTrue(engine.shutdownAndWait())
        XCTAssertEqual(calls.values, ["first"])
    }

    func testDeadlineSignalsNativeAbortAndPreservesTimeout() async {
        let stopped = expectation(description: "deadline stopped worker")
        let engine = WhisperEngine(timeout: 0.03, inference: { _, _, _, job in
            while !job.shouldAbort { Thread.sleep(forTimeInterval: 0.001) }
            stopped.fulfill()
            try job.checkCancellation()
            return "late"
        })
        do { _ = try await engine.transcribe(samples: Self.audio, modelPath: "fixture", language: "en"); XCTFail("No timeout") }
        catch { XCTAssertEqual(error as? TranscriptionTimeout, .local) }
        await fulfillment(of: [stopped], timeout: 0.5)
        XCTAssertTrue(engine.shutdownAndWait())
    }

    private static var audio: [Float] { [Float](repeating: 0.1, count: 5000) }

    func testRealModelCancellationDrainsThenAllowsAnotherInference() async throws {
        guard let path = ProcessInfo.processInfo.environment["VH_TEST_MODEL_PATH"] else {
            throw XCTSkip("Opt-in public WAV / real-model test; set VH_TEST_MODEL_PATH")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let audio = try XCTUnwrap(AudioEncoding.readWAV(root.appendingPathComponent("Vendor/whisper.cpp/samples/jfk.wav")))
        let entered = expectation(description: "real encoder callback")
        let once = OnceSignal()
        let engine = WhisperEngine(onEncoderBegin: { once.run { entered.fulfill() } })
        let work = Task { try await engine.transcribe(samples: audio.samples, modelPath: path, language: "en") }
        await fulfillment(of: [entered], timeout: 30)
        try await Task.sleep(nanoseconds: 10_000_000)
        let start = ContinuousClock.now
        work.cancel()
        do { _ = try await work.value; XCTFail("Active real inference ignored cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        let waiterTime = start.duration(to: .now)
        let drainLimit = ContinuousClock.now.advanced(by: .seconds(3))
        while engine.pendingJobCount > 0, ContinuousClock.now < drainLimit { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(engine.pendingJobCount, 0)
        let workerTime = start.duration(to: .now)
        let result = try await engine.transcribe(samples: audio.samples, modelPath: path, language: "en")
        XCTAssertTrue(result.lowercased().contains("country"))
        XCTAssertTrue(engine.shutdownAndWait())
        XCTAssertLessThan(waiterTime, .milliseconds(500))
        print("CANCEL_METRIC real model \(URL(fileURLWithPath: path).lastPathComponent): waiter=\(waiterTime), worker=\(workerTime); subsequent inference OK")
    }
}

private final class OnceSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func run(_ action: () -> Void) {
        let first = lock.withLock { if fired { return false }; fired = true; return true }
        if first { action() }
    }
}

private final class LockedCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var values: [String] { lock.withLock { items } }
    func append(_ value: String) { lock.withLock { items.append(value) } }
}
