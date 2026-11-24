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

/// Native llama.cpp Audio-LLM engine for Gemma 4 E2B / E4B GGUF models.
/// Manages a private, bundled `frazia-llama-server` subprocess on an ephemeral loopback
/// port with an ephemeral API key, keeping the model warm across nearby dictations and
/// terminating immediately on idle timeout, memory pressure, model switch, or app quit.
actor LlamaAudioEngine {
    static let shared = LlamaAudioEngine()

    struct ModelPair: Equatable, Sendable {
        let modelURL: URL
        let mmprojURL: URL
    }

    private struct RunningServer {
        let pair: ModelPair
        let process: Process
        let port: UInt16
        let apiKey: String
    }

    private let idleTimeout: TimeInterval
    private let startupTimeout: TimeInterval
    private let requestTimeout: TimeInterval
    private var server: RunningServer?
    private var idleTask: Task<Void, Never>?
    private var accepting = true
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    init(idleTimeout: TimeInterval = 300, startupTimeout: TimeInterval = 90, requestTimeout: TimeInterval = 180) {
        self.idleTimeout = idleTimeout
        self.startupTimeout = startupTimeout
        self.requestTimeout = requestTimeout
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.stopServer() }
        }
        self.pressureSource = source
        source.resume()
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
            "max_tokens": max(256, min(2048, samples.count / 120)),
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

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()

        guard let http = response as? HTTPURLResponse else {
            throw TranscriptionError.decoding
        }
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

    private func ensureRunning(pair: ModelPair) async throws -> RunningServer {
        if let existing = server, existing.pair == pair, existing.process.isRunning {
            return existing
        }
        stopServerNow()

        guard let executable = Self.resolveServerExecutable() else {
            throw TranscriptionError.modelLoad(String(localized: "The bundled Gemma 4 audio engine is missing. Rebuild Frazia with build.sh."))
        }
        guard FileManager.default.fileExists(atPath: pair.modelURL.path),
              FileManager.default.fileExists(atPath: pair.mmprojURL.path) else {
            throw TranscriptionError.modelMissing(pair.modelURL.lastPathComponent)
        }

        let port = try Self.allocateLoopbackPort()
        let apiKey = UUID().uuidString
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "--model", pair.modelURL.path,
            "--mmproj", pair.mmprojURL.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--api-key", apiKey,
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

        log("llama-audio: starting Gemma 4 worker on 127.0.0.1:\(port) for \(pair.modelURL.lastPathComponent)")
        do {
            try process.run()
        } catch {
            throw TranscriptionError.modelLoad(error.localizedDescription)
        }

        let running = RunningServer(pair: pair, process: process, port: port, apiKey: apiKey)
        server = running

        do {
            try await waitUntilHealthy(running, stderr: stderrPipe)
            return running
        } catch {
            stopServerNow()
            throw error
        }
    }

    private func waitUntilHealthy(_ running: RunningServer, stderr: Pipe) async throws {
        guard let healthURL = URL(string: "http://127.0.0.1:\(running.port)/health") else {
            throw TranscriptionError.invalidURL
        }
        let deadline = Date().addingTimeInterval(startupTimeout)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        while Date() < deadline {
            try Task.checkCancellation()
            if !running.process.isRunning {
                let errData = stderr.fileHandleForReading.availableData
                let snippet = String(data: errData.prefix(300), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = snippet.isEmpty
                    ? "exit status \(running.process.terminationStatus)"
                    : snippet
                throw TranscriptionError.modelLoad(detail)
            }
            if let (_, response) = try? await session.data(from: healthURL),
               let http = response as? HTTPURLResponse,
               http.statusCode == 200 {
                log("llama-audio: worker ready on port \(running.port)")
                return
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        throw TranscriptionError.modelLoad(String(localized: "Timed out while loading the Gemma 4 audio model."))
    }

    func stopServer() {
        stopServerNow()
    }

    private func stopServerNow() {
        idleTask?.cancel()
        idleTask = nil
        guard let existing = server else { return }
        server = nil
        if existing.process.isRunning {
            log("llama-audio: stopping worker")
            existing.process.terminate()
            let deadline = Date().addingTimeInterval(1.5)
            while existing.process.isRunning, Date() < deadline {
                usleep(25_000)
            }
            if existing.process.isRunning {
                kill(existing.process.processIdentifier, SIGKILL)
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

    func shutdown() {
        accepting = false
        pressureSource?.cancel()
        pressureSource = nil
        stopServerNow()
    }

    nonisolated func shutdown(completion: @escaping @Sendable () -> Void) {
        Task {
            await self.shutdown()
            completion()
        }
    }

    private static func allocateLoopbackPort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw TranscriptionError.modelLoad("Could not allocate local loopback socket")
        }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            throw TranscriptionError.modelLoad("Could not bind local loopback port")
        }
        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &len)
            }
        }
        guard got == 0 else {
            throw TranscriptionError.modelLoad("Could not inspect bound loopback port")
        }
        return UInt16(bigEndian: boundAddr.sin_port)
    }
}
