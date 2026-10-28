import XCTest
@testable import VoiceHelper

final class ModelLifetimeTests: XCTestCase {
    func testNearbyJobsReuseModelAndIdleReleaseReloads() async throws {
        let backend = LifetimeBackend(), engine = WhisperEngine(idleTimeout: 0.03, backend: backend)
        _ = try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en")
        _ = try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en")
        XCTAssertEqual(backend.events, ["load:a", "infer", "infer"])
        try await Task.sleep(nanoseconds: 70_000_000)
        XCTAssertEqual(backend.events.last, "free")
        _ = try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en")
        XCTAssertEqual(backend.events.filter { $0 == "load:a" }.count, 2)
        XCTAssertTrue(engine.shutdownAndWait()); XCTAssertEqual(backend.events.last, "free")
    }

    func testPressureDuringInferenceNeverFreesInUseAndNextJobReloads() async throws {
        let backend = LifetimeBackend(), engine = WhisperEngine(backend: backend)
        let entered = expectation(description: "entered")
        backend.hold = DispatchSemaphore(value: 0); backend.enter = { entered.fulfill() }
        let first = Task { try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en") }
        await fulfillment(of: [entered], timeout: 1)
        engine.handleMemoryPressure()
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(backend.events, ["load:a", "infer"])
        backend.hold?.signal(); _ = try await first.value
        backend.enter = nil; backend.hold = nil
        _ = try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en")
        XCTAssertEqual(backend.events, ["load:a", "infer", "free", "load:a", "infer"])
        XCTAssertTrue(engine.shutdownAndWait())
    }

    func testSwitchFailurePressureAndShutdownNeverDoubleFree() async throws {
        let backend = LifetimeBackend(), engine = WhisperEngine(idleTimeout: 0.002, backend: backend)
        for i in 0..<50 {
            _ = try await engine.transcribe(samples: Self.audio, modelPath: i % 2 == 0 ? "a" : "b", language: "en")
            if i % 3 == 0 { engine.handleMemoryPressure() }
        }
        do { _ = try await engine.transcribe(samples: Self.audio, modelPath: "missing", language: "en"); XCTFail("Invalid model loaded") }
        catch { XCTAssertNotNil(error as? TranscriptionError) }
        _ = try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en")
        XCTAssertTrue(engine.shutdownAndWait())
        do { _ = try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en"); XCTFail("Shutdown admitted job") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(backend.successfulLoads, backend.frees)
    }

    @MainActor
    func testDroppingIdleEngineStillReleasesModelOnWorkerQueue() async throws {
        let backend = LifetimeBackend()
        var engine: WhisperEngine? = WhisperEngine(backend: backend)
        _ = try await engine!.transcribe(samples: Self.audio, modelPath: "a", language: "en")
        engine = nil
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(200))
        while backend.frees == 0, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(backend.frees, 1)
        XCTAssertFalse(backend.unloadedOnMain)
    }

    func testThirdJobRejectedWithoutRetainingAnotherQueuedRecording() async throws {
        let entered = expectation(description: "first entered"), gate = DispatchSemaphore(value: 0)
        let engine = WhisperEngine(inference: { _, _, _, job in
            entered.fulfill(); _ = gate.wait(timeout: .now() + 1); try job.checkCancellation(); return "done"
        })
        let first = Task { try await engine.transcribe(samples: Self.audio, modelPath: "a", language: "en") }
        await fulfillment(of: [entered], timeout: 1)
        let second = Task { try await engine.transcribe(samples: Self.audio, modelPath: "b", language: "en") }
        while engine.pendingJobCount < 2 { await Task.yield() }
        do { _ = try await engine.transcribe(samples: Self.audio, modelPath: "c", language: "en"); XCTFail("Third recording admitted") }
        catch { XCTAssertEqual(error as? ResourceLimitError, .inferenceBusy) }
        second.cancel(); gate.signal(); _ = try await first.value
        _ = try? await second.value
        XCTAssertTrue(engine.shutdownAndWait())
    }

    func testRealModelsReloadAfterIdlePressureSwitchAndFailedLoad() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let tiny = env["VH_TEST_MODEL_PATH"], let large = env["VH_LARGE_MODEL_PATH"] else {
            throw XCTSkip("Opt-in real Tiny + Large model-lifetime test")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let speech = try XCTUnwrap(AudioEncoding.readWAV(root.appendingPathComponent("Vendor/whisper.cpp/samples/jfk.wav")))
        let engine = WhisperEngine(idleTimeout: 0.05)
        let start = ContinuousClock.now
        for path in [tiny, tiny, large, tiny] {
            let text = try await engine.transcribe(samples: speech.samples, modelPath: path, language: "en")
            XCTAssertTrue(text.lowercased().contains("country"))
            engine.handleMemoryPressure()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        do { _ = try await engine.transcribe(samples: speech.samples, modelPath: "/nonexistent-model-fixture", language: "en"); XCTFail("Missing model loaded") }
        catch { XCTAssertNotNil(error as? TranscriptionError) }
        let recovered = try await engine.transcribe(samples: speech.samples, modelPath: tiny, language: "en")
        XCTAssertTrue(recovered.lowercased().contains("country"))
        XCTAssertTrue(engine.shutdownAndWait(timeout: 10))
        print("MODEL_LIFETIME_METRIC Tiny/Large/pressure/failed-load/recovery: \(start.duration(to: .now))")
    }

    private static var audio: [Float] { [Float](repeating: 0.1, count: 5000) }
}

private final class LifetimeBackend: WhisperModelBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = [], loaded = false, loads = 0, releases = 0
    private(set) var unloadedOnMain = false
    var events: [String] { lock.withLock { values } }
    var successfulLoads: Int { lock.withLock { loads } }
    var frees: Int { lock.withLock { releases } }
    var hold: DispatchSemaphore?
    var enter: (() -> Void)?
    func load(path: String) throws {
        if path == "missing" { throw TranscriptionError.modelLoad(path) }
        lock.withLock { XCTAssertFalse(loaded); loaded = true; loads += 1; values.append("load:" + path) }
    }
    func infer(samples: [Float], language: String, job: InferenceJob) throws -> String {
        lock.withLock { XCTAssertTrue(loaded); values.append("infer") }
        enter?(); _ = hold?.wait(timeout: .now() + 1)
        try job.checkCancellation(); return "text"
    }
    func unload() { lock.withLock { unloadedOnMain = Thread.isMainThread; XCTAssertTrue(loaded); loaded = false; releases += 1; values.append("free") } }
}
