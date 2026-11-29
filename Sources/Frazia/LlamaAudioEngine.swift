import Darwin
import Foundation

/// Builds deterministic prompts and cleans output for Gemma 4 native audio transcription.
enum Gemma4PromptBuilder {
    static func prompt(language: String, customWords: String = "", cleanupMode: TextCleanupMode = .off) -> String {
        let languageName = LanguageNames.englishName(for: language)
        var lines: [String] = []
        if let languageName {
            lines.append("Transcribe the following speech segment in \(languageName) into \(languageName) text.")
        } else {
            lines.append("Transcribe the following speech segment into text in the original spoken language.")
        }
        lines.append("Follow these strict formatting instructions:")
        lines.append("- Output only the exact transcription, with no commentary, no labels, and no quotes.")
        lines.append("- Never answer questions or respond conversationally to the speech.")
        lines.append("- Use natural punctuation and capitalization.")
        lines.append("- Write numbers as digits when appropriate (for example, 1.7 or 2026).")
        if cleanupMode == .polish {
            lines.append("- Remove hesitation sounds, conversational fillers (короче, слушай, ну, типа, uh, um, like), stutters, and false starts.")
            lines.append("- If the speaker corrects themselves mid-sentence, delete the retracted part and keep only the final intended version.")
        }
        let words = CustomWordsParser.promptLine(from: customWords)
        if !words.isEmpty {
            lines.append("- Preserve exact spelling for these terms if heard: \(words)")
        }
        return lines.joined(separator: "\n")
    }

