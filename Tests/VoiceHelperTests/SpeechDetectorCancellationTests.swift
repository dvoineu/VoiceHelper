import XCTest
@testable import VoiceHelper

final class SpeechDetectorCancellationTests: XCTestCase {
    func testShutdownCancelsAndDrainsNativeWorkBeforeCompletionAndRejectsNewJobs() async throws {
        let entered = expectation(description: "native entered"), exited = expectation(description: "native exited")
        let detector = SpeechDetector(analysis: { _, lease in
            entered.fulfill()
            defer { exited.fulfill() }
            while true { try lease.check(); Thread.sleep(forTimeInterval: 0.001) }
        })
        let work = Task { try await detector.assess([0.1]) }
        await fulfillment(of: [entered], timeout: 1)
        await withCheckedContinuation { continuation in detector.shutdown { continuation.resume() } }
        await fulfillment(of: [exited], timeout: 0.1)
        do { _ = try await work.value; XCTFail("Shutdown allowed late result") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(detector.pendingAnalysisCount, 0)
        do { _ = try await detector.assess([0.1]); XCTFail("Shutdown accepted analysis") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testCancelledAnalysisStopsAndQueuedCancellationDoesNotEnterNativeBackend() async throws {
        let entered = expectation(description: "analysis entered")
        let detector = SpeechDetector(analysis: { _, lease in
            entered.fulfill()
            while true { try lease.check(); Thread.sleep(forTimeInterval: 0.001) }
        })
        let first = Task { try await detector.assess([0.1]) }
        await fulfillment(of: [entered], timeout: 1)
        let second = Task { try await detector.assess([0.2]) }
        while detector.pendingAnalysisCount < 2 { await Task.yield() }
        do { _ = try await detector.assess([0.3]); XCTFail("Third PCM admitted") }
        catch { XCTAssertEqual(error as? ResourceLimitError, .inferenceBusy) }
        let start = ContinuousClock.now
        second.cancel(); first.cancel()
        for task in [first, second] {
            do { _ = try await task.value; XCTFail("Cancelled VAD succeeded") }
            catch { XCTAssertTrue(error is CancellationError) }
        }
        XCTAssertEqual(detector.pendingAnalysisCount, 0)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
    }
}
