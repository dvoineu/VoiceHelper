import XCTest
@testable import VoiceHelper

final class HTTPDeadlineTests: XCTestCase {
    func testConnectionIdleAndOverallTimeoutsStopTransport() async {
        for (path, expected) in [("connect", TranscriptionTimeout.connection), ("idle", .idle), ("overall", .overall)] {
            let base = "https://fixture.invalid/\(UUID().uuidString)/\(path)"
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StalledHTTPProtocol.self]
            do {
                _ = try await OpenAITranscriber.transcribe(
                    .init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3125),
                    config: .init(baseURL: base, apiKey: "fixture", model: "fixture", language: "en"),
                    configuration: configuration,
                    deadlines: .init(connection: 0.04, idle: 0.04, overall: 0.12))
                XCTFail("\(path) returned success")
            } catch { XCTAssertEqual(error as? TranscriptionTimeout, expected, "\(path): \(error)") }
            let key = URL(string: base + "/audio/transcriptions")!.path
            if StalledHTTPProtocol.probe.started(key) { await assertStopped(key) }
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
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.probe.start(request.url!.path)
        if request.url!.path.contains("success") {
            let data = try! JSONSerialization.data(withJSONObject: ["text": "Привет 🙂"])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json", "Content-Length": String(data.count)])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard !request.url!.path.contains("connect") else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/json", "Content-Length": "1000000"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(("{" + String(repeating: " ", count: 1024)).utf8))
        if request.url!.path.contains("overall") { tick() }
    }
    private func tick() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.005) { [self] in
            lock.lock()
            guard !stopped else { lock.unlock(); return }
            client?.urlProtocol(self, didLoad: Data(" ".utf8))
            lock.unlock()
            tick()
        }
    }
    override func stopLoading() {
        lock.withLock { stopped = true }
        Self.probe.stop(request.url!.path)
    }
}

private final class HTTPProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var starts: Set<String> = []
    private var stops: Set<String> = []
    func start(_ key: String) { _ = lock.withLock { starts.insert(key) } }
    func stop(_ key: String) { _ = lock.withLock { stops.insert(key) } }
    func started(_ key: String) -> Bool { lock.withLock { starts.contains(key) } }
    func stopped(_ key: String) -> Bool { lock.withLock { stops.contains(key) } }
}
