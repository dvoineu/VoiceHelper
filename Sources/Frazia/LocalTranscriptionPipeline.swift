import Foundation

/// Samples prepared once for a local dictation pass so silence trimming never runs twice
/// when dual-ASR cross-checking is active.
struct PreparedLocalAudio: Sendable {
    let samples: [Float]
    /// Bounds in the trimmed buffer, shared by primary and secondary models.
    var chunkRanges: [Range<Int>]? = nil
}

/// Output of the post-ASR refinement stage (optional secondary ASR cross-check + MLX cleanup LLM).
struct LocalRefinementResult: Sendable, Equatable {
    let finalText: String
    let secondaryText: String?
    let secondaryASRDuration: TimeInterval
    let cleanupDuration: TimeInterval
}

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

    /// Injectable runtime collaborators for deterministic unit testing of pipeline orchestration
    /// (RAM eviction threshold, single-pass VAD trimming, cross-check, cleanup failure recovery).
    struct Dependencies {
        typealias TrimSilence = @MainActor ([Float]) async -> [Float]
        typealias TranscribeModel = @MainActor (
            _ audio: PreparedLocalAudio,
            _ modelID: String,
            _ language: String,
            _ customWords: String,
            _ cleanupMode: TextCleanupMode,
            _ useWhisperBeamSearch: Bool,
            _ useVADChunking: Bool,
            _ store: ModelStore
        ) async throws -> String
        typealias EvictSpeechModels = @MainActor () async -> Void
        typealias CleanupText = @MainActor (
            _ text: String,
            _ modelDirectory: String,
            _ mode: TextCleanupMode,
            _ language: String,
            _ customWords: String
        ) async throws -> String
        typealias ArbitrateText = @MainActor (
            _ primaryName: String,
            _ primaryText: String,
            _ secondaryName: String,
            _ secondaryText: String,
            _ modelDirectory: String,
            _ mode: TextCleanupMode,
            _ language: String,
            _ customWords: String
        ) async throws -> String

        var hardware: MacHardware
        var trimSilence: TrimSilence?
        var transcribeModel: TranscribeModel
        var evictSpeechModels: EvictSpeechModels
        var cleanup: CleanupText
        var arbitrate: ArbitrateText

        init(
            hardware: MacHardware = .current,
            trimSilence: TrimSilence? = nil,
            transcribeModel: TranscribeModel? = nil,
            evictSpeechModels: EvictSpeechModels? = nil,
            cleanup: CleanupText? = nil,
            arbitrate: ArbitrateText? = nil
        ) {
            self.hardware = hardware
            self.trimSilence = trimSilence
            self.transcribeModel = transcribeModel ?? { audio, modelID, language, customWords, cleanupMode, useBeamSearch, useVADChunking, store in
                try await LocalTranscriptionPipeline.transcribeSingleModel(
                    samples: audio.samples,
                    chunkRanges: audio.chunkRanges,
                    modelID: modelID,
                    language: language,
                    customWords: customWords,
                    cleanupMode: cleanupMode,
                    useWhisperBeamSearch: useBeamSearch,
                    useVADChunking: useVADChunking,
                    store: store
                )
            }
            self.evictSpeechModels = evictSpeechModels ?? {
                await LocalTranscriptionPipeline.evictAllSpeechEngines()
            }
            self.cleanup = cleanup ?? { text, modelDirectory, mode, language, customWords in
                try await MLXTextPostProcessor.shared.cleanup(
                    text: text,
                    modelDirectory: modelDirectory,
                    mode: mode,
                    language: language,
                    customWords: customWords
                )
            }
            self.arbitrate = arbitrate ?? { primaryName, primaryText, secondaryName, secondaryText, modelDirectory, mode, language, customWords in
                try await MLXTextPostProcessor.shared.arbitrate(
                    primaryName: primaryName,
                    primaryText: primaryText,
                    secondaryName: secondaryName,
                    secondaryText: secondaryText,
                    modelDirectory: modelDirectory,
                    mode: mode,
                    language: language,
                    customWords: customWords
                )
            }
        }

        static var live: Dependencies { Dependencies() }
    }

    static func shouldUseBeamSearch(for modelID: String, hardware: MacHardware = .current) -> Bool {
        hardware.isAppleSilicon && hardware.memoryGB >= 16 && (modelID == "large-v3-turbo" || modelID == "medium")
    }

    static func evictAllSpeechEngines() async {
        await WhisperEngine.shared.evictAsync()
        await MLXAudioASREngine.shared.evict()
        await LlamaAudioEngine.shared.stopServer()
    }

    /// On 8 GB Macs (<16 GB unified memory), unload all local ASR engines before loading
    /// the cleanup LLM so both models never compete for GPU/unified memory simultaneously.
    static func evictSpeechModelsIfLowMemory(
        hardware: MacHardware = .current,
        evict: (@MainActor () async -> Void)? = nil
    ) async {
        guard hardware.memoryGB < 16 else { return }
        if let evict {
            await evict()
        } else {
            await evictAllSpeechEngines()
        }
    }

    static func willRunCleanup(config: LocalPipelineConfig, store: ModelStore? = nil) -> Bool {
        let store = store ?? .shared
        return config.cleanupMode != .off
            && config.cleanupModelID.flatMap { store.modelPath(for: $0) } != nil
    }

    static func prepareSamples(
        _ samples: [Float],
        trimSilence: Bool,
        useVADChunking: Bool = true,
        assessment: SpeechAssessment? = nil,
        dependencies: Dependencies? = nil
    ) async throws -> PreparedLocalAudio {
        let deps = dependencies ?? .live
        try Task.checkCancellation()
        if trimSilence, let customTrim = deps.trimSilence {
            let prepared = await customTrim(samples)
            try Task.checkCancellation()
            return PreparedLocalAudio(samples: prepared)
        }
        let limit = Int(vadChunkSeconds * AudioRecorder.sampleRate)
        guard (trimSilence && samples.count >= 16000) || (useVADChunking && samples.count > limit) else {
            return PreparedLocalAudio(samples: samples)
        }
        // Standalone pipeline calls have no preceding speech check.
        let analysis: SpeechAssessment?
        if let assessment { analysis = assessment }
        else { analysis = try? await SpeechDetector.shared.assess(samples) }
        try Task.checkCancellation()
        let kept = trimSilence ? (analysis?.trimmedRange(in: samples.indices) ?? samples.indices) : samples.indices
        let ranges = useVADChunking && kept.count > limit
            ? SpeechDetector.chunkRanges(analysis, totalSamples: samples.count, kept: kept, limit: limit) : nil
        return PreparedLocalAudio(samples: kept == samples.indices ? samples : Array(samples[kept]), chunkRanges: ranges)
    }

    static func transcribePrimary(
        prepared: PreparedLocalAudio,
        config: LocalPipelineConfig,
        store: ModelStore? = nil,
        dependencies: Dependencies? = nil
    ) async throws -> String {
        let store = store ?? .shared
        let deps = dependencies ?? .live
        let willRunCleanupLLM = willRunCleanup(config: config, store: store)
        // Keep Gemma 4's primary pass strictly faithful when a separate cleanup LLM will run afterwards,
        // so Raw output stays identical across solo vs cleanup runs.
        let primaryASRMode: TextCleanupMode = willRunCleanupLLM ? .off : config.cleanupMode
        return try await deps.transcribeModel(
            prepared,
            config.modelID,
            config.language,
            config.customWords,
            primaryASRMode,
            config.useWhisperBeamSearch,
            config.useVADChunking,
            store
        )
    }

    /// Runs optional dual-ASR cross-check (reusing `prepared` without re-trimming silence),
    /// evicts ASR engines on <16 GB Macs, and executes MLX text cleanup or arbitration.
    static func refine(
        primaryText: String,
        prepared: PreparedLocalAudio?,
        allowCrossCheck: Bool = true,
        config: LocalPipelineConfig,
        store: ModelStore? = nil,
        dependencies: Dependencies? = nil
    ) async throws -> LocalRefinementResult {
        let store = store ?? .shared
        let deps = dependencies ?? .live
        guard config.cleanupMode != .off,
              !primaryText.isEmpty,
              let cleanupID = config.cleanupModelID,
              let cleanupDir = store.modelPath(for: cleanupID) else {
            return LocalRefinementResult(
                finalText: primaryText,
                secondaryText: nil,
                secondaryASRDuration: 0,
                cleanupDuration: 0
            )
        }
        try Task.checkCancellation()

        var secondaryText: String? = nil
        var secondaryDuration: TimeInterval = 0
        if allowCrossCheck,
           let prepared,
           let secondaryID = config.secondaryModelID,
           !secondaryID.isEmpty,
           secondaryID != config.modelID,
           store.isDownloaded(secondaryID) {
            let secondaryStart = ContinuousClock.now
            let secondRaw = try await deps.transcribeModel(
                prepared,
                secondaryID,
                config.language,
                config.customWords,
                .off,
                shouldUseBeamSearch(for: secondaryID, hardware: deps.hardware),
                config.useVADChunking,
                store
            )
            secondaryDuration = durationSeconds(from: secondaryStart.duration(to: .now))
            let cleanedSecond = SpeechRecognition.clean(secondRaw, provider: .local)
            if !cleanedSecond.isEmpty {
                secondaryText = cleanedSecond
            }
        }
        try Task.checkCancellation()

        await evictSpeechModelsIfLowMemory(hardware: deps.hardware, evict: deps.evictSpeechModels)
        try Task.checkCancellation()

        let cleanupStart = ContinuousClock.now
        let finalText: String
        if let secondaryText, let secondaryID = config.secondaryModelID {
            let primaryName = store.model(for: config.modelID)?.displayName ?? config.modelID
            let secondaryName = store.model(for: secondaryID)?.displayName ?? secondaryID
            finalText = try await deps.arbitrate(
                primaryName,
                primaryText,
                secondaryName,
                secondaryText,
                cleanupDir,
                config.cleanupMode,
                config.language,
                config.customWords
            )
        } else {
            finalText = try await deps.cleanup(
                primaryText,
                cleanupDir,
                config.cleanupMode,
                config.language,
                config.customWords
            )
        }
        let cleanupDuration = durationSeconds(from: cleanupStart.duration(to: .now))

        return LocalRefinementResult(
            finalText: finalText,
            secondaryText: secondaryText,
            secondaryASRDuration: secondaryDuration,
            cleanupDuration: cleanupDuration
        )
    }

    /// Splits `samples` into safe chunks when long, transcribes each sequentially with cancellation
    /// checks, and joins non-empty cleaned segments.
    static func transcribeInChunks(
        samples: [Float],
        maxChunkSeconds: Double = vadChunkSeconds,
        useVADChunking: Bool,
        hardMaxChunkSamples: Int? = nil,
        chunkRanges: [Range<Int>]? = nil,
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
        if useVADChunking, let chunkRanges {
            rawChunks = chunkRanges.map { Array(samples[$0]) }
        } else if useVADChunking && samples.count > vadThreshold {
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
        chunkRanges: [Range<Int>]? = nil,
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
                hardMaxChunkSamples: nil,
                chunkRanges: chunkRanges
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
                hardMaxChunkSamples: gemmaHardMaxChunkSamples,
                chunkRanges: chunkRanges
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
        store: ModelStore? = nil,
        dependencies: Dependencies? = nil
    ) async throws -> LocalPipelineResult {
        let store = store ?? .shared
        let deps = dependencies ?? .live
        let prepared = try await prepareSamples(samples, trimSilence: config.trimSilence,
                                                useVADChunking: config.useVADChunking, dependencies: deps)

        let primaryStart = ContinuousClock.now
        let primaryRaw = try await transcribePrimary(
            prepared: prepared,
            config: config,
            store: store,
            dependencies: deps
        )
        let primaryDuration = durationSeconds(from: primaryStart.duration(to: .now))
        let primaryText = SpeechRecognition.clean(primaryRaw, provider: .local)
        try Task.checkCancellation()

        let refinement = try await refine(
            primaryText: primaryText,
            prepared: prepared,
            allowCrossCheck: true,
            config: config,
            store: store,
            dependencies: deps
        )

        return LocalPipelineResult(
            rawText: primaryText,
            finalText: refinement.finalText,
            secondaryText: refinement.secondaryText,
            asrDuration: primaryDuration + refinement.secondaryASRDuration,
            cleanupDuration: refinement.cleanupDuration
        )
    }

    private static func durationSeconds(from duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
