import Foundation

/// Output of one local recognition + optional text cleanup pass.
struct LocalPipelineResult: Sendable, Equatable {
    let rawText: String
    let finalText: String
    let secondaryText: String?
    let asrDuration: TimeInterval
    let cleanupDuration: TimeInterval

    var totalDuration: TimeInterval { asrDuration + cleanupDuration }
}

/// Configuration for comparing or executing a local speech recognition pipeline.
struct LocalPipelineConfig: Sendable, Equatable {
    let modelID: String
    let language: String
    let customWords: String
    let trimSilence: Bool
    let useVADChunking: Bool
    let cleanupMode: TextCleanupMode
    let cleanupModelID: String?
    let secondaryModelID: String?
    let useWhisperBeamSearch: Bool

    init(
        modelID: String,
        language: String,
        customWords: String,
        trimSilence: Bool,
        useVADChunking: Bool = true,
        cleanupMode: TextCleanupMode,
        cleanupModelID: String?,
        secondaryModelID: String?,
        useWhisperBeamSearch: Bool
    ) {
        self.modelID = modelID
        self.language = language
        self.customWords = customWords
        self.trimSilence = trimSilence
        self.useVADChunking = useVADChunking
        self.cleanupMode = cleanupMode
        self.cleanupModelID = cleanupModelID
        self.secondaryModelID = secondaryModelID
        self.useWhisperBeamSearch = useWhisperBeamSearch
    }
}

/// Coordinates native local ASR engines (Whisper, Qwen3-ASR, Gemma 4 Audio),
/// optional VAD silence trimming / pause-aligned chunking, optional dual-ASR
/// cross-checking, and optional on-device LLM text cleanup (Qwen 3.5 / Gemma 4 text).
@MainActor
enum LocalTranscriptionPipeline {
    /// Target pause-aligned chunk duration for fixed-window / bounded-context ASR models.
    nonisolated static let vadChunkSeconds: Double = 25.0
    /// Hard upper bound per Gemma 4 Audio request (~700 audio tokens at 25 tok/s, safely inside `-c 4096`
    /// and <= ~1.2 MB Base64 WAV) even when VAD finds no pauses or `useVADChunking` is disabled.
    nonisolated static let gemmaHardMaxChunkSamples: Int = 28 * Int(AudioRecorder.sampleRate)

    static func shouldUseBeamSearch(for modelID: String, hardware: MacHardware = .current) -> Bool {
        hardware.isAppleSilicon && hardware.memoryGB >= 16 && (modelID == "large-v3-turbo" || modelID == "medium")
    }

    /// Splits `samples` into safe chunks when long, transcribes each sequentially with cancellation
    /// checks, and joins non-empty cleaned segments.
    static func transcribeInChunks(
        samples: [Float],
        maxChunkSeconds: Double = vadChunkSeconds,
        useVADChunking: Bool,
        hardMaxChunkSamples: Int? = nil,
        splitWithVAD: ([Float], Double) async -> [[Float]] = { input, seconds in
            await SpeechDetector.shared.speechChunks(samples: input, maxChunkSeconds: seconds)
        },
        transcribeChunk: ([Float]) async throws -> String
    ) async throws -> String {
        guard !samples.isEmpty else { return "" }
        let vadThreshold = Int(maxChunkSeconds * AudioRecorder.sampleRate)
        let needsSplit = (useVADChunking && samples.count > vadThreshold)
            || (hardMaxChunkSamples.map { samples.count > $0 } ?? false)

        guard needsSplit else {
            return try await transcribeChunk(samples)
        }

        let rawChunks: [[Float]]
        if useVADChunking && samples.count > vadThreshold {
            rawChunks = await splitWithVAD(samples, maxChunkSeconds)
        } else {
            rawChunks = [samples]
        }

        // Enforce `hardMaxChunkSamples` on every chunk (guards against VAD fallback returning unsplit long audio).
        let boundedChunks: [[Float]]
        if let limit = hardMaxChunkSamples, limit > 0 {
            boundedChunks = rawChunks.flatMap { chunk -> [[Float]] in
                if chunk.count > limit {
                    return SpeechDetector.fixedChunks(samples: chunk, maxChunkSamples: limit)
                }
                return [chunk]
            }
        } else {
            boundedChunks = rawChunks
        }

        var parts: [String] = []
        for chunk in boundedChunks where !chunk.isEmpty {
            try Task.checkCancellation()
            let part = try await transcribeChunk(chunk)
            let cleaned = SpeechRecognition.clean(part, provider: .local)
            if !cleaned.isEmpty {
                parts.append(cleaned)
            }
        }
        return parts.joined(separator: " ")
    }

