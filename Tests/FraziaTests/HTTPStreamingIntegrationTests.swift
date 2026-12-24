import XCTest
import Darwin
@testable import Frazia

final class HTTPStreamingIntegrationTests: XCTestCase {
    private func startServer() async throws -> LocalUploadServer {
        let server = try await LocalUploadServer.start()
        addTeardownBlock {
            let start = ContinuousClock.now
            try await server.stop()
            XCTAssertLessThan(start.duration(to: .now), .seconds(2))
            XCTAssertFalse(server.process.isRunning)
        }
        return server
    }

    func testStopDoesNotDependOnSIGTERM() async throws {
        // A self-exit bounds the regression even on the old blocking teardown.
        let server = try await LocalUploadServer.start(prelude: """
        import os, signal, threading
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        threading.Timer(4, lambda: os._exit(0)).start()
        """)
        let start = ContinuousClock.now
        try await server.stop()
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        XCTAssertFalse(server.process.isRunning)
    }

    func testStopAfterChildExitAndFailedStarts() async throws {
        let server = try await LocalUploadServer.start(prelude: "import os; print(1, flush=True); os._exit(0)")
        let deadline = ContinuousClock.now + .seconds(1)
        while server.process.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(server.process.isRunning)
        let start = ContinuousClock.now
        try await server.stop()
        try await server.stop()
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))

        for (path, prelude) in [("/nonexistent/frazia-fixture", ""), ("/usr/bin/python3", "raise SystemExit(1)")] {
            let before = ContinuousClock.now
            let unexpected: LocalUploadServer
            do {
                unexpected = try await LocalUploadServer.start(executable: path, prelude: prelude)
            } catch {
                XCTAssertNotEqual((error as? URLError)?.code, .timedOut)
                XCTAssertLessThan(before.duration(to: .now), .seconds(2))
                continue
            }
            try await unexpected.stop()
            XCTFail("Launch should have failed")
        }
    }

    func testRepeatedEarlyCancellationReleasesServer() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VH_HTTP_STRESS"] == "1")
        var maximum = Duration.zero
        let initialPipes = openPipeCount()
        for _ in 0..<100 {
            let server = try await LocalUploadServer.start()
            let upload = Task {
                try await OpenAITranscriber.transcribe(.init(samples: [Float](repeating: 0.25, count: 16000), duration: 1),
                    config: .init(baseURL: "http://127.0.0.1:\(server.port)/stall", apiKey: "fixture", model: "fixture", language: nil))
            }
            try? await Task.sleep(for: .milliseconds(15))
            let cancel = ContinuousClock.now
            upload.cancel()
            do { _ = try await upload.value; XCTFail("Cancelled upload returned success") }
            catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            let elapsed = cancel.duration(to: .now)
            XCTAssertLessThan(elapsed, .milliseconds(500))
            print("HTTP_MS cancel=\(SpeechCorpusTests.milliseconds(elapsed))")
            let stop = ContinuousClock.now
            try await server.stop()
            maximum = max(maximum, stop.duration(to: .now))
            XCTAssertFalse(server.process.isRunning)
            try assertPortReleased(server.port)
            try Task.checkCancellation()
        }
        let pipes = openPipeCount()
        XCTAssertLessThanOrEqual(pipes, initialPipes)
        XCTAssertLessThan(maximum, .seconds(2))
        print("HTTP_FIXTURE_METRIC iterations=100 maxStop=\(maximum) pipes=\(initialPipes)/\(pipes)")
    }

    private func openPipeCount() -> Int {
        var info = stat()
        return (0..<getdtablesize()).filter {
            fstat($0, &info) == 0 && (info.st_mode & S_IFMT) == S_IFIFO
        }.count
    }

    private func assertPortReleased(_ port: Int) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        defer { close(fd) }
        var reuse: Int32 = 1
        XCTAssertEqual(setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse))), 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(result, 0, "Loopback port \(port) still bound: errno \(errno)")
    }

    func testRealHTTPStreamUploadsCompleteWAVAndReplaysOnSameOriginRedirect() async throws {
        let server = try await startServer()
        for endpoint in ["normal", "redirect"] {
            let text = try await OpenAITranscriber.transcribe(.init(samples: [Float](repeating: 0.25, count: 16000), duration: 1),
                config: .init(baseURL: "http://127.0.0.1:\(server.port)/\(endpoint)", apiKey: "fixture", model: "fixture", language: "ru"))
            XCTAssertEqual(text, "complete 16000 ru fixture")
        }
        do {
            _ = try await OpenAITranscriber.transcribe(.init(samples: [Float](repeating: 0.25, count: 16000), duration: 1),
                config: .init(baseURL: "http://127.0.0.1:\(server.port)/cross-origin", apiKey: "fixture", model: "fixture", language: "ru"))
            XCTFail("Cross-origin audio redirect followed")
        } catch TranscriptionError.http(let status, _) { XCTAssertEqual(status, 307) }
    }

    func testRealHTTPConsumesMultipleChunksWithExactWAVLength() async throws {
        let server = try await startServer()
        let text = try await OpenAITranscriber.transcribe(
            .init(samples: [Float](repeating: 0.25, count: 160001), duration: 10),
            config: .init(baseURL: "http://127.0.0.1:\(server.port)/long", apiKey: "fixture", model: "fixture", language: "ru"))
        XCTAssertEqual(text, "complete 160001 ru fixture")
    }

    func testLocalUploadLatency() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VH_HTTP_BENCH"] == "1")
        let server = try await startServer()
        let recording = AudioRecorder.Recording(samples: [Float](repeating: 0.25, count: 16000), duration: 1)
        for round in -5..<50 {
            for endpoint in ["normal", "redirect"] {
                let config = OpenAITranscriber.Config(baseURL: "http://127.0.0.1:\(server.port)/\(endpoint)",
                    apiKey: "fixture", model: "fixture", language: "ru")
                let start = ContinuousClock.now
                let text = try await OpenAITranscriber.transcribe(recording, config: config)
                let elapsed = start.duration(to: .now)
                XCTAssertEqual(text, "complete 16000 ru fixture")
                if round >= 0 { print("HTTP_MS \(endpoint)=\(SpeechCorpusTests.milliseconds(elapsed))") }
            }
        }
    }

    func testRealResponseStallFiresWallClockIdleTimeout() async throws {
        let server = try await startServer()
        do {
            _ = try await OpenAITranscriber.transcribe(
                .init(samples: [Float](repeating: 0.25, count: 16000), duration: 1),
                config: .init(baseURL: "http://127.0.0.1:\(server.port)/partial", apiKey: "fixture", model: "fixture", language: "ru"),
                deadlines: .init(idle: 0.04))
            XCTFail("Partial response succeeded")
        } catch { XCTAssertEqual(error as? TranscriptionTimeout, .idle) }
    }

    func testRealStalledHTTPUploadCancelsWithoutWaitingForServer() async throws {
        let server = try await startServer()
        let work = Task {
            try await OpenAITranscriber.transcribe(.init(samples: [Float](repeating: 0.25, count: ResourceLimits.recordingSamples), duration: 600),
                config: .init(baseURL: "http://127.0.0.1:\(server.port)/stall", apiKey: "fixture", model: "fixture", language: nil))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let start = ContinuousClock.now
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled upload returned success") }
        catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        print("HTTP_STREAM_CANCEL_METRIC stalled real server: \(start.duration(to: .now))")
    }

    func testRealHTTPResponseLimitDoesNotReturnPartialSuccess() async throws {
        let server = try await startServer()
        for endpoint in ["oversize", "oversize-stream"] {
            do {
                _ = try await OpenAITranscriber.transcribe(.init(samples: [Float](repeating: 0.25, count: 16000), duration: 1),
                    config: .init(baseURL: "http://127.0.0.1:\(server.port)/\(endpoint)", apiKey: "fixture", model: "fixture", language: nil))
                XCTFail("Oversized response succeeded")
            } catch { XCTAssertEqual(error as? ResourceLimitError, .responseSize, "Actual: \(error)") }
        }
    }
}

