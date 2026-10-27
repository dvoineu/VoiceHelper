import Foundation

/// Speech-to-text over any OpenAI-compatible `/audio/transcriptions` endpoint:
/// OpenAI (whisper-1, gpt-4o-transcribe), Groq, OpenRouter, local servers, …
enum OpenAITranscriber {

    struct Config {
        var baseURL: String
        var apiKey: String
        var model: String
        var language: String?   // nil = auto-detect
    }

    private struct Response: Decodable {
        let text: String
    }

    static func transcribe(_ recording: AudioRecorder.Recording, config: Config,
                           configuration: URLSessionConfiguration = .ephemeral,
                           deadlines: NetworkDeadlines = .init()) async throws -> String {
        try Task.checkCancellation()
        guard !recording.samples.isEmpty else { throw TranscriptionError.emptyAudio }
        guard !config.apiKey.isEmpty else { throw TranscriptionError.missingAPIKey("the transcription API") }

        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/audio/transcriptions") else {
            throw TranscriptionError.invalidURL
        }

        let boundary = "VoiceHelper-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Explicit connection/idle/overall timers below own the deadline reason.
        request.timeoutInterval = deadlines.overall + 1
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append(value.data(using: .utf8)!)
            body.append("\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(AudioEncoding.wav(from: recording.samples))
        try Task.checkCancellation()
        body.append("\r\n".data(using: .utf8)!)

        field("model", config.model.isEmpty ? "whisper-1" : config.model)
        if let language = config.language, !language.isEmpty, language != "auto" {
            field("language", language)
        }
        field("response_format", "json")
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        do {
            let operation = TranscriptionHTTPRequest(configuration: configuration, deadlines: deadlines)
            let (data, response) = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await operation.run(request)
            } onCancel: {
                operation.cancel()
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw TranscriptionError.decoding }
            guard (200..<300).contains(http.statusCode) else {
                let body = String(data: data.prefix(400), encoding: .utf8) ?? ""
                throw TranscriptionError.http(http.statusCode, body)
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            return decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as TranscriptionTimeout {
            throw error
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.network(error.localizedDescription)
        }
    }
}

/// All request state lives on queue. Cancellation may precede continuation
/// installation; result remembers that terminal state and resumes exactly once.
private final class TranscriptionHTTPRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "voicehelper.http")
    private let configuration: URLSessionConfiguration
    private let deadlines: NetworkDeadlines
    private var session: URLSession?
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var result: Result<(Data, URLResponse), Error>?
    private var response: URLResponse?
    private var data = Data()
    private var connectionTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private var overallTimer: DispatchWorkItem?

    init(configuration: URLSessionConfiguration, deadlines: NetworkDeadlines) {
        self.configuration = configuration
        self.deadlines = deadlines
    }

    func run(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                if let result { continuation.resume(with: result); return }
                self.continuation = continuation
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                connectionTimer = timer(after: deadlines.connection, error: .connection)
                overallTimer = timer(after: deadlines.overall, error: .overall)
                session.dataTask(with: request).resume()
            }
        }
    }

    func cancel() { queue.async { self.finish(.failure(CancellationError())) } }

    private func timer(after seconds: TimeInterval, error: TranscriptionTimeout) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self] in self?.finish(.failure(error)) }
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    private func madeProgress() {
        guard result == nil else { return }
        // First upload/response progress proves an HTTP connection is usable.
        // This budget includes DNS/TLS/first progress, not just TCP handshake.
        connectionTimer?.cancel()
        connectionTimer = nil
        idleTimer?.cancel()
        idleTimer = timer(after: deadlines.idle, error: .idle)
    }

    private func finish(_ value: Result<(Data, URLResponse), Error>) {
        guard result == nil else { return }
        result = value
        connectionTimer?.cancel(); idleTimer?.cancel(); overallTimer?.cancel()
        connectionTimer = nil; idleTimer = nil; overallTimer = nil
        session?.invalidateAndCancel()
        session = nil
        let waiter = continuation
        continuation = nil
        waiter?.resume(with: value)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        queue.async {
            guard self.result == nil else { return }
            self.response = response
            self.madeProgress()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        queue.async { self.madeProgress() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        queue.async {
            guard self.result == nil else { return }
            self.data.append(data)
            self.madeProgress()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        queue.async {
            guard self.result == nil else { return }
            if let error { self.finish(.failure(error)) }
            else if let response = self.response { self.finish(.success((self.data, response))) }
            else { self.finish(.failure(TranscriptionError.decoding)) }
        }
    }
}
