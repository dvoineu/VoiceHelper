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
    static func shouldUseBeamSearch(for modelID: String, hardware: MacHardware = .current) -> Bool {
        hardware.isAppleSilicon && hardware.memoryGB >= 16 && (modelID == "large-v3-turbo" || modelID == "medium")
    }

    static func transcribeSingleModel(
        samples: [Float],
        modelID: String,
        language: String,
        customWords: String,
        cleanupMode: TextCleanupMode,
        useWhisperBeamSearch: Bool,
        useVADChunking: Bool = true,
        store: ModelStore = .shared
    ) async throws -> String {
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
            if useVADChunking && samples.count > 25 * 16000 {
                let chunks = await SpeechDetector.shared.speechChunks(samples: samples, maxChunkSeconds: 25.0)
                var parts: [String] = []
                for chunk in chunks {
                    try Task.checkCancellation()
                    let part = try await WhisperEngine.shared.transcribe(
                        samples: chunk,
                        modelPath: modelPath,
                        language: language,
                        initialPrompt: prompt,
                        useBeamSearch: useWhisperBeamSearch
                    )
                    let cleaned = SpeechRecognition.clean(part, provider: .local)
                    if !cleaned.isEmpty { parts.append(cleaned) }
                }
                return parts.joined(separator: " ")
            }
            return try await WhisperEngine.shared.transcribe(
                samples: samples,
                modelPath: modelPath,
                language: language,
                initialPrompt: prompt,
                useBeamSearch: useWhisperBeamSearch
            )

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
            return try await LlamaAudioEngine.shared.transcribe(
                samples: samples,
                modelURL: paths.model,
                mmprojURL: paths.mmproj,
                language: language,
                customWords: customWords,
                cleanupMode: cleanupMode
            )
        }
    }

    static func run(
        samples: [Float],
        config: LocalPipelineConfig,
        store: ModelStore = .shared
    ) async throws -> LocalPipelineResult {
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
