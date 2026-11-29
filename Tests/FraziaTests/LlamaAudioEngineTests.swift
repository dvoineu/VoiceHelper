import Darwin
import Foundation
import XCTest
@testable import Frazia

final class LlamaAudioEngineTests: XCTestCase {
    func testParseListeningPortHandlesStandardANSIAndEdgeCases() {
        XCTAssertEqual(
            LlamaAudioEngine.parseListeningPort(from: "srv  server_on_li: listening on http://127.0.0.1:54321"),
            54321
        )
        XCTAssertEqual(
            LlamaAudioEngine.parseListeningPort(from: "\u{1b}[32mI\u{1b}[0m srv  server_on_li: listening on http://127.0.0.1:49152\r"),
            49152
        )
        XCTAssertEqual(
            LlamaAudioEngine.parseListeningPort(from: "listening on http://localhost:8080"),
            8080
        )
        XCTAssertEqual(
            LlamaAudioEngine.parseListeningPort(from: "listening on http://[::1]:61234"),
            61234
        )
        XCTAssertNil(LlamaAudioEngine.parseListeningPort(from: "listening on http://127.0.0.1:0"))
        XCTAssertNil(LlamaAudioEngine.parseListeningPort(from: "listening on http://127.0.0.1:99999"))
        XCTAssertNil(LlamaAudioEngine.parseListeningPort(from: "model loaded"))
    }

    func testEphemeralPortStderrDrainOver256KBAndCleanShutdown() async throws {
        let dir = try makeTempDir("llama-drain")
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelURL = dir.appendingPathComponent("model.gguf")
        let mmprojURL = dir.appendingPathComponent("mmproj.gguf")
        try Data("m".utf8).write(to: modelURL)
        try Data("p".utf8).write(to: mmprojURL)
        let argsLogURL = dir.appendingPathComponent("args.json")

        let scriptURL = try writeMockServer(in: dir, script: """
        #!/usr/bin/env python3
        import json, os, signal, sys
        from http.server import HTTPServer, BaseHTTPRequestHandler

        args = sys.argv[1:]
        with open(\(pythonString(argsLogURL.path)), "w") as f:
            json.dump(args, f)

        api_key = args[args.index("--api-key") + 1] if "--api-key" in args else ""
        counter = {"n": 0}

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *a):
                pass
            def do_GET(self):
                if self.path == "/health":
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(b'{"status":"ok"}')
                else:
                    self.send_response(404)
                    self.end_headers()
            def do_POST(self):
                if self.headers.get("Authorization") != f"Bearer {api_key}":
                    self.send_response(401)
                    self.end_headers()
                    return
                length = int(self.headers.get("Content-Length", "0"))
                _ = self.rfile.read(length)
                counter["n"] += 1
                # Emit >128 KB to stderr per request so an unread pipe would deadlock macOS (~64 KB buffer).
                sys.stderr.write(("X" * 1024 + "\\n") * 140)
                sys.stderr.flush()
                body = json.dumps({
                    "choices": [{"message": {"content": f"ok-{counter['n']}"}}]
                }).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        httpd = HTTPServer(("127.0.0.1", 0), Handler)
        port = httpd.server_address[1]
        signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
        sys.stderr.write(f"srv  server_on_li: listening on http://127.0.0.1:{port}\\n")
        sys.stderr.flush()
        httpd.serve_forever()
        """)

        let engine = LlamaAudioEngine(
            idleTimeout: 60,
            startupTimeout: 10,
            requestTimeout: 10,
            stopTimeout: 1.0,
            executableProvider: { scriptURL }
        )
        let samples = [Float](repeating: 0.1, count: 1600)

        // 3 consecutive requests produce >420 KB of stderr output on the same warm subprocess.
        let r1 = try await engine.transcribe(samples: samples, modelURL: modelURL, mmprojURL: mmprojURL, language: "ru")
        let r2 = try await engine.transcribe(samples: samples, modelURL: modelURL, mmprojURL: mmprojURL, language: "ru")
        let r3 = try await engine.transcribe(samples: samples, modelURL: modelURL, mmprojURL: mmprojURL, language: "ru")
        XCTAssertEqual([r1, r2, r3], ["ok-1", "ok-2", "ok-3"])

        let recordedArgs = try JSONDecoder().decode([String].self, from: Data(contentsOf: argsLogURL))
        XCTAssertTrue(recordedArgs.contains("--port"))
        if let portIdx = recordedArgs.firstIndex(of: "--port"), portIdx + 1 < recordedArgs.count {
            XCTAssertEqual(recordedArgs[portIdx + 1], "0")
        } else {
            XCTFail("Missing --port 0 argument")
        }
        if let npIdx = recordedArgs.firstIndex(of: "-np"), npIdx + 1 < recordedArgs.count {
            XCTAssertEqual(recordedArgs[npIdx + 1], "1")
        } else {
            XCTFail("Missing -np 1 argument")
        }

        await engine.shutdown()
    }

