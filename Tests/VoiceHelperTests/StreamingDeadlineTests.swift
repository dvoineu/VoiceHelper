import XCTest
@testable import VoiceHelper

final class StreamingDeadlineTests: XCTestCase {
    func testStreamConnectionIdleOverallAndFinalizationAreDistinct() async throws {
        for (mode, expected) in [("connect", TranscriptionTimeout.connection), ("idle", .idle), ("overall", .overall), ("finish", .finalization)] {
            let transport = DeadlineTransport(mode: mode)
            let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "fixture", language: "en"),
                finishTimeout: mode == "finish" ? 0.03 : 1,
                deadlines: .init(connection: 0.04, idle: mode == "finish" ? 1 : 0.04, overall: 0.12),
                makeTransport: { _ in transport })
            try stream.connect()
            do { _ = try await stream.finish(); XCTFail("\(mode) returned success") }
            catch { XCTAssertEqual(error as? TranscriptionTimeout, expected, "\(mode): \(error)") }
            XCTAssertEqual(transport.cancelCount, 1)
            stream.abort()
        }
    }

    func testFailureIsReportedWhileRecordingBeforeFinish() async throws {
        let failed = expectation(description: "stream failure reported during recording")
        let transport = DeadlineTransport(mode: "connect")
        let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "fixture", language: "en"),
            deadlines: .init(connection: 0.02, idle: 1, overall: 1), makeTransport: { _ in transport })
        stream.onFailure = { error in
            XCTAssertEqual(error as? TranscriptionTimeout, .connection)
            failed.fulfill()
        }
        try stream.connect()
        await fulfillment(of: [failed], timeout: 0.5)
        XCTAssertEqual(transport.cancelCount, 1)
    }
}

private final class DeadlineTransport: DeepgramTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var cancellations = 0
    let mode: String
    init(mode: String) { self.mode = mode }
    var cancelCount: Int { lock.withLock { cancellations } }
    func resume() {}
    func open(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        if mode != "connect" { completion(.success(())) }
    }
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) { completion(nil) }
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {
        guard mode == "overall" else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.005) { [self] in
            if cancelCount == 0 { completion(.success(.string(#"{"type":"KeepAlive"}"#))) }
        }
    }
    func cancel() { lock.withLock { cancellations += 1 } }
}
