import Foundation

protocol DeepgramTransport: AnyObject, Sendable {
    func resume()
    func open(completion: @escaping @Sendable (Result<Void, Error>) -> Void)
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void)
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)
    func cancel()
}

extension DeepgramTransport {
    func open(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        resume()
        completion(.success(()))
    }
}

private final class WebSocketOpening: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable (Result<Void, Error>) -> Void)?
    func observe(_ callback: @escaping @Sendable (Result<Void, Error>) -> Void) { lock.withLock { self.callback = callback } }
    func resolve(_ result: Result<Void, Error>) {
        let callback = lock.withLock { let value = self.callback; self.callback = nil; return value }
        callback?(result)
    }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) { resolve(.success(())) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { resolve(.failure(error)) }
    }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        resolve(.failure(TranscriptionError.network(String(localized: "The connection closed before transcription was ready."))))
    }
}

private final class WebSocketTransport: DeepgramTransport, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let opening = WebSocketOpening()
    init(request: URLRequest) {
        session = URLSession(configuration: .ephemeral, delegate: opening, delegateQueue: nil)
        task = session.webSocketTask(with: request)
    }
    func resume() { task.resume() }
    func open(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        opening.observe(completion)
        task.resume()
    }
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        task.send(message, completionHandler: completion)
    }
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {
        task.receive(completionHandler: completion)
    }
    func cancel() {
        opening.resolve(.failure(CancellationError()))
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

/// All mutable state and transport operations belong to `queue`. Public entry
/// points enqueue work there; callbacks never access state on network/audio threads.
final class DeepgramStream: @unchecked Sendable {
    struct Config {
        var apiKey: String
        var model: String
        var language: String
        var baseURL: String? = nil
    }

    private enum State { case new, open, finishing, closed }
    private let queue = DispatchQueue(label: "voicehelper.deepgram")
    private let config: Config
    private let finishTimeout: TimeInterval
    private let deadlines: NetworkDeadlines
    private let makeTransport: @Sendable (URLRequest) -> any DeepgramTransport
    private let admission = NSLock()
    private var didConnect = false
    private let queueLimits: StreamQueueLimits
    // Reserved before capturing Data in a dispatch closure; includes in-flight send.
    private var admitted: [UUID: (bytes: Int, at: TimeInterval)] = [:]
    private var admittedBytes = 0
    private var admissionClosed = false
    private var admissionFailure: ResourceLimitError?
    var pendingAudioBytes: Int { admission.withLock { admittedBytes } }
    private var transport: (any DeepgramTransport)?
    private var state: State = .new
    private var finals: [String] = []
    private var interim = ""
    private var failure: Error?
    private var finishContinuation: CheckedContinuation<String, Error>?
    private var timeout: DispatchWorkItem?
    private var outgoing: [(message: URLSessionWebSocketTask.Message, id: UUID?)] = []
    private var ageTimer: DispatchWorkItem?
    private var sending = false
    private var interimHandler: (@Sendable (String) -> Void)?
    private var failureHandler: (@Sendable (Error) -> Void)?
    private var connected = false
    private var connectionTimer: DispatchWorkItem?
    private var idleTimer: DispatchWorkItem?
    private var overallTimer: DispatchWorkItem?

    /// Delivered on the main queue, outside the stream's serial queue.
    var onInterim: (@Sendable (String) -> Void)? {
        get { queue.sync { interimHandler } }
        set { queue.sync { interimHandler = newValue } }
    }
    var onFailure: (@Sendable (Error) -> Void)? {
        get { queue.sync { failureHandler } }
        set { queue.sync { failureHandler = newValue } }
    }

    init(config: Config, finishTimeout: TimeInterval = 5,
         deadlines: NetworkDeadlines = .init(overall: 1800),
         queueLimits: StreamQueueLimits = .init(),
         makeTransport: @escaping @Sendable (URLRequest) -> any DeepgramTransport = { WebSocketTransport(request: $0) }) {
        self.config = config
        self.finishTimeout = finishTimeout
        self.deadlines = deadlines
        self.makeTransport = makeTransport
        self.queueLimits = queueLimits
    }

    func connect() throws {
        guard !config.apiKey.isEmpty else { throw TranscriptionError.missingAPIKey("Deepgram") }
        guard var components = URLComponents(string: config.baseURL ?? "wss://api.deepgram.com/v1/listen"),
              let scheme = components.scheme, ["ws", "wss"].contains(scheme), components.host != nil else {
            throw TranscriptionError.invalidURL
        }
        components.queryItems = [
            .init(name: "model", value: config.model.isEmpty ? "nova-3" : config.model),
            .init(name: "encoding", value: "linear16"),
            .init(name: "sample_rate", value: "16000"),
            .init(name: "channels", value: "1"),
            .init(name: "interim_results", value: "true"),
            .init(name: "punctuate", value: "true"),
            .init(name: "smart_format", value: "true"),
            .init(name: "endpointing", value: "300"),
            .init(name: "language", value: config.language.isEmpty || config.language == "auto" ? "multi" : config.language),
        ]
        guard let url = components.url else { throw TranscriptionError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("Token \(config.apiKey)", forHTTPHeaderField: "Authorization")
        guard admission.withLock({
            guard !didConnect else { return false }
            didConnect = true
            return true
        }) else { throw TranscriptionError.network(String(localized: "The stream has already been opened.")) }
        let streamRequest = request
        queue.async { [self] in
            guard state == .new else { return }
            transport = makeTransport(streamRequest)
            state = .open
            connectionTimer = timer(after: deadlines.connection, error: .connection)
            overallTimer = timer(after: deadlines.overall, error: .overall)
            transport?.open { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    guard self.state != .closed else { return }
                    switch result {
                    case .success:
                        self.connected = true
                        self.madeProgress()
                        self.sendNext()
                    case .failure(let error): self.close(error: error)
                    }
                }
            }
            receiveNext()
        }
    }

    @discardableResult
    func send(_ chunk: Data) -> Bool {
        guard !chunk.isEmpty else { return true }
        let id = UUID()
        var overflow = false
        let accepted = admission.withLock {
            guard didConnect, !admissionClosed else { return false }
            guard admitted.count < queueLimits.maxChunks,
                  chunk.count <= queueLimits.maxChunkBytes,
                  chunk.count <= queueLimits.maxBytes - admittedBytes else {
                admissionClosed = true; admissionFailure = .streamBacklog; overflow = true
                return false
            }
            admitted[id] = (chunk.count, ProcessInfo.processInfo.systemUptime)
            admittedBytes += chunk.count
            return true
        }
        guard accepted else {
            if overflow { queue.async { self.close(error: ResourceLimitError.streamBacklog) } }
            return false
        }
        queue.async { [self] in
            guard state == .open else { releaseAdmission(id); return }
            outgoing.append((.data(chunk), id))
            armAgeTimer()
            sendNext()
        }
        return true
    }

    func finish() async throws -> String {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if let error = admission.withLock({ admissionFailure }) { close(error: error) }
                    if state == .closed {
                        complete(continuation)
                        return
                    }
                    guard state == .open else {
                        continuation.resume(throwing: TranscriptionError.network(String(localized: "The stream is not ready to finish.")))
                        return
                    }
                    state = .finishing
                    finishContinuation = continuation
                    admission.withLock { admissionClosed = true }
                    outgoing.append((.string("{\"type\":\"CloseStream\"}"), nil))
                    let deadline = DispatchWorkItem { [weak self] in
                        self?.close(error: TranscriptionTimeout.finalization)
                    }
                    timeout = deadline
                    queue.asyncAfter(deadline: .now() + finishTimeout, execute: deadline)
                    sendNext()
                }
            }
        } onCancel: {
            self.abort()
        }
    }

    func abort() {
        admission.withLock { admissionClosed = true }
        queue.async { self.close(error: CancellationError()) }
    }

    private func sendNext() {
        guard connected, !sending, state != .closed, !outgoing.isEmpty, let transport else { return }
        sending = true
        let message = outgoing.removeFirst()
        transport.send(message.message) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard self.state != .closed else { return }
                if let id = message.id { self.releaseAdmission(id) }
                self.armAgeTimer()
                self.sending = false
                if let error { self.close(error: TranscriptionError.network(error.localizedDescription)) }
                else { self.madeProgress(); self.sendNext() }
            }
        }
    }

    private func receiveNext() {
        guard state != .closed, let transport else { return }
        transport.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard self.state != .closed else { return }
                switch result {
                case .success(let message):
                    self.madeProgress()
                    switch message {
                    case .data(let data): self.handle(data)
                    case .string(let text): self.handle(Data(text.utf8))
                    @unknown default: break
                    }
                    self.receiveNext()
                case .failure(let error):
                    self.close(error: TranscriptionError.network(error.localizedDescription))
                }
            }
        }
    }

    private func handle(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return }
        switch type {
        case "Results":
            let alternatives = (object["channel"] as? [String: Any])?["alternatives"] as? [[String: Any]]
            let text = (alternatives?.first?["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if object["is_final"] as? Bool == true {
                if !text.isEmpty { finals.append(text) }
                interim = ""
            } else { interim = text }
            let snapshot = (finals + (interim.isEmpty ? [] : [interim])).joined(separator: " ")
            if let handler = interimHandler { DispatchQueue.main.async { handler(snapshot) } }
        case "Metadata":
            if state == .finishing { close(error: nil) }
        case "Error":
            close(error: TranscriptionError.network(object["description"] as? String ?? String(localized: "Deepgram stream error")))
        default: break
        }
    }

    private func close(error: Error?) {
        guard state != .closed else { return }
        state = .closed
        let error: Error? = admission.withLock {
            admissionClosed = true
            admitted.removeAll(); admittedBytes = 0
            return admissionFailure ?? error
        }
        failure = error
        ageTimer?.cancel(); ageTimer = nil
        timeout?.cancel()
        timeout = nil
        connectionTimer?.cancel(); idleTimer?.cancel(); overallTimer?.cancel()
        connectionTimer = nil; idleTimer = nil; overallTimer = nil
        outgoing.removeAll()
        transport?.cancel()
        transport = nil
        if let continuation = finishContinuation {
            finishContinuation = nil
            complete(continuation)
        }
        if let error, !(error is CancellationError), let handler = failureHandler {
            DispatchQueue.main.async { handler(error) }
        }
    }

    private func releaseAdmission(_ id: UUID) {
        admission.withLock {
            if let entry = admitted.removeValue(forKey: id) { admittedBytes -= entry.bytes }
        }
    }

    private func armAgeTimer() {
        ageTimer?.cancel(); ageTimer = nil
        guard state != .closed,
              let oldest = admission.withLock({ admitted.values.map(\.at).min() }) else { return }
        let delay = max(0, oldest + queueLimits.maxAge - ProcessInfo.processInfo.systemUptime)
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.state != .closed else { return }
            let expired = self.admission.withLock {
                self.admitted.values.contains { ProcessInfo.processInfo.systemUptime - $0.at >= self.queueLimits.maxAge }
            }
            if expired { self.close(error: ResourceLimitError.streamBacklog) }
        }
        ageTimer = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func timer(after seconds: TimeInterval, error: TranscriptionTimeout) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self] in self?.close(error: error) }
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
        return item
    }

    private func madeProgress() {
        guard state != .closed else { return }
        connectionTimer?.cancel()
        connectionTimer = nil
        idleTimer?.cancel()
        idleTimer = timer(after: deadlines.idle, error: .idle)
    }

    private func complete(_ continuation: CheckedContinuation<String, Error>) {
        if let failure { continuation.resume(throwing: failure) }
        else { continuation.resume(returning: finals.joined(separator: " ")) }
    }

    deinit { transport?.cancel() }
}