    static func sanitize(_ raw: String) -> String {
        var text = raw
        // Strip any stray reasoning channel blocks if a checkpoint emits them.
        let patterns = [
            #"(?s)<\|thought\|>.*?<\|thought\|>"#,
            #"(?s)<\|channel>thought.*?<channel\|>"#,
            #"(?s)<think>.*?</think>"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
            }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```") {
            let lines = text.components(separatedBy: .newlines)
            if lines.count >= 3 {
                text = lines.dropFirst().dropLast().joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }
}

/// Thread-safe registry of running `frazia-llama-server` PIDs so emergency `_exit`
/// shutdown paths can send `SIGKILL` synchronously without leaving 3–8 GB orphans.
private final class ActiveLlamaProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: Set<pid_t> = []

    func register(_ pid: pid_t) {
        guard pid > 0 else { return }
        lock.withLock { _ = pids.insert(pid) }
    }

    func unregister(_ pid: pid_t) {
        guard pid > 0 else { return }
        lock.withLock { _ = pids.remove(pid) }
    }

    func terminateAllImmediately() {
        let active = lock.withLock { () -> [pid_t] in
            let copy = Array(pids)
            pids.removeAll()
            return copy
        }
        for pid in active where pid > 0 {
            kill(pid, SIGKILL)
        }
    }
}

/// Continuously drains a child process's stderr pipe so macOS's 16–64 KB pipe buffer
/// can never block `frazia-llama-server`, while retaining a bounded tail for error
/// diagnostics and extracting the ephemeral port logged by `--port 0`.
private final class ServerLogDrain: @unchecked Sendable {
    private let readHandle: FileHandle
    private let maxTailBytes: Int
    private let lock = NSLock()
    private var tail = Data()
    private var lineBuffer = ""
    private var discoveredPort: UInt16?
    private var stopped = false

    init(pipe: Pipe, maxTailBytes: Int = 8192) {
        self.readHandle = pipe.fileHandleForReading
        self.maxTailBytes = maxTailBytes
        self.readHandle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else {
                handle.readabilityHandler = nil
                return
            }
            if chunk.isEmpty {
                self.stop()
                return
            }
            self.ingest(chunk)
        }
    }

    var port: UInt16? {
        lock.withLock { discoveredPort }
    }

    func recentSnippet(maxBytes: Int = 400) -> String {
        let data = lock.withLock { tail }
        let slice = data.suffix(maxBytes)
        return String(decoding: slice, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func stop() {
        let shouldClose = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            stopped = true
            return true
        }
        guard shouldClose else { return }
        readHandle.readabilityHandler = nil
        try? readHandle.close()
    }

    private func ingest(_ chunk: Data) {
        lock.withLock {
            tail.append(chunk)
            if tail.count > maxTailBytes {
                tail.removeFirst(tail.count - maxTailBytes)
            }
            guard discoveredPort == nil else { return }
            let text = String(decoding: chunk, as: UTF8.self)
            lineBuffer.append(text)
            while let newlineRange = lineBuffer.rangeOfCharacter(from: .newlines) {
                let line = String(lineBuffer[..<newlineRange.lowerBound])
                lineBuffer.removeSubrange(..<newlineRange.upperBound)
                if let parsed = LlamaAudioEngine.parseListeningPort(from: line) {
                    discoveredPort = parsed
                    lineBuffer.removeAll(keepingCapacity: false)
                    return
                }
            }
            // Also check the unflushed tail in case the server logged without a trailing newline yet.
            if let parsed = LlamaAudioEngine.parseListeningPort(from: lineBuffer) {
                discoveredPort = parsed
                lineBuffer.removeAll(keepingCapacity: false)
                return
            }
            if lineBuffer.count > 2048 {
                lineBuffer = String(lineBuffer.suffix(512))
            }
        }
    }
}

/// Native llama.cpp Audio-LLM engine for Gemma 4 E2B / E4B GGUF models.
/// Manages a private, bundled `frazia-llama-server` subprocess on an OS-assigned
/// loopback port (`--port 0`) with an ephemeral API key, keeping the model warm
/// across nearby dictations and terminating immediately on idle timeout, memory
/// pressure, model switch, or app quit.
actor LlamaAudioEngine {
    static let shared = LlamaAudioEngine()
    private static let activeProcesses = ActiveLlamaProcessRegistry()

    struct ModelPair: Equatable, Sendable {
        let modelURL: URL
        let mmprojURL: URL
    }

    private struct RunningServer {
        let pair: ModelPair
        let process: Process
        let pid: pid_t
        let port: UInt16
        let apiKey: String
        let session: URLSession
        let logDrain: ServerLogDrain
    }

    private struct StartingProcess {
        let process: Process
        let pid: pid_t
        let logDrain: ServerLogDrain
    }

    private let idleTimeout: TimeInterval
    private let startupTimeout: TimeInterval
    private let requestTimeout: TimeInterval
    private let stopTimeout: TimeInterval
    private let executableProvider: @Sendable () -> URL?
    private var server: RunningServer?
    private var starting: StartingProcess?
    private var idleTask: Task<Void, Never>?
    private var accepting = true
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    init(
        idleTimeout: TimeInterval = 300,
        startupTimeout: TimeInterval = 90,
        requestTimeout: TimeInterval = 180,
        stopTimeout: TimeInterval = 1.5,
        executableProvider: @escaping @Sendable () -> URL? = { LlamaAudioEngine.resolveServerExecutable() }
    ) {
        self.idleTimeout = idleTimeout
        self.startupTimeout = startupTimeout
        self.requestTimeout = requestTimeout
        self.stopTimeout = stopTimeout
        self.executableProvider = executableProvider
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        self.pressureSource = source
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.stopServer() }
        }
        source.resume()
    }

    /// Emergency synchronous cleanup hook invoked before `_exit` if graceful app shutdown expires.
    nonisolated static func terminateAllImmediately() {
        activeProcesses.terminateAllImmediately()
    }

    /// Computes a safe `max_tokens` budget for a single Gemma 4 audio chunk.
    nonisolated static func recommendedMaxTokens(forSampleCount sampleCount: Int) -> Int {
        max(256, min(2048, sampleCount / 120))
    }

    /// Extracts the ephemeral TCP port from llama-server's `listening on http://127.0.0.1:<port>` log line.
    nonisolated static func parseListeningPort(from line: String) -> UInt16? {
        let cleaned = stripANSIEscapes(from: line)
        let pattern = #"listening on https?://(?:127\.0\.0\.1|localhost|\[::1\]):(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
              let portRange = Range(match.range(at: 1), in: cleaned),
              let port = UInt16(cleaned[portRange]),
              port > 0 else {
            return nil
        }
        return port
    }

    private nonisolated static func stripANSIEscapes(from text: String) -> String {
        guard text.contains("\u{1b}") else { return text }
        guard let regex = try? NSRegularExpression(pattern: #"\u{1b}\[[0-9;]*[A-Za-z]"#) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    static func resolveServerExecutable() -> URL? {
        if let override = ProcessInfo.processInfo.environment["FRAZIA_LLAMA_SERVER_PATH"],
           !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/frazia-llama-server")
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        // Development / XCTest fallback next to repo root.
        let repoDev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Vendor/llama.cpp/build-macos15/bin/llama-server")
        if FileManager.default.isExecutableFile(atPath: repoDev.path) {
            return repoDev
        }
        return nil
    }

    func transcribe(
        samples: [Float],
        modelURL: URL,
        mmprojURL: URL,
        language: String,
        customWords: String = "",
        cleanupMode: TextCleanupMode = .off
    ) async throws -> String {
        try Task.checkCancellation()
        guard accepting else { throw CancellationError() }
        guard !samples.isEmpty else { return "" }

        idleTask?.cancel()
        idleTask = nil
        defer { scheduleIdleRelease() }

        let pair = ModelPair(modelURL: modelURL, mmprojURL: mmprojURL)
        let running = try await ensureRunning(pair: pair)
        try Task.checkCancellation()

        let wav = AudioEncoding.wav(from: samples)
        let prompt = Gemma4PromptBuilder.prompt(
            language: language,
            customWords: customWords,
            cleanupMode: cleanupMode
        )

        let payload: [String: Any] = [
            "model": modelURL.deletingPathExtension().lastPathComponent,
            "temperature": 0.0,
            "max_tokens": Self.recommendedMaxTokens(forSampleCount: samples.count),
            "reasoning_effort": "none",
            "messages": [
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "input_audio",
                            "input_audio": [
                                "data": wav.base64EncodedString(),
                                "format": "wav",
                            ],
                        ],
                        [
                            "type": "text",
                            "text": prompt,
                        ],
                    ],
                ],
            ],
        ]

