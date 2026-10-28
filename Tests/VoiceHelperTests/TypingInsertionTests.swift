import XCTest
import AppKit
import ApplicationServices
@testable import VoiceHelper

final class TypingInsertionTests: XCTestCase {
    @MainActor
    func testRevokedSessionWhileCaptureIsSuspendedCannotPostFirstChunk() async throws {
        let f = TypingFixture(), gate = TypingCaptureGate(), lease = SessionLease()
        var captures = 0
        var client = f.client
        client.capture = {
            captures += 1
            if captures == 2 { await gate.wait() }
            return f.current
        }
        let task = Task { @MainActor in
            try await TextInjector.insert("old session", method: .type, restoreClipboard: true,
                target: .target(f.target()), client: client, executionLease: lease)
        }
        await waitFor { gate.waiting }
        lease.cancel(); gate.resume()
        do { _ = try await task.value; XCTFail("Revoked session posted text") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(f.received.isEmpty)
    }

    @MainActor
    func testRevocationAfterPrefixStopsLateCaptureAndInjectedClockDoesNotReplay() async throws {
        let f = TypingFixture(), gate = TypingCaptureGate(), lease = SessionLease()
        var captures = 0
        var client = f.client
        client.capture = {
            captures += 1
            if captures == 3 { await gate.wait() }
            return f.current
        }
        client.waitForNextKeystroke = { await Task.yield() }
        let task = Task { @MainActor in
            try await TextInjector.insert(String(repeating: "a", count: 72), method: .type, restoreClipboard: true,
                target: .target(f.target()), client: client, executionLease: lease)
        }
        await waitFor { gate.waiting }
        lease.cancel(); gate.resume()
        let outcome = try await task.value
        XCTAssertEqual(outcome, .typingInterrupted(.init(sentUTF16: 24, totalUTF16: 72), .cancelled))
        XCTAssertEqual(f.received.count, 24)
    }

    @MainActor
    func testTargetChangesAfterPrefixPreserveProgressAndStopEveryRefusal() async throws {
        let cases: [(String, InsertionReason)] = [
            ("process", .focusChanged), ("window", .focusChanged), ("field", .focusChanged),
            ("document", .focusChanged), ("caret", .focusChanged), ("permission", .permissionDenied),
            ("secure", .secureField), ("readonly", .notEditable)
        ]
        for (change, reason) in cases {
            let f = TypingFixture()
            f.afterPost = {
                switch change {
                case "process": f.current = .target(f.target(pid: 22))
                case "window": f.current = .target(f.target(window: AXUIElementCreateApplication(33)))
                case "field": f.current = .target(f.target(element: AXUIElementCreateApplication(44)))
                case "document":
                    var target = f.target(); target.documentContext = "fixture-other-document"
                    f.current = .target(target)
                case "caret":
                    f.selection = NSRange(location: f.selection.location + 1, length: 0)
                    f.current = .target(f.target())
                case "permission": f.current = .manual(.permissionDenied)
                case "secure": f.current = .target(f.target(secure: true))
                default: f.current = .target(f.target(editable: false))
                }
            }
            let outcome = try await f.insert(String(repeating: "a", count: 72))
            XCTAssertEqual(outcome, .typingInterrupted(.init(sentUTF16: 24, totalUTF16: 72), reason), change)
            XCTAssertEqual(f.received, Array(repeating: 97, count: 24), change)
            XCTAssertEqual(f.chunks.count, 1, change)
        }
    }

    @MainActor
    func testEventFailureAfterPrefixRetainsDistinctStoppedOutcome() async throws {
        let f = TypingFixture()
        f.afterPost = { f.failNext = true }
        let outcome = try await f.insert(String(repeating: "b", count: 60))
        XCTAssertEqual(outcome.code, "typingInterrupted")
        XCTAssertEqual(outcome.reason, .eventCreation)
        XCTAssertEqual(outcome.typingProgress, .init(sentUTF16: 24, totalUTF16: 60))
        XCTAssertEqual(f.received, Array(repeating: 98, count: 24))
    }

    @MainActor
    func testCancellationWhilePacingReturnsStoppedOutcomeAndNoLateEvents() async throws {
        let f = TypingFixture()
        let work = Task { @MainActor in try await f.insert(String(repeating: "c", count: 24000)) }
        await waitFor { !f.received.isEmpty }
        let prefix = f.received
        let start = ContinuousClock.now
        work.cancel()
        let outcome = try await work.value
        XCTAssertEqual(outcome.code, "typingInterrupted")
        XCTAssertEqual(outcome.reason, .cancelled)
        XCTAssertEqual(f.received, prefix)
        let elapsed = start.duration(to: .now)
        XCTAssertLessThan(elapsed, .milliseconds(500))
        print("TYPING_CANCEL_METRIC stop-and-return=\(elapsed); sent=\(prefix.count)")
    }

    @MainActor
    func testProductionTyping24000UnitsKeepsMainRunLoopResponsiveAndPreservesOrder() async throws {
        let f = TypingFixture()
        let text = String(repeating: "РУ EN🙂\n", count: 3000)
        XCTAssertEqual(text.utf16.count, 24000)
        let heartbeat = MainHeartbeat()
        let start = ContinuousClock.now
        let outcome = try await f.insert(text)
        heartbeat.stop()
        XCTAssertEqual(outcome, .attemptedUnverified)
        XCTAssertEqual(String(decoding: f.received, as: UTF16.self), text)
        XCTAssertGreaterThan(heartbeat.intervals.count, 100)
        let sorted = heartbeat.intervals.sorted()
        guard !sorted.isEmpty else { return XCTFail("Main run loop did not service its heartbeat") }
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        XCTAssertLessThan(p95, 0.05)
        XCTAssertLessThan(sorted.last ?? .infinity, 0.1)
        print("TYPING_24000 elapsed=\(start.duration(to: .now)) heartbeat_p95_ms=\(p95 * 1000) heartbeat_max_ms=\((sorted.last ?? 0) * 1000) ticks=\(sorted.count)")
    }

    @MainActor
    func testUnicodeBoundariesSelectedRangeAndNewlinesKeepExactOrder() async throws {
        let corpus = ["", "я", String(repeating: "a", count: 23) + "🙂\r\nПривет EN",
                      "👨‍👩‍👧‍👦🇧🇾 e\u{301}\n", String(repeating: "𐐷я🙂\n", count: 24)]
        for text in corpus {
            let f = TypingFixture()
            f.selection = NSRange(location: 3, length: 4); f.current = .target(f.target())
            _ = try await f.insert(text)
            XCTAssertEqual(String(decoding: f.received, as: UTF16.self), text)
            XCTAssertTrue(f.chunks.allSatisfy { chunk in
                !chunk.isEmpty && chunk.count <= 24 && !(0xDC00...0xDFFF).contains(chunk.first!) && !(0xD800...0xDBFF).contains(chunk.last!)
            })
        }
    }

    @MainActor private func waitFor(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertTrue(condition())
    }
}

@MainActor
final class TypingCaptureGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func resume() { let c = continuation; continuation = nil; c?.resume() }
}

