import XCTest
import AppKit
@testable import VoiceHelper

final class ShutdownTests: XCTestCase {
    @MainActor
    func testTerminationReplyRunsInAppKitModalLoop() {
        var replied = false
        let keepAlive = Timer(timeInterval: 1, repeats: true) { _ in }
        RunLoop.main.add(keepAlive, forMode: .modalPanel)
        defer { keepAlive.invalidate() }
        TerminationReplyScheduler.schedule { replied = true }
        let limit = Date().addingTimeInterval(0.5)
        while !replied, Date() < limit { _ = RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(replied, "Reply was stranded outside NSModalPanelRunLoopMode")
    }

    func testNativeDrainWithoutApplicationAcknowledgementStillExpires() async {
        let expired = expectation(description: "process deadline remains armed after native drain")
        let coordinator = ShutdownCoordinator(timeout: 0.03)
        coordinator.start(drain: { $0() }, completed: {}, expired: { expired.fulfill() })
        await fulfillment(of: [expired], timeout: 0.2)
    }

    func testDeadlineAlsoCoversBlockedCleanupBeforeNativeDrain() async {
        let expired = expectation(description: "deadline runs despite blocked cleanup")
        let unblock = DispatchSemaphore(value: 0)
        let coordinator = ShutdownCoordinator(timeout: 0.03)
        DispatchQueue.global().async {
            coordinator.start(drain: { _ in _ = unblock.wait(timeout: .now() + 1) },
                              completed: { XCTFail("Blocked cleanup completed") }, expired: { expired.fulfill() })
        }
        await fulfillment(of: [expired], timeout: 0.5)
        unblock.signal()
    }

    func testGracefulShutdownWinsAndRepeatedQuitDoesNotDrainTwice() async {
        let calls = ShutdownCalls()
        let coordinator = ShutdownCoordinator(timeout: 0.03)
        coordinator.start(drain: { done in calls.drain(); done() }, completed: { calls.complete(); coordinator.acknowledgeTermination() }, expired: { calls.expire() })
        coordinator.start(drain: { done in calls.drain(); done() }, completed: { calls.complete(); coordinator.acknowledgeTermination() }, expired: { calls.expire() })
        try? await Task.sleep(nanoseconds: 70_000_000)
        XCTAssertEqual(calls.values, [1, 1, 0])
    }

    func testUncooperativeWorkerExpiresAndLateCompletionIsIgnored() async {
        let expired = expectation(description: "bounded shutdown expired")
        let calls = ShutdownCalls()
        let completion = ShutdownCompletion()
        let coordinator = ShutdownCoordinator(timeout: 0.03)
        let start = ContinuousClock.now
        coordinator.start(drain: { done in calls.drain(); completion.store(done) }, completed: { calls.complete() },
                          expired: { calls.expire(); expired.fulfill() })
        await fulfillment(of: [expired], timeout: 0.5)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        completion.run()
        XCTAssertEqual(calls.values, [1, 0, 1])
    }
}

private final class ShutdownCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var counts = [0, 0, 0]
    var values: [Int] { lock.withLock { counts } }
    func drain() { lock.withLock { counts[0] += 1 } }
    func complete() { lock.withLock { counts[1] += 1 } }
    func expire() { lock.withLock { counts[2] += 1 } }
}

private final class ShutdownCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable () -> Void)?
    func store(_ callback: @escaping @Sendable () -> Void) { lock.withLock { self.callback = callback } }
    func run() { lock.withLock { callback }?() }
}