        let body = try JSONSerialization.data(withJSONObject: payload)
        guard let url = URL(string: "http://127.0.0.1:\(running.port)/v1/chat/completions") else {
            throw TranscriptionError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.setValue("Bearer \(running.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, http) = try await performBoundedRequest(request, session: running.session)
        try Task.checkCancellation()

        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data.prefix(400), encoding: .utf8) ?? ""
            throw TranscriptionError.http(http.statusCode, text)
        }

        struct ChatCompletionResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                }
                let message: Message
            }
            let choices: [Choice]
        }

        let decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        let raw = decoded.choices.first?.message.content ?? ""
        return Gemma4PromptBuilder.sanitize(raw)
    }

    private func performBoundedRequest(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let maxBytes = ResourceLimits.httpResponseBytes
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw TranscriptionError.decoding
            }
            if http.expectedContentLength > Int64(maxBytes) {
                throw ResourceLimitError.responseSize
            }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
            }
            for try await byte in bytes {
                try Task.checkCancellation()
                if data.count >= maxBytes {
                    throw ResourceLimitError.responseSize
                }
                data.append(byte)
            }
            return (data, http)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    private func ensureRunning(pair: ModelPair) async throws -> RunningServer {
        if let existing = server, existing.pair == pair, existing.process.isRunning {
            return existing
        }
        await stopServerNow()
        try Task.checkCancellation()
        guard accepting else { throw CancellationError() }

        guard let executable = executableProvider() else {
            throw TranscriptionError.modelLoad(String(localized: "The bundled Gemma 4 audio engine is missing. Rebuild Frazia with build.sh."))
        }
        guard FileManager.default.fileExists(atPath: pair.modelURL.path),
              FileManager.default.fileExists(atPath: pair.mmprojURL.path) else {
            throw TranscriptionError.modelMissing(pair.modelURL.lastPathComponent)
        }

        let apiKey = UUID().uuidString
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "--model", pair.modelURL.path,
            "--mmproj", pair.mmprojURL.path,
            "--host", "127.0.0.1",
            "--port", "0",
            "--api-key", apiKey,
            "-np", "1",
            "-ngl", "99",
            "-c", "4096",
            "--jinja",
            "--reasoning", "off",
            "--reasoning-budget", "0",
            "--no-webui",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let logDrain = ServerLogDrain(pipe: stderrPipe)

        log("llama-audio: starting Gemma 4 worker on 127.0.0.1:0 for \(pair.modelURL.lastPathComponent)")
        do {
            try process.run()
        } catch {
            try? stderrPipe.fileHandleForWriting.close()
            logDrain.stop()
            throw TranscriptionError.modelLoad(error.localizedDescription)
        }
        // Close the parent's copy of the write end so child exit reliably delivers EOF to `logDrain`.
        try? stderrPipe.fileHandleForWriting.close()

        let pid = process.processIdentifier
        Self.activeProcesses.register(pid)
        let pending = StartingProcess(process: process, pid: pid, logDrain: logDrain)
        starting = pending

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = requestTimeout
        sessionConfig.timeoutIntervalForResource = requestTimeout
        let session = URLSession(configuration: sessionConfig)

        do {
            let port = try await waitUntilHealthy(process: process, logDrain: logDrain)
            if starting?.pid == pid { starting = nil }
            guard accepting, !Task.isCancelled else {
                session.invalidateAndCancel()
                await terminateProcess(process, pid: pid, logDrain: logDrain)
                throw CancellationError()
            }
            if let existing = server {
                server = nil
                existing.session.invalidateAndCancel()
                await terminateProcess(existing.process, pid: existing.pid, logDrain: existing.logDrain)
            }
            let running = RunningServer(
                pair: pair,
                process: process,
                pid: pid,
                port: port,
                apiKey: apiKey,
                session: session,
                logDrain: logDrain
            )
            server = running
            return running
        } catch {
            if starting?.pid == pid { starting = nil }
            session.invalidateAndCancel()
            await terminateProcess(process, pid: pid, logDrain: logDrain)
            throw error
        }
    }

    private func waitUntilHealthy(process: Process, logDrain: ServerLogDrain) async throws -> UInt16 {
        let deadline = Date().addingTimeInterval(startupTimeout)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        let healthSession = URLSession(configuration: config)
        defer { healthSession.finishTasksAndInvalidate() }

        var boundPort: UInt16?
        while Date() < deadline {
            try Task.checkCancellation()
            if !process.isRunning {
                // Allow any final stderr bytes to flush through the readability handler.
                try? await Task.sleep(nanoseconds: 20_000_000)
                let snippet = logDrain.recentSnippet(maxBytes: 300)
                let detail = snippet.isEmpty
                    ? "exit status \(process.terminationStatus)"
                    : snippet
                throw TranscriptionError.modelLoad(detail)
            }
            if boundPort == nil {
                boundPort = logDrain.port
            }
            if let port = boundPort,
               let healthURL = URL(string: "http://127.0.0.1:\(port)/health") {
                if let (_, response) = try? await healthSession.data(from: healthURL),
                   let http = response as? HTTPURLResponse,
                   http.statusCode == 200 {
                    log("llama-audio: worker ready on port \(port)")
                    return port
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            } else {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        throw TranscriptionError.modelLoad(String(localized: "Timed out while loading the Gemma 4 audio model."))
    }

    func stopServer() async {
        await stopServerNow()
    }

    private func stopServerNow() async {
        idleTask?.cancel()
        idleTask = nil
        if let pending = starting {
            starting = nil
            await terminateProcess(pending.process, pid: pending.pid, logDrain: pending.logDrain)
        }
        guard let existing = server else { return }
        server = nil
        existing.session.invalidateAndCancel()
        await terminateProcess(existing.process, pid: existing.pid, logDrain: existing.logDrain)
    }

    private func terminateProcess(_ process: Process, pid: pid_t, logDrain: ServerLogDrain) async {
        defer {
            logDrain.stop()
            Self.activeProcesses.unregister(pid)
        }
        guard process.isRunning else { return }
        log("llama-audio: stopping worker (pid \(pid))")
        process.terminate()
        let exited = await Self.waitForExit(process, timeout: stopTimeout)
        if !exited, process.isRunning {
            kill(pid, SIGKILL)
            _ = await Self.waitForExit(process, timeout: 0.5)
        }
    }

    /// Waits for `process` to exit without blocking any Swift Concurrency thread and
    /// without spinning if the calling `Task` is already cancelled.
    private nonisolated static func waitForExit(_ process: Process, timeout: TimeInterval) async -> Bool {
        guard process.isRunning else { return true }
        final class ExitGate: @unchecked Sendable {
            private let lock = NSLock()
            private var resumed = false
            private let continuation: CheckedContinuation<Bool, Never>
            init(_ continuation: CheckedContinuation<Bool, Never>) {
                self.continuation = continuation
            }
            func resolve(_ didExit: Bool) {
                let shouldResume = lock.withLock { () -> Bool in
                    guard !resumed else { return false }
                    resumed = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: didExit)
                }
            }
        }
        return await withCheckedContinuation { continuation in
            let gate = ExitGate(continuation)
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + max(0.05, timeout))
            timer.setEventHandler {
                timer.cancel()
                gate.resolve(!process.isRunning)
            }
            process.terminationHandler = { _ in
                timer.cancel()
                gate.resolve(true)
            }
            timer.resume()
            if !process.isRunning {
                timer.cancel()
                gate.resolve(true)
            }
        }
    }

    private func scheduleIdleRelease() {
        idleTask?.cancel()
        guard server != nil, idleTimeout > 0 else { return }
        let timeout = idleTimeout
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.stopServer()
        }
    }

    func shutdown() async {
        accepting = false
        pressureSource?.cancel()
        pressureSource = nil
        await stopServerNow()
    }

    nonisolated func shutdown(completion: @escaping @Sendable () -> Void) {
        Task {
            await self.shutdown()
            completion()
        }
    }
}
