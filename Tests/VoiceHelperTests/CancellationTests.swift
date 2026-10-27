import XCTest
@testable import VoiceHelper

final class CancellationTests: XCTestCase {
    @MainActor
    func testCancelWhileTranscribingReleasesUIImmediately() {
        let recorder = CancellationRecorder()
        let state = AppState(recorder: recorder, systemIntegration: false)
        state.phase = .transcribing
        let start = ContinuousClock.now
        state.cancelDictation()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        state.cancelDictation()
        XCTAssertEqual(state.phase, .idle)
    }

    func testTaskCancellationClosesDeepgramFinish() async throws {
        let transport = CancellationTransport()
        let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "fixture", language: "en"),
                                    makeTransport: { _ in transport })
        try stream.connect()
        let work = Task { try await stream.finish() }
        while !transport.sentClose { await Task.yield() }
        let start = ContinuousClock.now
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled finish returned text") }
        catch { XCTAssertTrue(error is CancellationError, "Wrong cancellation: \(error)") }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        XCTAssertEqual(transport.cancelCount, 1)
    }
}

private final class CancellationRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws {}
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3125) }
    func cancel() {}
}

private final class CancellationTransport: DeepgramTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var closeSent = false
    private var cancellations = 0
    var sentClose: Bool { lock.withLock { closeSent } }
    var cancelCount: Int { lock.withLock { cancellations } }
    func resume() {}
    func cancel() { lock.withLock { cancellations += 1 } }
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        if case .string = message { lock.withLock { closeSent = true } }
        completion(nil)
    }
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {}
}
