import XCTest
@testable import Frazia

final class HTTPDeadlineTests: XCTestCase {
    func testConnectionIdleAndOverallTimeoutsStopTransport() async throws {
        let cases: [(String, TranscriptionTimeout, [Int], Int)] = [
            ("connect", .connection, [], 40),
            ("idle", .idle, [20], 60),
            ("overall", .overall, [20, 40, 60, 80, 100], 120)
        ]
        for (path, expected, updates, deadline) in cases {
            let base = "https://fixture.invalid/\(UUID().uuidString)/\(path)"
            let key = URL(string: base + "/audio/transcriptions")!.path
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StalledHTTPProtocol.self]
            let clock = RequestClock()
            let work = Task {
                try await OpenAITranscriber.transcribe(
                    .init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3125),
                    config: .init(baseURL: base, apiKey: "fixture", model: "fixture", language: "en"),
                    configuration: configuration,
                    deadlines: .init(connection: 0.04, idle: 0.04, overall: 0.12),
                    scheduleTimeout: { clock.arm(on: $0, reason: $1, after: $2, item: $3) })
            }
            defer { work.cancel() }
            try await waitForEvent { StalledHTTPProtocol.probe.started(key) }

            // First progress at 20 ms cancels connection. Each further chunk
            // restarts idle, but must never extend the 120 ms overall budget.
            for (index, time) in updates.enumerated() {
                XCTAssertEqual(clock.advance(to: time), [])
                StalledHTTPProtocol.probe.sendProgress(key)
                try await waitForEvent { clock.idleArms == index + 1 }
            }
            XCTAssertEqual(clock.advance(to: deadline - 1), [])
            let fired = clock.advance(to: deadline)
            guard fired == [expected] else { return XCTFail("\(path): unexpected timers \(fired)") }
            do {
                _ = try await work.value
                XCTFail("\(path) returned success")
            } catch { XCTAssertEqual(error as? TranscriptionTimeout, expected, "\(path): \(error)") }
            await assertStopped(key)
            XCTAssertEqual(clock.advance(to: 1000), [], "Timers survived completion")
        }
    }

    // The wall clock only bounds a missing callback, never selects the timeout reason.
    private func waitForEvent(_ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while !ready() {
            guard ContinuousClock.now < limit else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func testHTTPCancellationRemainsCancellationError() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StalledHTTPProtocol.self]
        let base = "https://fixture.invalid/\(UUID().uuidString)/connect"
        let key = URL(string: base + "/audio/transcriptions")!.path
        let work = Task {
            try await OpenAITranscriber.transcribe(
                .init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3125),
                config: .init(baseURL: base, apiKey: "fixture", model: "fixture", language: "en"),
                configuration: configuration, deadlines: .init(connection: 1, idle: 1, overall: 1))
        }
        let limit = ContinuousClock.now.advanced(by: .milliseconds(500))
        while !StalledHTTPProtocol.probe.started(key), ContinuousClock.now < limit { await Task.yield() }
        XCTAssertTrue(StalledHTTPProtocol.probe.started(key))
        let start = ContinuousClock.now
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancellation became success") }
        catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        await assertStopped(key)
        print("CANCEL_METRIC HTTP waiter + transport stop: \(start.duration(to: .now))")
    }

    func testSuccessfulHTTPResponseStillDecodesUnicode() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StalledHTTPProtocol.self]
        let text = try await OpenAITranscriber.transcribe(.init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3),
            config: .init(baseURL: "https://fixture.invalid/success", apiKey: "fixture", model: "fixture", language: "ru"),
            configuration: configuration)
        XCTAssertEqual(text, "Привет 🙂")
    }

    private func assertStopped(_ key: String) async {
        let limit = ContinuousClock.now.advanced(by: .milliseconds(500))
        while !StalledHTTPProtocol.probe.stopped(key), ContinuousClock.now < limit { await Task.yield() }
        XCTAssertTrue(StalledHTTPProtocol.probe.stopped(key), "URLProtocol was not stopped")
    }
}

private final class StalledHTTPProtocol: URLProtocol, @unchecked Sendable {
    static let probe = HTTPProbe()
    private let lock = NSLock()
    private var stopped = false
    private var sentHeaders = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url!.path.contains("success") {
            let data = try! JSONSerialization.data(withJSONObject: ["text": "Привет 🙂"])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json", "Content-Length": String(data.count)])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        Self.probe.start(request.url!.path) { [weak self] in self?.sendProgress() }
    }
    private func sendProgress() {
        lock.withLock {
            guard !stopped else { return }
            if !sentHeaders {
                sentHeaders = true
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json", "Content-Length": "1000000"])!, cacheStoragePolicy: .notAllowed)
            } else {
                client?.urlProtocol(self, didLoad: Data(" ".utf8))
            }
        }
    }
    override func stopLoading() {
        lock.withLock { stopped = true }
        Self.probe.stop(request.url!.path)
    }
}

private final class HTTPProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [String: @Sendable () -> Void] = [:]
    private var stops: Set<String> = []
    func start(_ key: String, send: @escaping @Sendable () -> Void) { lock.withLock { active[key] = send } }
    func sendProgress(_ key: String) { lock.withLock { active[key] }?() }
    func stop(_ key: String) { lock.withLock { active[key] = nil; stops.insert(key) } }
    func started(_ key: String) -> Bool { lock.withLock { active[key] != nil } }
    func stopped(_ key: String) -> Bool { lock.withLock { stops.contains(key) } }
}

/// Keep the request's actual cancellation tokens and execute due timers on its serial queue.
private final class RequestClock: @unchecked Sendable {
    private struct Timer {
        let due: Int
        let reason: TranscriptionTimeout
        let queue: DispatchQueue
        let item: DispatchWorkItem
    }
    private let lock = NSLock()
    private var now = 0
    private var timers: [Timer] = []
    private var progress = 0
    var idleArms: Int { lock.withLock { progress } }

    func arm(on queue: DispatchQueue, reason: TranscriptionTimeout, after seconds: TimeInterval, item: DispatchWorkItem) {
        lock.withLock {
            if reason == .idle { progress += 1 }
            timers.append(Timer(due: now + Int((seconds * 1000).rounded()), reason: reason, queue: queue, item: item))
        }
    }

    func advance(to milliseconds: Int) -> [TranscriptionTimeout] {
        let due = lock.withLock {
            precondition(milliseconds >= now)
            now = milliseconds
            let ready = timers.filter { $0.due <= now && !$0.item.isCancelled }
            timers.removeAll { $0.due <= now }
            return ready
        }
        for timer in due { timer.queue.async(execute: timer.item) }
        return due.map(\.reason)
    }
}
