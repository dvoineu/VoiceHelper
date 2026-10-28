import XCTest
@testable import VoiceHelper

final class HTTPStreamingIntegrationTests: XCTestCase {
    func testRealHTTPStreamUploadsCompleteWAVAndReplaysOnSameOriginRedirect() async throws {
        let server = try LocalUploadServer()
        defer { server.stop() }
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

    func testRealStalledHTTPUploadCancelsWithoutWaitingForServer() async throws {
        let server = try LocalUploadServer()
        defer { server.stop() }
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
        let server = try LocalUploadServer()
        defer { server.stop() }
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
private final class LocalUploadServer {
    let process = Process()
    let port: Int
    init() throws {
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-u", "-c", #"""
import http.server, json, struct, time
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_POST(self):
        if self.path.startswith('/stall'):
            time.sleep(5)
            return
        body = self.rfile.read(int(self.headers['Content-Length']))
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
        assert size == 32000 and pcm == struct.pack('<h', 8191) * 16000
        assert b'\r\nru\r\n' in body and b'\r\nfixture\r\n' in body
        assert body.endswith(b'--\r\n')
        data = json.dumps({'text': 'complete 16000 ru fixture'}).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
"""#]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.availableData
        guard let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), let port = Int(value) else {
            process.terminate(); throw URLError(.cannotConnectToHost)
        }
        self.port = port
    }
    func stop() { if process.isRunning { process.terminate(); process.waitUntilExit() } }
}
