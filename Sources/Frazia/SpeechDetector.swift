import Foundation
import CryptoKit
import CWhisper
import Accelerate

struct SpeechAssessment: Sendable {
    enum Decision: String, Sendable { case speech, nonSpeech, uncertain }
    let decision: Decision
    let peak: Float
    var maxProbability: Float? = nil
    /// Trimmed sample bounds (with padding) detected by Silero VAD when speech is found.
    var speechRange: Range<Int>? = nil
    /// Per-frame Silero VAD speech probabilities (1 frame = 512 samples = 32 ms at 16 kHz).
    var frameProbabilities: [Float] = []
    var timedOut = false
    var isQuiet: Bool { peak > 0 && peak < 0.01 }
}

/// At most two shared PCM arrays are admitted. Native VAD state is per analysis,
/// used/freed on this queue; cancellation checks bound each native call to 1.024s
/// of input audio. No native state or disk work belongs to the audio callback.
final class SpeechDetector: @unchecked Sendable {
    static let shared = SpeechDetector()
    static let modelSHA256 = "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987"
    typealias Analysis = @Sendable ([Float], SessionLease) throws -> SpeechAssessment
    private let queue = DispatchQueue(label: "frazia.speech", qos: .userInitiated)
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

    func trimSilence(samples: [Float]) async -> [Float] {
        guard samples.count >= 16000 else { return samples }
        guard let assessment = try? await assess(samples),
              let range = assessment.speechRange,
              range.lowerBound >= 0,
              range.upperBound <= samples.count,
              range.count >= 4000 else {
            return samples
        }
        return Array(samples[range])
    }

    /// Splits long recordings (> `maxChunkSeconds`) on natural Silero VAD pauses so models with
    /// fixed 30s windows (like Whisper) do not drop phrases across window boundaries.
    func speechChunks(samples: [Float], maxChunkSeconds: Double = 25.0) async -> [[Float]] {
        let maxChunkSamples = max(16000 * 5, Int(maxChunkSeconds * AudioRecorder.sampleRate))
        guard samples.count > maxChunkSamples else {
            return [await trimSilence(samples: samples)]
        }
        guard let assessment = try? await assess(samples),
              !assessment.frameProbabilities.isEmpty else {
            return Self.fixedChunks(samples: samples, maxChunkSamples: maxChunkSamples)
        }
        let ranges = Self.splitRanges(
            probabilities: assessment.frameProbabilities,
            totalSamples: samples.count,
            maxChunkSamples: maxChunkSamples
        )
        let slices = ranges.compactMap { range -> [Float]? in
            let lo = max(0, min(samples.count, range.lowerBound))
            let hi = max(lo, min(samples.count, range.upperBound))
            guard hi - lo >= 1600 else { return nil }
            return Array(samples[lo..<hi])
        }
        return slices.isEmpty ? [samples] : slices
    }

