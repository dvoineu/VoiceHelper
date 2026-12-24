import Foundation

/// Speech-to-text over any OpenAI-compatible `/audio/transcriptions` endpoint:
/// OpenAI (whisper-1, gpt-4o-transcribe), Groq, OpenRouter, local servers, …
enum OpenAITranscriber {
    /// Tests can advance the same cancellable work items on the request queue
    /// without racing a short connection deadline against URLProtocol startup.
    typealias ScheduleTimeout = @Sendable (DispatchQueue, TranscriptionTimeout, TimeInterval, DispatchWorkItem) -> Void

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
                           deadlines: NetworkDeadlines = .init(),
                           scheduleTimeout: @escaping ScheduleTimeout = { queue, _, seconds, item in
                               queue.asyncAfter(deadline: .now() + seconds, execute: item)
                           }) async throws -> String {
        try Task.checkCancellation()
        guard !recording.samples.isEmpty else { throw TranscriptionError.emptyAudio }
        guard !config.apiKey.isEmpty else { throw TranscriptionError.missingAPIKey(String(localized: "the transcription API")) }

        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/audio/transcriptions") else {
            throw TranscriptionError.invalidURL
        }

        let boundary = "Frazia-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Explicit connection/idle/overall timers below own the deadline reason.
        request.timeoutInterval = deadlines.overall + 1
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let body = MultipartAudioBody(samples: recording.samples, model: config.model,
                                      language: config.language, boundary: boundary)
        request.setValue(String(body.byteCount), forHTTPHeaderField: "Content-Length")

        do {
            let operation = TranscriptionHTTPRequest(configuration: configuration, deadlines: deadlines,
                                                     body: body, scheduleTimeout: scheduleTimeout)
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
        } catch let error as ResourceLimitError {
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
    private let queue = DispatchQueue(label: "frazia.http")
    private let configuration: URLSessionConfiguration
    private let deadlines: NetworkDeadlines
    private let scheduleTimeout: OpenAITranscriber.ScheduleTimeout
    private var session: URLSession?
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var result: Result<(Data, URLResponse), Error>?
    private var response: URLResponse?
    private var data = Data()
    private var body: MultipartAudioBody?
    private var uploadStream: MultipartAudioStream?
    private var originalURL: URL?
    private let responseAdmission = NSLock()
    private var receivedBytes = 0
    private var responseLimitReached = false
    private var connectionTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private var overallTimer: DispatchWorkItem?

    init(configuration: URLSessionConfiguration, deadlines: NetworkDeadlines, body: MultipartAudioBody,
         scheduleTimeout: @escaping OpenAITranscriber.ScheduleTimeout) {
        self.configuration = configuration
        self.deadlines = deadlines
        self.body = body
        self.scheduleTimeout = scheduleTimeout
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
                originalURL = request.url
                session.uploadTask(withStreamedRequest: request).resume()
            }
        }
    }

    func cancel() { queue.async { self.finish(.failure(CancellationError())) } }

    private func timer(after seconds: TimeInterval, error: TranscriptionTimeout) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self] in self?.finish(.failure(error)) }
        scheduleTimeout(queue, error, seconds, item)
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
        uploadStream?.close(); uploadStream = nil; body = nil
        session?.invalidateAndCancel()
        session = nil
        let waiter = continuation
        continuation = nil
        waiter?.resume(with: value)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        queue.async {
            guard self.result == nil, let body = self.body else { completionHandler(nil); return }
            self.uploadStream?.close()
            let stream = body.makeStream()
            self.uploadStream = stream
            completionHandler(stream)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        queue.async {
            guard self.result == nil, let original = self.originalURL, let next = request.url,
                  original.scheme == next.scheme, original.host == next.host, original.port == next.port else {
                completionHandler(nil); return
            }
            completionHandler(request)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > Int64(ResourceLimits.httpResponseBytes) {
            queue.async { self.finish(.failure(ResourceLimitError.responseSize)) }
            completionHandler(.cancel)
            return
        }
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
        var reportLimit = false
        let accepted = responseAdmission.withLock {
            guard !responseLimitReached else { return false }
            guard data.count <= ResourceLimits.httpResponseBytes - receivedBytes else {
                responseLimitReached = true; reportLimit = true; return false
            }
            receivedBytes += data.count; return true
        }
        guard accepted else {
            if reportLimit { queue.async { self.finish(.failure(ResourceLimitError.responseSize)) } }
            return
        }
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