@MainActor
final class TypingFixture {
    let element = AXUIElementCreateApplication(11)
    var selection = NSRange(location: 3, length: 0)
    var current: InsertionDestination!
    var received: [UniChar] = []
    var chunks: [[UniChar]] = []
    var afterPost: (() -> Void)?
    var failNext = false
    init() { current = .target(target()) }
    func target(pid: pid_t = 11, element: AXUIElement? = nil, window: AXUIElement? = nil,
                secure: Bool = false, editable: Bool = true) -> InsertionTarget {
        .init(pid: pid, bundleID: "fixture.editor", element: element ?? self.element, window: window,
              selection: selection, editable: editable, secure: secure, axWritable: true)
    }
    var client: InsertionClient {
        .init(capture: { self.current }, replace: { _, _, _ in XCTFail("Typing used AX replacement"); return false },
              verify: { _, _, _ in XCTFail("Typing read without consent"); return false },
              preparePaste: { _ in XCTFail("Typing used Paste"); return {} },
              postUnicode: { units, pid in
            if self.failNext { throw TextInjector.InjectionError.eventCreation }
            XCTAssertEqual(pid, 11)
            self.received += units; self.chunks.append(units)
            self.selection = NSRange(location: self.selection.location + units.count, length: 0)
            self.current = .target(self.target())
            self.afterPost?()
        })
    }
    func insert(_ text: String) async throws -> InsertionOutcome {
        try await TextInjector.insert(text, method: .type, restoreClipboard: true, target: .target(target()), client: client)
    }
}

@MainActor
private final class MainHeartbeat {
    private let timer = DispatchSource.makeTimerSource(queue: .main)
    private var last = ProcessInfo.processInfo.systemUptime
    var intervals: [Double] = []
    init() {
        timer.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.intervals.append(now - self.last); self.last = now
        }
        timer.resume()
    }
    func stop() { timer.cancel() }
}
