import Foundation

/// Immutable snapshot of provider and model parameters captured when dictation starts.
struct DictationTranscriptionConfig {
    var provider: STTProvider
    var modelID: String
    var language: String
    var openAI: OpenAITranscriber.Config
    var deepgram: DeepgramStream.Config

    var savedConfig: SavedRecognitionConfig {
        let model: String
        let endpoint: String?
        switch provider {
        case .local:
            model = modelID
            endpoint = nil
        case .openai:
            model = openAI.model
            endpoint = openAI.baseURL
        case .deepgram:
            model = deepgram.model
            endpoint = deepgram.baseURL
        }
        return .init(provider: provider, model: model, language: language, endpoint: endpoint)
    }

    var engineLabel: String {
        let model: String
        switch provider {
        case .local: model = modelID
        case .openai: model = openAI.model
        case .deepgram: model = deepgram.model
        }
        return "\(provider.shortLabel) · \(model)"
    }
}

/// Dispatches speech recognition across Local (`LocalTranscriptionPipeline`), OpenAI, and
/// Deepgram (live stream finalization or one-shot streaming) and runs post-recognition text cleanup.
@MainActor
struct DictationTranscriptionCoordinator {
    struct RecognitionOutcome {
        let result: SpeechRecognitionResult
        let preparedLocalAudio: PreparedLocalAudio?
    }

    let modelStore: ModelStore
    let localPipelineDependencies: LocalTranscriptionPipeline.Dependencies
    let assessSpeech: @MainActor ([Float]) async throws -> SpeechAssessment
    let makeDeepgramStream: (DeepgramStream.Config) -> DeepgramStream
    let transcribeOpenAI: @MainActor (AudioRecorder.Recording, OpenAITranscriber.Config) async throws -> String

    init(
        modelStore: ModelStore,
        localPipelineDependencies: LocalTranscriptionPipeline.Dependencies,
        assessSpeech: @escaping @MainActor ([Float]) async throws -> SpeechAssessment,
        makeDeepgramStream: @escaping (DeepgramStream.Config) -> DeepgramStream,
        transcribeOpenAI: (@MainActor (AudioRecorder.Recording, OpenAITranscriber.Config) async throws -> String)? = nil
    ) {
        self.modelStore = modelStore
        self.localPipelineDependencies = localPipelineDependencies
        self.assessSpeech = assessSpeech
        self.makeDeepgramStream = makeDeepgramStream
        self.transcribeOpenAI = transcribeOpenAI ?? { recording, config in
            try await OpenAITranscriber.transcribe(recording, config: config)
        }
    }

    func recognize(
        _ recording: AudioRecorder.Recording,
        config: DictationTranscriptionConfig,
        localConfig: LocalPipelineConfig,
        activeDeepgram: DeepgramStream?,
        manualRetry: Bool = false
    ) async throws -> RecognitionOutcome {
        var preparedLocalAudio: PreparedLocalAudio?
        let result = try await SpeechRecognition.perform(
            samples: recording.samples,
            provider: config.provider,
            manualRetry: manualRetry,
            alreadyStreaming: config.provider == .deepgram && activeDeepgram != nil,
            assess: assessSpeech,
            transcribe: { assessment in
                let outcome = try await self.requestTranscription(
                    recording,
                    assessment: assessment,
                    config: config,
                    localConfig: localConfig,
                    activeDeepgram: activeDeepgram
                )
                preparedLocalAudio = outcome.preparedLocalAudio
                return outcome.text
            }
        )
        return RecognitionOutcome(result: result, preparedLocalAudio: preparedLocalAudio)
    }

    func refine(
        _ primaryText: String,
        preparedLocalAudio: PreparedLocalAudio?,
        config: DictationTranscriptionConfig,
        localConfig: LocalPipelineConfig
    ) async throws -> String {
        let refinement = try await LocalTranscriptionPipeline.refine(
            primaryText: primaryText,
            prepared: preparedLocalAudio,
            allowCrossCheck: config.provider == .local,
            config: localConfig,
            store: modelStore,
            dependencies: localPipelineDependencies
        )
        return refinement.finalText
    }

    private func requestTranscription(
        _ recording: AudioRecorder.Recording,
        assessment: SpeechAssessment,
        config: DictationTranscriptionConfig,
        localConfig: LocalPipelineConfig,
        activeDeepgram: DeepgramStream?
    ) async throws -> (text: String, preparedLocalAudio: PreparedLocalAudio?) {
        switch config.provider {
        case .local:
            let prepared = try await LocalTranscriptionPipeline.prepareSamples(
                recording.samples,
                trimSilence: localConfig.trimSilence,
                useVADChunking: localConfig.useVADChunking,
                assessment: assessment,
                dependencies: localPipelineDependencies
            )
            let raw = try await LocalTranscriptionPipeline.transcribePrimary(
                prepared: prepared,
                config: localConfig,
                store: modelStore,
                dependencies: localPipelineDependencies
            )
            return (raw, prepared)

        case .openai:
            return (try await transcribeOpenAI(recording, config.openAI), nil)

        case .deepgram:
            if let activeDeepgram {
                return (try await activeDeepgram.finish(), nil)
            }
            return (try await transcribeWithDeepgramStream(recording, config: config.deepgram), nil)
        }
    }

    /// One-shot Deepgram transcription (file input, tests): opens a stream,
    /// feeds the whole recording and closes it. Live dictation streams chunks
    /// from the recorder instead and reuses `finish()`.
    func transcribeWithDeepgramStream(
        _ recording: AudioRecorder.Recording,
        config: DeepgramStream.Config
    ) async throws -> String {
        let stream = makeDeepgramStream(config)
        defer { stream.abort() }
        try stream.connect()

        let samples = recording.samples
        var index = 0
        while index < samples.count {
            let count = min(3200, samples.count - index)
            var chunk = [Int16](repeating: 0, count: count)
            for j in 0..<count {
                let s = max(-1, min(1, samples[index + j]))
                chunk[j] = Int16(s * 32767)
            }
            guard stream.send(chunk.withUnsafeBufferPointer { Data(buffer: $0) }) else {
                throw ResourceLimitError.streamBacklog
            }
            index += count
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return try await stream.finish()
    }
}
