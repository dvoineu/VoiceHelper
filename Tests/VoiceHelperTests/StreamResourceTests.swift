import XCTest
@testable import VoiceHelper

final class StreamResourceTests: XCTestCase {
    func testAdmissionCountsInFlightAndPreDispatchBytesAndReportsOnce() async throws {
        let transport = HeldAudioTransport()
        let stream = make(transport, bytes: 128)
        let failed = expectation(description: "overflow"); failed.assertForOverFulfill = true
        stream.onFailure = { error in XCTAssertEqual(error as? ResourceLimitError, .streamBacklog); failed.fulfill() }
        try stream.connect()
        XCTAssertTrue(stream.send(Data(repeating: 0, count: 64)))
        while transport.sendCount == 0 { await Task.yield() }
        XCTAssertEqual(stream.pendingAudioBytes, 64) // send removed from outgoing but still retained by transport
        XCTAssertTrue(stream.send(Data(repeating: 0, count: 64)))
        XCTAssertLessThanOrEqual(stream.pendingAudioBytes, 128)
        XCTAssertFalse(stream.send(Data([0])))
        for _ in 0..<10000 { XCTAssertFalse(stream.send(Data(repeating: 0, count: 64))) }
        await fulfillment(of: [failed], timeout: 1)
        XCTAssertEqual(stream.pendingAudioBytes, 0); XCTAssertEqual(transport.cancelCount, 1)
        transport.completeSend() // late success cannot resurrect stream
        do { _ = try await stream.finish(); XCTFail("Overflow turned into success") }
        catch { XCTAssertEqual(error as? ResourceLimitError, .streamBacklog) }
    }

    func testTinyChunksHaveBoundedReservationOverhead() async throws {
        let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "fixture", language: "en"),
            queueLimits: .init(maxBytes: 512 * 1024, maxChunkBytes: 64, maxAge: 1),
            makeTransport: { _ in HeldAudioTransport() })
        try stream.connect()
        for _ in 0..<128 { XCTAssertTrue(stream.send(Data([1]))) }
        XCTAssertFalse(stream.send(Data([1])))
        do { _ = try await stream.finish(); XCTFail("Tiny chunks bypassed overhead budget") }
        catch { XCTAssertEqual(error as? ResourceLimitError, .streamBacklog) }
    }

    func testOldestUnacknowledgedChunkExpiresDespiteReceiveProgress() async throws {
        let transport = HeldAudioTransport(), stream = make(HeldAudioTransport())
        stream.abort()
        let active = make(transport, age: 0.03)
        try active.connect(); active.send(Data(repeating: 0, count: 64))
        for _ in 0..<6 {
            transport.receiveProgress()
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        do { _ = try await active.finish(); XCTFail("Stalled send did not expire") }
        catch { XCTAssertEqual(error as? ResourceLimitError, .streamBacklog) }
        XCTAssertEqual(active.pendingAudioBytes, 0)
    }

    func testOversizeChunkAndConcurrentFloodCannotGrowBudget() async throws {
        let transport = HeldAudioTransport(), stream = make(transport)
        try stream.connect()
        DispatchQueue.concurrentPerform(iterations: 2000) { _ in
            stream.send(Data(repeating: 1, count: 64))
            XCTAssertLessThanOrEqual(stream.pendingAudioBytes, 128)
        }
        do { _ = try await stream.finish(); XCTFail("Flood succeeded") }
        catch { XCTAssertEqual(error as? ResourceLimitError, .streamBacklog) }
        let second = make(HeldAudioTransport()); try second.connect()
        XCTAssertFalse(second.send(Data(repeating: 0, count: 65)))
        do { _ = try await second.finish(); XCTFail("Oversize succeeded") }
        catch { XCTAssertEqual(error as? ResourceLimitError, .streamBacklog) }
    }

    func testAcknowledgementReleasesBudgetAndAbortRejectsFurtherAudio() async throws {
        let transport = HeldAudioTransport(), stream = make(transport)
        try stream.connect(); XCTAssertTrue(stream.send(Data(repeating: 0, count: 64)))
        while transport.sendCount == 0 { await Task.yield() }
        transport.completeSend()
        while stream.pendingAudioBytes != 0 { await Task.yield() }
        XCTAssertTrue(stream.send(Data(repeating: 0, count: 64)))
        stream.abort()
        do { _ = try await stream.finish(); XCTFail("Abort became success") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(stream.send(Data([1]))); XCTAssertEqual(stream.pendingAudioBytes, 0)
    }

    private func make(_ transport: HeldAudioTransport, bytes: Int = 128, age: TimeInterval = 1) -> DeepgramStream {
        DeepgramStream(config: .init(apiKey: "fixture", model: "fixture", language: "en"),
            queueLimits: .init(maxBytes: bytes, maxChunkBytes: 64, maxAge: age), makeTransport: { _ in transport })
    }
}

private final class HeldAudioTransport: DeepgramTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable (Error?) -> Void)?
    private var receiver: (@Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)?
    private var sends = 0, cancellations = 0
    var sendCount: Int { lock.withLock { sends } }
    var cancelCount: Int { lock.withLock { cancellations } }
    func resume() {}
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        lock.withLock { sends += 1; callback = completion }
    }
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) { lock.withLock { receiver = completion } }
    func receiveProgress() {
        let cb = lock.withLock { let result = receiver; receiver = nil; return result }
        cb?(.success(.string(#"{"type":"KeepAlive"}"#)))
    }
    func completeSend() { let cb = lock.withLock { let result = callback; callback = nil; return result }; cb?(nil) }
    func cancel() { lock.withLock { cancellations += 1 } }
}