/// Localhost only. No recordings, files, API calls, credentials or content logs.
private struct LocalUploadServer {
    let process: Process
    let port: Int
    private let lifetime: FileHandle
    private let exited: DispatchGroup

    // Neither launch nor a bounded pipe/exit wait should occupy a cooperative worker.
    private static let queue = DispatchQueue(label: "FraziaTests.LocalUploadServer")
    private static func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    static func start(executable: String = "/usr/bin/python3", prelude: String = "") async throws -> Self {
        try await onQueue {
            let process = Process()
            let input = Pipe(), output = Pipe()
            let exited = DispatchGroup()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["-u", "-c", prelude + "\n" + script]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            exited.enter()
            process.terminationHandler = { _ in exited.leave() }
            defer {
                try? input.fileHandleForReading.close()
                try? output.fileHandleForWriting.close()
                try? output.fileHandleForReading.close()
            }
            do { try process.run() }
            catch {
                try? input.fileHandleForWriting.close()
                throw error
            }
            // The child announces the port in one atomic write, or closes stdout on failure.
            let reader = output.fileHandleForReading
            var event = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&event, 1, 1500) == 1, event.revents & Int16(POLLIN) != 0,
                  let port = UInt16(String(decoding: reader.availableData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
                try close(input.fileHandleForWriting, exited: exited)
                throw URLError(.cannotConnectToHost)
            }
            return Self(process: process, port: Int(port), lifetime: input.fileHandleForWriting, exited: exited)
        }
    }

