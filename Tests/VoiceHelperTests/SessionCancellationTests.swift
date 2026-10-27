import XCTest
@testable import VoiceHelper

final class SessionCancellationTests: XCTestCase {
    @MainActor
    func testCancelWhileFinishWaitsForMicrophoneCannotStartRecording() async {
        let permission = PermissionGate()
        let recorder = SessionRecorder()
        let state = AppState(recorder: recorder, requestMicrophone: { await permission.wait() }, systemIntegration: false)
        state.startDictation()
        await eventually { permission.isWaiting }
        state.finishDictation()
        state.cancelDictation()
        permission.resolve()
        await state.waitForStartup()
        await state.waitForCompletion()
        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertEqual(state.phase, .idle)
    }

    @MainActor
    func testCancellationAtInsertionBoundaryPreventsFirstEvent() async {
        let gate = TextGate()
        var inserted = false
        let state = AppState(recorder: SessionRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "text" }, insertText: { _, _, _, _, _ in
                _ = try await gate.wait()
                try Task.checkCancellation()
                inserted = true
                return .attemptedUnverified
            })
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        await eventually { gate.isWaiting }
        XCTAssertEqual(state.phase, .inserting)
        state.cancelDictation()
        gate.resolve(.success("continue"))
        await state.waitForCompletion()
        XCTAssertFalse(inserted)
        XCTAssertEqual(state.phase, .idle)
    }

    @MainActor
    func testHundredCancelRestartCyclesIgnoreOldResultsAndErrors() async {
        var jobs: [TextGate] = []
        var inserted: [String] = []
        let state = AppState(recorder: SessionRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in let gate = TextGate(); jobs.append(gate); return try await gate.wait() },
            insertText: { text, _, _, _, _ in try Task.checkCancellation(); inserted.append(text); return .attemptedUnverified })
        var worst = Duration.zero
        for cycle in 0..<100 {
            state.startDictation(); await state.waitForStartup(); state.finishDictation()
            await eventually { jobs.count == cycle * 2 + 1 }
            let old = jobs[cycle * 2]
            let start = ContinuousClock.now
            state.cancelDictation(); state.cancelDictation()
            worst = max(worst, start.duration(to: .now))
            XCTAssertEqual(state.phase, .idle)
            state.startDictation(); await state.waitForStartup()
            if cycle.isMultiple(of: 2) { old.resolve(.success("stale")) }
            else { old.resolve(.failure(TranscriptionError.network("old failure"))) }
            await state.waitForCompletion()
            XCTAssertEqual(state.phase, .recording)
            XCTAssertFalse(state.hudIsError)
            state.finishDictation()
            await eventually { jobs.count == cycle * 2 + 2 }
            jobs[cycle * 2 + 1].resolve(.success("current \(cycle)"))
            await state.waitForCompletion()
            XCTAssertEqual(state.phase, .idle)
        }
        XCTAssertLessThan(worst, .milliseconds(500))
        XCTAssertEqual(inserted, (0..<100).map { "current \($0)" })
        print("CANCEL_METRIC session UI max/100: \(worst)")
        state.shutdown()
    }

    @MainActor
    func testCancellationDuringProcessingNeverStartsInsertion() async {
        let processor = TextGate()
        var inserted = false
        let state = AppState(recorder: SessionRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "raw" }, processText: { _ in try await processor.wait() },
            insertText: { _, _, _, _, _ in inserted = true; return .attemptedUnverified })
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        await eventually { processor.isWaiting }
        state.cancelDictation()
        processor.resolve(.success("late processed"))
        await state.waitForCompletion()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(inserted)
    }

    @MainActor
    func testTypingYieldsAndCancellationStopsRemainingEvents() async {
        var chunks: [[UniChar]] = []
        let work = Task { @MainActor in try await TextInjector.typeOut(String(repeating: "я🙂", count: 1000)) { chunks.append($0) } }
        await eventually { !chunks.isEmpty }
        let count = chunks.count
        let start = ContinuousClock.now
        work.cancel()
        do { try await work.value; XCTFail("Typing ignored cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(chunks.count, count)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
    }

    @MainActor
    func testTypingPreservesUnicodeAndDoesNotSplitSurrogatePairs() async throws {
        let text = String(repeating: "Привет abc🙂", count: 8)
        var units: [UniChar] = []
        try await TextInjector.typeOut(text) { chunk in
            XCTAssertFalse((0xDC00...0xDFFF).contains(chunk.first!))
            XCTAssertFalse((0xD800...0xDBFF).contains(chunk.last!))
            units += chunk
        }
        XCTAssertEqual(String(decoding: units, as: UTF16.self), text)
    }

    @MainActor private func eventually(_ condition: () -> Bool) async {
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < limit { await Task.yield() }
        XCTAssertTrue(condition(), "Async stage did not start")
    }
}

@MainActor private final class TextGate {
    private var continuation: CheckedContinuation<String, Error>?
    var isWaiting: Bool { continuation != nil }
    func wait() async throws -> String { try await withCheckedThrowingContinuation { continuation = $0 } }
    func resolve(_ result: Result<String, Error>) { let waiter = continuation; continuation = nil; waiter?.resume(with: result) }
}

private final class SessionRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    private(set) var startCount = 0
    func start() throws { startCount += 1 }
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3125) }
    func cancel() {}
}

@MainActor private final class PermissionGate {
    private var continuation: CheckedContinuation<Bool, Never>?
    var isWaiting: Bool { continuation != nil }
    func wait() async -> Bool { await withCheckedContinuation { continuation = $0 } }
    func resolve() { continuation?.resume(returning: true); continuation = nil }
}
