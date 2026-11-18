import Foundation
import MLX
import MLXAudioCore
import MLXAudioSTT

/// Native Apple Silicon MLX speech-to-text engine for Qwen3-ASR models.
/// Loads models directly from ModelStore's local directory, keeps weights warm
/// between nearby dictations, and evicts on idle timeout, memory pressure, or shutdown.
actor MLXAudioASREngine {
    static let shared = MLXAudioASREngine()

    private let idleTimeout: TimeInterval
    private var loadedDirectory: String?
    private var loadedModel: Qwen3ASRModel?
    private var idleTask: Task<Void, Never>?
    private var accepting = true
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    init(idleTimeout: TimeInterval = 300) {
        self.idleTimeout = idleTimeout
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.evict() }
        }
        self.pressureSource = source
        source.resume()
    }

    func transcribe(
        samples: [Float],
        modelDirectory: String,
        language: String,
        customWords: String = ""
    ) async throws -> String {
        try Task.checkCancellation()
        guard accepting else { throw CancellationError() }
        guard !samples.isEmpty else { return "" }

        idleTask?.cancel()
        idleTask = nil
        defer { scheduleIdleRelease() }

        let model = try await loadIfNeeded(directoryPath: modelDirectory)
        try Task.checkCancellation()

        let context = CustomWordsParser.promptLine(from: customWords)
        let languageName = LanguageNames.englishName(for: language)

        log("mlx-asr: transcribing \(samples.count) samples, lang=\(languageName ?? "auto")")
        let audio = MLXArray(samples)
        let output = model.generate(
            audio: audio,
            maxTokens: max(256, min(4096, samples.count / 160)),
            temperature: 0.0,
            context: context,
            language: languageName
        )
        try Task.checkCancellation()
        return output.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadIfNeeded(directoryPath: String) async throws -> Qwen3ASRModel {
        if loadedDirectory == directoryPath, let loadedModel {
            return loadedModel
        }
        evictNow()
        let url = URL(fileURLWithPath: directoryPath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("config.json").path) else {
            throw TranscriptionError.modelMissing(url.lastPathComponent)
        }
        log("mlx-asr: loading model from \(directoryPath)")
        do {
            let model = try await Qwen3ASRModel.fromModelDirectory(url)
            loadedDirectory = directoryPath
            loadedModel = model
            return model
        } catch {
            evictNow()
            throw TranscriptionError.modelLoad(error.localizedDescription)
        }
    }

    func evict() {
        evictNow()
    }

    private func evictNow() {
        idleTask?.cancel()
        idleTask = nil
        if loadedModel != nil {
            log("mlx-asr: releasing model")
            loadedModel = nil
            loadedDirectory = nil
            MLX.Memory.clearCache()
        }
    }

    private func scheduleIdleRelease() {
        idleTask?.cancel()
        guard loadedModel != nil, idleTimeout > 0 else { return }
        let timeout = idleTimeout
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.evict()
        }
    }

    func shutdown() {
        accepting = false
        pressureSource?.cancel()
        pressureSource = nil
        evictNow()
    }

    nonisolated func shutdown(completion: @escaping @Sendable () -> Void) {
        Task {
            await self.shutdown()
            completion()
        }
    }
}