    func stop() async throws {
        try await Self.onQueue { try Self.close(lifetime, exited: exited) }
    }

    // The child's main thread watches only this pipe. EOF is specific to this
    // child, including if XCTest dies. No PID lookup, signals or waitUntilExit.
    private static func close(_ lifetime: FileHandle, exited: DispatchGroup) throws {
        try lifetime.close()
        guard exited.wait(timeout: .now() + .milliseconds(1500)) == .success else {
            throw URLError(.timedOut)
        }
    }

    private static let script = #"""
import http.server, json, os, struct, sys, threading, time
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        if self.path.startswith('/stall'):
            time.sleep(5)
            return
        body = self.rfile.read(int(self.headers['Content-Length']))
        if self.path.startswith('/partial'):
            self.send_response(200)
            self.send_header('Content-Length', '1024')
            self.end_headers()
            self.wfile.write(b'{')
            self.wfile.flush()
            time.sleep(5)
            return
        if self.path.startswith('/cross-origin'):
            self.send_response(307)
            self.send_header('Location', 'http://127.0.0.1:1/forbidden')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if self.path.startswith('/redirect'):
            self.send_response(307)
            self.send_header('Location', '/normal/audio/transcriptions')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if self.path.startswith('/oversize'):
            self.send_response(200)
            if not self.path.startswith('/oversize-stream'):
                self.send_header('Content-Length', str(2 * 1024 * 1024))
            self.end_headers()
            try:
                for _ in range(32): self.wfile.write(b' ' * 65536)
            except (BrokenPipeError, ConnectionResetError): pass
            return
        start = body.index(b'RIFF')
        size = struct.unpack_from('<I', body, start + 40)[0]
        pcm = body[start + 44:start + 44 + size]
        frames = 160001 if self.path.startswith('/long') else 16000
        assert size == frames * 2 and pcm == struct.pack('<h', 8191) * frames
        assert b'\r\nru\r\n' in body and b'\r\nfixture\r\n' in body
        assert body.endswith(b'--\r\n')
        data = json.dumps({'text': 'complete %d ru fixture' % frames}).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
os.write(1, ('%d\n' % server.server_port).encode())
sys.stdin.buffer.read(1)
os._exit(0)
"""#
}
