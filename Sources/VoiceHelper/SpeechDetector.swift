import Foundation
import CryptoKit
import CWhisper
import Accelerate

struct SpeechAssessment: Sendable {
    enum Decision: String, Sendable { case speech, nonSpeech, uncertain }
    let decision: Decision
    let peak: Float
    var maxProbability: Float? = nil
    var isQuiet: Bool { peak > 0 && peak < 0.01 }
}

/// At most two shared PCM arrays are admitted. Native VAD state is per analysis,
/// used/freed on this queue; cancellation checks bound each native call to 1.024s
/// of input audio. No native state or disk work belongs to the audio callback.
final class SpeechDetector: @unchecked Sendable {
    static let shared = SpeechDetector()
    static let modelSHA256 = "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987"
    typealias Analysis = @Sendable ([Float], SessionLease) throws -> SpeechAssessment
    private let queue = DispatchQueue(label: "voicehelper.speech", qos: .userInitiated)
    private let admission = NSLock()
    private var jobs: [UUID: SessionLease] = [:]
    private var accepting = true
    private let modelURL: @Sendable () -> URL?
    private let analysis: Analysis?
    var pendingAnalysisCount: Int { admission.withLock { jobs.count } }

    init(modelURL: @escaping @Sendable () -> URL? = { bundledModelURL() }, analysis: Analysis? = nil) {
        self.modelURL = modelURL; self.analysis = analysis
        WhisperRuntime.configure()
    }

    static func bundledModelURL() -> URL? {
        // Packaged apps must not fall back to a developer's absolute .build path.
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.url(forResource: "silero-v6.2.0", withExtension: "bin", subdirectory: "SpeechDetection")
        }
        return Bundle.module.url(forResource: "silero-v6.2.0", withExtension: "bin", subdirectory: "SpeechDetection")
    }

    func assess(_ samples: [Float]) async throws -> SpeechAssessment {
        try Task.checkCancellation()
        let lease = SessionLease(), id = UUID()
        try admission.withLock {
            guard accepting else { throw CancellationError() }
            guard jobs.count < 2 else { throw ResourceLimitError.inferenceBusy }
            jobs[id] = lease
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    defer { _ = admission.withLock { jobs.removeValue(forKey: id) } }
                    do {
                        try lease.check()
                        let value = try autoreleasepool {
                            if let analysis { return try analysis(samples, lease) }
                            return try assessSync(samples, lease: lease)
                        }
                        try lease.check()
                        continuation.resume(returning: value)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { lease.cancel() }
    }

    func shutdown(completion: @escaping @Sendable () -> Void) {
        let active = admission.withLock {
            accepting = false
            return Array(jobs.values)
        }
        active.forEach { $0.cancel() }
        queue.async(execute: completion)
    }

    private func assessSync(_ samples: [Float], lease: SessionLease) throws -> SpeechAssessment {
        var peak: Float = 0
        for start in stride(from: 0, to: samples.count, by: 16384) {
            try lease.check()
            let count = min(16384, samples.count - start)
            var maximum: Float = 0, sum: Float = 0
            samples.withUnsafeBufferPointer { input in
                let pointer = input.baseAddress!.advanced(by: start)
                vDSP_sve(pointer, 1, &sum, vDSP_Length(count))
                vDSP_maxmgv(pointer, 1, &maximum, vDSP_Length(count))
            }
            // The sum propagates NaN even if a vector maximum ignores it.
            guard sum.isFinite, maximum.isFinite else { throw SpeechRecognitionFailure.invalid }
            peak = max(peak, maximum)
        }
        if samples.isEmpty || peak == 0 { return .init(decision: .nonSpeech, peak: peak) }
        if samples.count < 4000 { return .init(decision: .uncertain, peak: peak) }
        guard let url = modelURL(),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              bytes.count == 885098,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == Self.modelSHA256 else {
            return .init(decision: .uncertain, peak: peak)
        }
        try lease.check()
        var params = whisper_vad_default_context_params()
        params.n_threads = 1; params.use_gpu = false
        guard let context = url.path.withCString({ whisper_vad_init_from_file_with_params($0, params) }) else {
            return .init(decision: .uncertain, peak: peak)
        }
        defer { whisper_vad_free(context) }
        whisper_vad_reset_state(context)
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var maxProbability: Float = 0, consecutive = 0, bestRun = 0
        var buffer = [Float](repeating: 0, count: 16384)
        for start in stride(from: 0, to: samples.count, by: buffer.count) {
            try lease.check()
            if ProcessInfo.processInfo.systemUptime > deadline { return .init(decision: .uncertain, peak: peak) }
            let count = min(buffer.count, samples.count - start)
            let success = samples.withUnsafeBufferPointer { input in
                buffer.withUnsafeMutableBufferPointer { output in
                    var divisor = peak, scale: Float = 0.5
                    // Divide before multiplying to handle finite subnormal PCM.
                    vDSP_vsdiv(input.baseAddress!.advanced(by: start), 1, &divisor, output.baseAddress!, 1, vDSP_Length(count))
                    vDSP_vsmul(output.baseAddress!, 1, &scale, output.baseAddress!, 1, vDSP_Length(count))
                    return whisper_vad_detect_speech_no_reset(context, output.baseAddress, Int32(count))
                }
            }
            guard success, let probabilities = whisper_vad_probs(context) else {
                return .init(decision: .uncertain, peak: peak)
            }
            for i in 0..<Int(whisper_vad_n_probs(context)) {
                let probability = probabilities[i]
                guard probability.isFinite else { return .init(decision: .uncertain, peak: peak) }
                maxProbability = max(maxProbability, probability)
                consecutive = probability >= 0.5 ? consecutive + 1 : 0
                bestRun = max(bestRun, consecutive)
            }
        }
        let decision: SpeechAssessment.Decision = bestRun >= 3 ? .speech : (maxProbability < 0.1 ? .nonSpeech : .uncertain)
        return .init(decision: decision, peak: peak, maxProbability: maxProbability)
    }
}