    static func transcribeSingleModel(
        samples: [Float],
        modelID: String,
        language: String,
        customWords: String,
        cleanupMode: TextCleanupMode,
        useWhisperBeamSearch: Bool,
        useVADChunking: Bool = true,
        store: ModelStore? = nil
    ) async throws -> String {
        let store = store ?? .shared
        guard let model = store.model(for: modelID), let engine = model.engine else {
            throw TranscriptionError.modelMissing(modelID)
        }
        guard store.isDownloaded(modelID) else {
            throw TranscriptionError.modelMissing(model.displayName)
        }

        switch engine {
        case .whisper:
            guard let modelPath = store.modelPath(for: modelID) else {
                throw TranscriptionError.modelMissing(model.displayName)
            }
            let prompt = CustomWordsParser.whisperInitialPrompt(from: customWords, language: language)
            // Long recordings (>25s) can drop phrases across Whisper's 30s window boundaries;
            // split cleanly on Silero VAD pauses when enabled.
            return try await transcribeInChunks(
                samples: samples,
                maxChunkSeconds: vadChunkSeconds,
                useVADChunking: useVADChunking,
                hardMaxChunkSamples: nil
            ) { chunk in
                try await WhisperEngine.shared.transcribe(
                    samples: chunk,
                    modelPath: modelPath,
                    language: language,
                    initialPrompt: prompt,
                    useBeamSearch: useWhisperBeamSearch
                )
            }

        case .qwen3ASR:
            guard let modelDir = store.modelPath(for: modelID) else {
                throw TranscriptionError.modelMissing(model.displayName)
            }
            return try await MLXAudioASREngine.shared.transcribe(
                samples: samples,
                modelDirectory: modelDir,
                language: language,
                customWords: customWords
            )

        case .gemma4Audio:
            guard let paths = store.gemmaModelPaths(for: modelID) else {
                throw TranscriptionError.modelMissing(model.displayName)
            }
            // Gemma 4 Audio encodes at 25 tokens/sec inside `-c 4096`: split long recordings
            // on Silero VAD pauses and enforce a hard 28s chunk ceiling so 3–10 min dictations
            // never overflow the context window or inflate Base64 payloads.
            return try await transcribeInChunks(
                samples: samples,
                maxChunkSeconds: vadChunkSeconds,
                useVADChunking: useVADChunking,
                hardMaxChunkSamples: gemmaHardMaxChunkSamples
            ) { chunk in
                try await LlamaAudioEngine.shared.transcribe(
                    samples: chunk,
                    modelURL: paths.model,
                    mmprojURL: paths.mmproj,
                    language: language,
                    customWords: customWords,
                    cleanupMode: cleanupMode
                )
            }
        }
    }

    static func run(
        samples: [Float],
        config: LocalPipelineConfig,
        store: ModelStore? = nil
    ) async throws -> LocalPipelineResult {
        let store = store ?? .shared
        try Task.checkCancellation()
        let preparedSamples: [Float]
        if config.trimSilence {
            preparedSamples = await SpeechDetector.shared.trimSilence(samples: samples)
        } else {
            preparedSamples = samples
        }
        try Task.checkCancellation()

        let willRunCleanupLLM = config.cleanupMode != .off
            && config.cleanupModelID.flatMap { store.modelPath(for: $0) } != nil

        // Keep Gemma 4's primary pass strictly faithful when a separate cleanup LLM will run afterwards,
        // so Raw output stays identical across solo vs cleanup runs.
        let primaryASRMode: TextCleanupMode = willRunCleanupLLM ? .off : config.cleanupMode

        let asrStart = ContinuousClock.now
        let primaryRaw = try await transcribeSingleModel(
            samples: preparedSamples,
            modelID: config.modelID,
            language: config.language,
            customWords: config.customWords,
            cleanupMode: primaryASRMode,
            useWhisperBeamSearch: config.useWhisperBeamSearch,
            useVADChunking: config.useVADChunking,
            store: store
        )
        let primaryText = SpeechRecognition.clean(primaryRaw, provider: .local)
        try Task.checkCancellation()

        var secondaryText: String? = nil
        if willRunCleanupLLM,
           let secondaryID = config.secondaryModelID,
           !secondaryID.isEmpty,
           secondaryID != config.modelID,
           store.isDownloaded(secondaryID) {
            let secondRaw = try await transcribeSingleModel(
                samples: preparedSamples,
                modelID: secondaryID,
                language: config.language,
                customWords: config.customWords,
                cleanupMode: .off,
                useWhisperBeamSearch: shouldUseBeamSearch(for: secondaryID),
                useVADChunking: config.useVADChunking,
                store: store
            )
            let cleanedSecond = SpeechRecognition.clean(secondRaw, provider: .local)
            if !cleanedSecond.isEmpty {
                secondaryText = cleanedSecond
            }
        }
        let asrDuration = durationSeconds(from: asrStart.duration(to: .now))

        try Task.checkCancellation()

        guard willRunCleanupLLM,
              let cleanupID = config.cleanupModelID,
              let cleanupDir = store.modelPath(for: cleanupID),
              !primaryText.isEmpty else {
            return LocalPipelineResult(
                rawText: primaryText,
                finalText: primaryText,
                secondaryText: secondaryText,
                asrDuration: asrDuration,
                cleanupDuration: 0
            )
        }

        // On 8 GB Macs (<16 GB unified memory), unload the speech model before loading
        // the cleanup LLM so both models never compete for GPU/unified memory simultaneously.
        if MacHardware.current.memoryGB < 16 {
            await WhisperEngine.shared.evictAsync()
            await MLXAudioASREngine.shared.evict()
            await LlamaAudioEngine.shared.stopServer()
        }

        let cleanupStart = ContinuousClock.now
        let finalText: String
        if let secondaryText, let secondaryID = config.secondaryModelID {
            let primaryName = store.model(for: config.modelID)?.displayName ?? config.modelID
            let secondaryName = store.model(for: secondaryID)?.displayName ?? secondaryID
            finalText = try await MLXTextPostProcessor.shared.arbitrate(
                primaryName: primaryName,
                primaryText: primaryText,
                secondaryName: secondaryName,
                secondaryText: secondaryText,
                modelDirectory: cleanupDir,
                mode: config.cleanupMode,
                language: config.language,
                customWords: config.customWords
            )
        } else {
            finalText = try await MLXTextPostProcessor.shared.cleanup(
                text: primaryText,
                modelDirectory: cleanupDir,
                mode: config.cleanupMode,
                language: config.language,
                customWords: config.customWords
            )
        }
        let cleanupDuration = durationSeconds(from: cleanupStart.duration(to: .now))

        return LocalPipelineResult(
            rawText: primaryText,
            finalText: finalText,
            secondaryText: secondaryText,
            asrDuration: asrDuration,
            cleanupDuration: cleanupDuration
        )
    }

    private static func durationSeconds(from duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
