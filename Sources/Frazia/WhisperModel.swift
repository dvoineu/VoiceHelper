import Foundation
import CWhisper

enum WhisperRuntime {
    // Swift static initialization serializes this process-wide C callback setup.
    private static let configured: Void = { whisper_log_set({ _, _, _ in }, nil) }()
    static func configure() { _ = configured }
}

/// Called exclusively on WhisperEngine's serial native queue.
protocol WhisperModelBackend: AnyObject {
    func load(path: String) throws
    func infer(samples: [Float], language: String, job: InferenceJob) throws -> String
    func infer(samples: [Float], language: String, initialPrompt: String, useBeamSearch: Bool, job: InferenceJob) throws -> String
    func unload()
}

extension WhisperModelBackend {
    func infer(samples: [Float], language: String, initialPrompt: String, useBeamSearch: Bool, job: InferenceJob) throws -> String {
        try infer(samples: samples, language: language, job: job)
    }
}

final class NativeWhisperModel: WhisperModelBackend {
    private var ctx: OpaquePointer?
    func load(path: String) throws {
        var params = whisper_context_default_params()
        params.use_gpu = true
        guard let context = whisper_init_from_file_with_params(path, params) else { throw TranscriptionError.modelLoad(path) }
        ctx = context
    }
    func infer(samples: [Float], language: String, job: InferenceJob) throws -> String {
        try infer(samples: samples, language: language, initialPrompt: "", useBeamSearch: false, job: job)
    }

    func infer(samples: [Float], language: String, initialPrompt: String, useBeamSearch: Bool, job: InferenceJob) throws -> String {
        guard let ctx else { throw TranscriptionError.modelLoad("unloaded") }
        try job.checkCancellation()
        var params = whisper_full_default_params(useBeamSearch ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
        if useBeamSearch {
            params.beam_search.beam_size = 5
        }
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

        let trimmedPrompt = initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptCString = trimmedPrompt.isEmpty ? nil : strdup(trimmedPrompt)
        params.initial_prompt = promptCString.map { UnsafePointer($0) }
        defer { if let promptCString { free(promptCString) } }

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
        return trimmed
    }

    func unload() {
        if let ctx { whisper_free(ctx); self.ctx = nil }
    }
    deinit { unload() }
}
