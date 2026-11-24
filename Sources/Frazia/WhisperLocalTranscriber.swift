import Foundation
import CWhisper

enum TranscriptionError: LocalizedError {
    case missingAPIKey(String)
    case invalidURL
    case http(Int, String)
    case network(String)
    case decoding
    case modelMissing(String)
    case modelLoad(String)
    case inferenceFailed(Int32)
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return String(localized: "No API key for \(provider). Add it in Settings → Recognition.")
        case .invalidURL:
            return String(localized: "The API base URL is not valid.")
        case .http(let code, let body):
            return String(localized: "API error \(code): \(body)")
        case .network(let message):
            return String(localized: "Network error: \(message)")
        case .decoding:
            return String(localized: "Could not read the transcription response.")
        case .modelMissing(let name):
            return String(localized: "Model \(name) is not downloaded yet. Open Settings → Recognition to download it.")
        case .modelLoad(let message):
            return String(localized: "Could not load the local model: \(message)")
        case .inferenceFailed(let code):
            return String(localized: "Local transcription failed (code \(code)).")
        case .emptyAudio:
            return String(localized: "The recording is empty.")
        }
    }
}

/// Local speech-to-text on whisper.cpp (ggml models, Metal on Apple Silicon).
// Context and loadedPath are accessed only on queue, including shutdown.
final class WhisperEngine: @unchecked Sendable {
    static let shared = WhisperEngine()

    private let queue = DispatchQueue(label: "frazia.whisper", qos: .userInitiated)
    private let backend: any WhisperModelBackend
    private let idleTimeout: TimeInterval
    private var idleTimer: DispatchWorkItem?
    private var idleGeneration = UUID()
    private var pressureSource: (any DispatchSourceMemoryPressure)?
    private var loadedPath: String?
    private let jobsLock = NSLock()
    private var acceptingJobs = true
    private var jobs: [UUID: InferenceJob] = [:]
    private let timeout: TimeInterval
    typealias Inference = @Sendable ([Float], String, String, InferenceJob) throws -> String
    private let inference: Inference?
    private let onEncoderBegin: (@Sendable () -> Void)?
    var pendingJobCount: Int { jobsLock.withLock { jobs.count } }

    init(timeout: TimeInterval = 180, idleTimeout: TimeInterval = 300, backend: (any WhisperModelBackend)? = nil, onEncoderBegin: (@Sendable () -> Void)? = nil, inference: Inference? = nil) {
        self.timeout = timeout
        self.idleTimeout = idleTimeout
        self.backend = backend ?? NativeWhisperModel()
        self.inference = inference
        self.onEncoderBegin = onEncoderBegin
        // whisper.cpp logs to stderr by default; keep the console quiet.
        WhisperRuntime.configure()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler { [weak self] in self?.releaseContext() }
        pressureSource = source
        source.resume()
    }

    func transcribe(
        samples: [Float],
        modelPath: String,
        language: String,
        initialPrompt: String = "",
        useBeamSearch: Bool = false
    ) async throws -> String {
        try Task.checkCancellation()
        guard !samples.isEmpty else { return "" }
        log("whisper: queued \(samples.count) samples, model \(modelPath)")
        let id = UUID()
        let job = InferenceJob(onEncoderBegin: onEncoderBegin)
        try jobsLock.withLock {
            guard acceptingJobs else { throw CancellationError() }
            guard jobs.count < 2 else { throw ResourceLimitError.inferenceBusy }
            jobs[id] = job
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                job.install(continuation)
                job.armDeadline(after: timeout)
                queue.async { [self] in
                    idleTimer?.cancel(); idleTimer = nil; idleGeneration = UUID()
                    defer {
                        _ = jobsLock.withLock { jobs.removeValue(forKey: id) }
                        scheduleIdleRelease()
                    }
                    do {
                        try job.checkCancellation()
                        let text = try autoreleasepool {
                            if let inference { return try inference(samples, modelPath, language, job) }
                            return try transcribeSync(
                                samples: samples,
                                modelPath: modelPath,
                                language: language,
                                initialPrompt: initialPrompt,
                                useBeamSearch: useBeamSearch,
                                job: job
                            )
                        }
                        try job.checkCancellation()
                        job.complete(.success(text))
                    } catch {
                        job.complete(.failure(error))
                    }
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    private func transcribeSync(
        samples: [Float],
        modelPath: String,
        language: String,
        initialPrompt: String,
        useBeamSearch: Bool,
        job: InferenceJob
    ) throws -> String {
        try job.checkCancellation()
        if loadedPath != modelPath {
            releaseContext()
            log("whisper: loading model")
            try backend.load(path: modelPath)
            loadedPath = modelPath
        }
        try job.checkCancellation()
        return try backend.infer(
            samples: samples,
            language: language,
            initialPrompt: initialPrompt,
            useBeamSearch: useBeamSearch,
            job: job
        )
    }

    /// Warning/critical pressure queues eviction behind active native work.
    /// Sharing this entry point with the OS handler makes injected stress exact.
    func handleMemoryPressure() {
        queue.async { [self] in releaseContext() }
    }

    /// Releases the loaded Whisper context and waits for the native unload to finish
    /// (used on <16 GB Macs before loading a cleanup LLM to cap peak memory).
    func evictAsync() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                releaseContext()
                continuation.resume()
            }
        }
    }

    private func scheduleIdleRelease() {
        idleTimer?.cancel()
        let generation = UUID()
        idleGeneration = generation
        guard loadedPath != nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.idleGeneration == generation else { return }
            self.releaseContext()
        }
        idleTimer = item
        queue.asyncAfter(deadline: .now() + idleTimeout, execute: item)
    }

    func shutdown(completion: @escaping @Sendable () -> Void) {
        let active = jobsLock.withLock {
            acceptingJobs = false
            return Array(jobs.values)
        }
        active.forEach { $0.cancel() }
        queue.async { [self] in
            pressureSource?.cancel(); pressureSource = nil
            releaseContext()
            completion()
        }
    }

    /// For tests/CLI only. GUI shutdown uses an asynchronous drain and a hard
    /// process-exit fallback; false never permits native destructors to run early.
    @discardableResult
    func shutdownAndWait(timeout: TimeInterval = 3) -> Bool {
        let drained = DispatchSemaphore(value: 0)
        shutdown { drained.signal() }
        return drained.wait(timeout: .now() + timeout) == .success
    }

    private func releaseContext() {
        idleTimer?.cancel(); idleTimer = nil; idleGeneration = UUID()
        autoreleasepool {
            guard loadedPath != nil else { return }
            log("whisper: releasing model")
            backend.unload()
            loadedPath = nil
            log("whisper: model released")
        }
    }

    deinit {
        idleTimer?.cancel(); pressureSource?.cancel()
        if loadedPath != nil {
            let backend = self.backend
            queue.async { autoreleasepool { backend.unload() } }
        }
    }
}