    func testOversizedHTTPResponseIsRejected() async throws {
        let dir = try makeTempDir("llama-oversize")
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelURL = dir.appendingPathComponent("model.gguf")
        let mmprojURL = dir.appendingPathComponent("mmproj.gguf")
        try Data("m".utf8).write(to: modelURL)
        try Data("p".utf8).write(to: mmprojURL)

        let scriptURL = try writeMockServer(in: dir, script: """
        #!/usr/bin/env python3
        import os, signal, sys
        from http.server import HTTPServer, BaseHTTPRequestHandler

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *a):
                pass
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"status":"ok"}')
            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                _ = self.rfile.read(length)
                blob = b"A" * (1024 * 1024 + 64)
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(blob)))
                self.end_headers()
                try:
                    self.wfile.write(blob)
                except BrokenPipeError:
                    pass

        httpd = HTTPServer(("127.0.0.1", 0), Handler)
        port = httpd.server_address[1]
        signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
        sys.stderr.write(f"listening on http://127.0.0.1:{port}\\n")
        sys.stderr.flush()
        httpd.serve_forever()
        """)

        let engine = LlamaAudioEngine(
            idleTimeout: 60,
            startupTimeout: 10,
            requestTimeout: 10,
            stopTimeout: 0.5,
            executableProvider: { scriptURL }
        )
        defer { Task { await engine.shutdown() } }

        do {
            _ = try await engine.transcribe(
                samples: [Float](repeating: 0.1, count: 1600),
                modelURL: modelURL,
                mmprojURL: mmprojURL,
                language: "en"
            )
            XCTFail("Expected ResourceLimitError.responseSize")
        } catch let error as ResourceLimitError {
            XCTAssertEqual(error, .responseSize)
        }
        await engine.shutdown()
    }

    func testStopServerEscalatesToSIGKILLWhenChildIgnoresSIGTERM() async throws {
        let dir = try makeTempDir("llama-sigkill")
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelURL = dir.appendingPathComponent("model.gguf")
        let mmprojURL = dir.appendingPathComponent("mmproj.gguf")
        try Data("m".utf8).write(to: modelURL)
        try Data("p".utf8).write(to: mmprojURL)
        let pidFileURL = dir.appendingPathComponent("child.pid")

        let scriptURL = try writeMockServer(in: dir, script: """
        #!/usr/bin/env python3
        import json, os, signal, sys
        from http.server import HTTPServer, BaseHTTPRequestHandler

        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open(\(pythonString(pidFileURL.path)), "w") as f:
            f.write(str(os.getpid()))

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *a):
                pass
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"status":"ok"}')
            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                _ = self.rfile.read(length)
                body = json.dumps({"choices": [{"message": {"content": "stubborn"}}]}).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        httpd = HTTPServer(("127.0.0.1", 0), Handler)
        port = httpd.server_address[1]
        sys.stderr.write(f"listening on http://127.0.0.1:{port}\\n")
        sys.stderr.flush()
        httpd.serve_forever()
        """)

        let engine = LlamaAudioEngine(
            idleTimeout: 60,
            startupTimeout: 10,
            requestTimeout: 10,
            stopTimeout: 0.2,
            executableProvider: { scriptURL }
        )

        let text = try await engine.transcribe(
            samples: [Float](repeating: 0.1, count: 1600),
            modelURL: modelURL,
            mmprojURL: mmprojURL,
            language: "en"
        )
        XCTAssertEqual(text, "stubborn")

        let pid = try XCTUnwrap(pid_t(String(contentsOf: pidFileURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let start = ContinuousClock.now
        await engine.shutdown()
        let elapsed = start.duration(to: .now)
        XCTAssertLessThan(elapsed, .seconds(2))
        // Process must no longer exist after SIGKILL escalation.
        XCTAssertEqual(kill(pid, 0), -1)
    }

    func testTranscribeCancellationDuringInFlightRequest() async throws {
        let dir = try makeTempDir("llama-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelURL = dir.appendingPathComponent("model.gguf")
        let mmprojURL = dir.appendingPathComponent("mmproj.gguf")
        try Data("m".utf8).write(to: modelURL)
        try Data("p".utf8).write(to: mmprojURL)
        let startedURL = dir.appendingPathComponent("started")

        let scriptURL = try writeMockServer(in: dir, script: """
        #!/usr/bin/env python3
        import os, signal, sys, time
        from http.server import HTTPServer, BaseHTTPRequestHandler

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *a):
                pass
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"status":"ok"}')
            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                _ = self.rfile.read(length)
                with open(\(pythonString(startedURL.path)), "w") as f:
                    f.write("1")
                time.sleep(10)

        httpd = HTTPServer(("127.0.0.1", 0), Handler)
        port = httpd.server_address[1]
        signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
        sys.stderr.write(f"listening on http://127.0.0.1:{port}\\n")
        sys.stderr.flush()
        httpd.serve_forever()
        """)

        let engine = LlamaAudioEngine(
            idleTimeout: 60,
            startupTimeout: 10,
            requestTimeout: 15,
            stopTimeout: 0.3,
            executableProvider: { scriptURL }
        )

        let task = Task {
            try await engine.transcribe(
                samples: [Float](repeating: 0.1, count: 1600),
                modelURL: modelURL,
                mmprojURL: mmprojURL,
                language: "en"
            )
        }

        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: startedURL.path), Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: startedURL.path))

        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected.
        }
        await engine.shutdown()
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeMockServer(in dir: URL, script: String) throws -> URL {
        let url = dir.appendingPathComponent("mock-llama-server.py")
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func pythonString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
