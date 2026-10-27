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
            return "No API key for \(provider). Add it in Settings → Recognition."
        case .invalidURL:
            return "The API base URL is not valid."
        case .http(let code, let body):
            return "API error \(code): \(body)"
        case .network(let message):
            return "Network error: \(message)"
        case .decoding:
            return "Could not read the transcription response."
        case .modelMissing(let name):
            return "Model \(name) is not downloaded yet. Open Settings → Recognition to download it."
        case .modelLoad(let message):
            return "Could not load the local model: \(message)"
        case .inferenceFailed(let code):
            return "Local transcription failed (code \(code))."
        case .emptyAudio:
            return "The recording is empty."
        }
    }
}

/// Local speech-to-text on whisper.cpp (ggml models, Metal on Apple Silicon).
// Context and loadedPath are accessed only on queue, including shutdown.
final class WhisperEngine: @unchecked Sendable {
    static let shared = WhisperEngine()

    private let queue = DispatchQueue(label: "voicehelper.whisper", qos: .userInitiated)
    private var ctx: OpaquePointer?
    private var loadedPath: String?
    private let jobsLock = NSLock()
    private var acceptingJobs = true
    private var jobs: [UUID: InferenceJob] = [:]
    private let timeout: TimeInterval
    typealias Inference = @Sendable ([Float], String, String, InferenceJob) throws -> String
    private let inference: Inference?
    private let onEncoderBegin: (@Sendable () -> Void)?
    var pendingJobCount: Int { jobsLock.withLock { jobs.count } }

    init(timeout: TimeInterval = 180, onEncoderBegin: (@Sendable () -> Void)? = nil, inference: Inference? = nil) {
        self.timeout = timeout
        self.inference = inference
        self.onEncoderBegin = onEncoderBegin
        // whisper.cpp logs to stderr by default; keep the console quiet.
        whisper_log_set({ _, _, _ in }, nil)
    }

    func transcribe(samples: [Float], modelPath: String, language: String) async throws -> String {
        try Task.checkCancellation()
        guard samples.count > Int(AudioRecorder.sampleRate) / 4 else { return "" }
        log("whisper: queued \(samples.count) samples, model \(modelPath)")
        let id = UUID()
        let job = InferenceJob(onEncoderBegin: onEncoderBegin)
        guard jobsLock.withLock({
            guard acceptingJobs else { return false }
            jobs[id] = job
            return true
        }) else { throw CancellationError() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                job.install(continuation)
                job.armDeadline(after: timeout)
                queue.async { [self] in
                    defer { _ = jobsLock.withLock { jobs.removeValue(forKey: id) } }
                    do {
                        try job.checkCancellation()
                        let text = try autoreleasepool {
                            if let inference { return try inference(samples, modelPath, language, job) }
                            return try transcribeSync(samples: samples, modelPath: modelPath, language: language, job: job)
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

    private func transcribeSync(samples: [Float], modelPath: String, language: String, job: InferenceJob) throws -> String {
        try job.checkCancellation()
        if ctx == nil || loadedPath != modelPath {
            log("whisper: loading model")
            if let existing = ctx {
                whisper_free(existing)
                ctx = nil
            }
            var cparams = whisper_context_default_params()
            cparams.use_gpu = true
            guard let newCtx = whisper_init_from_file_with_params(modelPath, cparams) else {
                throw TranscriptionError.modelLoad(modelPath)
            }
            ctx = newCtx
            loadedPath = modelPath
        }
        guard let ctx else { throw TranscriptionError.modelLoad(modelPath) }
        try job.checkCancellation()

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(min(8, ProcessInfo.processInfo.activeProcessorCount))
        params.print_realtime = false
        params.print_progress = false
        params.print_special = false
        params.print_timestamps = false
        params.no_timestamps = true
        params.no_context = true
        params.translate = false
        // ABI validated against whisper.cpp 231638a (see whisper-revision.txt).
        // job stays strongly retained by the queue closure until this call exits.
        let signal = Unmanaged.passUnretained(job).toOpaque()
        params.abort_callback_user_data = signal
        params.abort_callback = { data in
            guard let data else { return false }
            return Unmanaged<InferenceJob>.fromOpaque(data).takeUnretainedValue().shouldAbort
        }
        params.encoder_begin_callback_user_data = signal
        params.encoder_begin_callback = { _, _, data in
            guard let data else { return true }
            return Unmanaged<InferenceJob>.fromOpaque(data).takeUnretainedValue().encoderWillBegin()
        }

        let lang = strdup(language.isEmpty ? "auto" : language)
        params.language = UnsafePointer(lang)
        defer { free(lang) }

        let rc = samples.withUnsafeBufferPointer { ptr -> Int32 in
            whisper_full(ctx, params, ptr.baseAddress, Int32(ptr.count))
        }
        try job.checkCancellation()
        guard rc == 0 else { throw TranscriptionError.inferenceFailed(rc) }

        var text = ""
        let n = whisper_full_n_segments(ctx)
        for i in 0..<n {
            if let cstr = whisper_full_get_segment_text(ctx, Int32(i)) {
                text += String(cString: cstr)
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Drop standalone hallucination markers like [BLANK_AUDIO].
        if trimmed.hasPrefix("["), trimmed.hasSuffix("]") { return "" }
        return trimmed
    }

    func shutdown(completion: @escaping @Sendable () -> Void) {
        let active = jobsLock.withLock {
            acceptingJobs = false
            return Array(jobs.values)
        }
        active.forEach { $0.cancel() }
        queue.async { [self] in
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
        autoreleasepool {
            guard let ctx else { return }
            log("whisper: releasing model")
            whisper_free(ctx)
            self.ctx = nil
            loadedPath = nil
            log("whisper: model released")
        }
    }

    deinit { if let ctx { whisper_free(ctx) } }
}