    /// Computes pause-aligned speech ranges (each <= `maxChunkSamples`) from 512-sample VAD frames.
    static func splitRanges(
        probabilities: [Float],
        totalSamples: Int,
        maxChunkSamples: Int = 25 * 16000,
        frameSamples: Int = 512,
        paddingSamples: Int = 4000,
        speechThreshold: Float = 0.5,
        minSilenceFrames: Int = 8
    ) -> [Range<Int>] {
        guard totalSamples > 0, !probabilities.isEmpty else { return [] }

        // 1. Collect contiguous speech segments separated by at least `minSilenceFrames` (~256 ms).
        var segments: [(startFrame: Int, endFrame: Int)] = []
        var activeStart: Int? = nil
        var lastSpeech: Int? = nil
        var silenceRun = 0

        for (i, p) in probabilities.enumerated() {
            if p >= speechThreshold {
                if activeStart == nil { activeStart = i }
                lastSpeech = i
                silenceRun = 0
            } else if activeStart != nil {
                silenceRun += 1
                if silenceRun >= minSilenceFrames, let start = activeStart, let end = lastSpeech {
                    segments.append((start, end + 1))
                    activeStart = nil
                    lastSpeech = nil
                    silenceRun = 0
                }
            }
        }
        if let start = activeStart, let end = lastSpeech {
            segments.append((start, end + 1))
        }
        guard !segments.isEmpty else { return [0..<totalSamples] }

        // 2. Pack speech segments greedily into chunks <= maxChunkSamples.
        var packed: [Range<Int>] = []
        var currentStartSample: Int? = nil
        var currentEndSample: Int = 0

        func flushCurrent() {
            guard let start = currentStartSample else { return }
            let lo = max(0, start - paddingSamples)
            let hi = min(totalSamples, currentEndSample + paddingSamples)
            if hi > lo { packed.append(lo..<hi) }
            currentStartSample = nil
        }

        for seg in segments {
            let segStart = seg.startFrame * frameSamples
            let segEnd = min(totalSamples, seg.endFrame * frameSamples)
            let segLen = segEnd - segStart

            // If a single continuous speech segment exceeds maxChunkSamples, split at its lowest-VAD dip.
            if segLen > maxChunkSamples - paddingSamples * 2 {
                flushCurrent()
                var cursorFrame = seg.startFrame
                let maxFrames = max(10, (maxChunkSamples - paddingSamples * 2) / frameSamples)
                while cursorFrame < seg.endFrame {
                    let targetEnd = min(seg.endFrame, cursorFrame + maxFrames)
                    if targetEnd == seg.endFrame {
                        let lo = max(0, cursorFrame * frameSamples - paddingSamples)
                        let hi = min(totalSamples, targetEnd * frameSamples + paddingSamples)
                        if hi > lo { packed.append(lo..<hi) }
                        break
                    }
                    // Look back up to 25% of chunk window for the lowest speech probability frame.
                    let searchStart = max(cursorFrame + maxFrames / 2, targetEnd - maxFrames / 4)
                    var bestSplit = targetEnd
                    var bestProb: Float = .greatestFiniteMagnitude
                    for f in searchStart..<targetEnd where f < probabilities.count {
                        if probabilities[f] < bestProb {
                            bestProb = probabilities[f]
                            bestSplit = f
                        }
                    }
                    let lo = max(0, cursorFrame * frameSamples - paddingSamples)
                    let hi = min(totalSamples, bestSplit * frameSamples + paddingSamples)
                    if hi > lo { packed.append(lo..<hi) }
                    cursorFrame = max(bestSplit, cursorFrame + 1)
                }
                continue
            }

            if let curStart = currentStartSample {
                let candidateSpan = (segEnd + paddingSamples) - max(0, curStart - paddingSamples)
                if candidateSpan <= maxChunkSamples {
                    currentEndSample = segEnd
                } else {
                    flushCurrent()
                    currentStartSample = segStart
                    currentEndSample = segEnd
                }
            } else {
                currentStartSample = segStart
                currentEndSample = segEnd
            }
        }
        flushCurrent()
        return packed.isEmpty ? [0..<totalSamples] : packed
    }

    static func fixedChunks(samples: [Float], maxChunkSamples: Int) -> [[Float]] {
        let step = max(1, maxChunkSamples)
        var result: [[Float]] = []
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + step)
            result.append(Array(samples[offset..<end]))
            offset = end
        }
        return result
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
        var firstSpeechFrame: Int? = nil
        var lastSpeechFrame: Int? = nil
        var frameProbabilities: [Float] = []
        frameProbabilities.reserveCapacity(samples.count / 512 + 4)
        var frameOffset = 0
        let vadWindowSamples = 512
        var buffer = [Float](repeating: 0, count: 16384)
        for start in stride(from: 0, to: samples.count, by: buffer.count) {
            try lease.check()
            if ProcessInfo.processInfo.systemUptime > deadline { return .init(decision: .uncertain, peak: peak, timedOut: true) }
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
            let probCount = Int(whisper_vad_n_probs(context))
            for i in 0..<probCount {
                let probability = probabilities[i]
                guard probability.isFinite else { return .init(decision: .uncertain, peak: peak) }
                frameProbabilities.append(probability)
                maxProbability = max(maxProbability, probability)
                if probability >= 0.5 {
                    consecutive += 1
                    let globalFrame = frameOffset + i
                    if firstSpeechFrame == nil { firstSpeechFrame = globalFrame }
                    lastSpeechFrame = globalFrame
                } else {
                    consecutive = 0
                }
                bestRun = max(bestRun, consecutive)
            }
            frameOffset += probCount
        }
        let decision: SpeechAssessment.Decision = bestRun >= 3 ? .speech : (maxProbability < 0.1 ? .nonSpeech : .uncertain)
        var speechRange: Range<Int>? = nil
        if decision == .speech, let first = firstSpeechFrame, let last = lastSpeechFrame {
            let padding = 4000 // 250 ms at 16 kHz
            let lower = max(0, first * vadWindowSamples - padding)
            let upper = min(samples.count, (last + 1) * vadWindowSamples + padding)
            if upper - lower >= 4000 {
                speechRange = lower..<upper
            }
        }
        return .init(
            decision: decision,
            peak: peak,
            maxProbability: maxProbability,
            speechRange: speechRange,
            frameProbabilities: frameProbabilities
        )
    }
}
