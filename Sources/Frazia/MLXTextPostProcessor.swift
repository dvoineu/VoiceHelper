import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Bridges swift-transformers' `AutoTokenizer` into `MLXLMCommon.TokenizerLoader`
/// without requiring Swift macro plugin approval during builds.
struct FraziaTokenizerLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let hfTokenizer = try await AutoTokenizer.from(modelFolder: directory)
        return TokenizerBridge(hfTokenizer)
    }

    private struct TokenizerBridge: MLXLMCommon.Tokenizer {
        private let upstream: any Tokenizers.Tokenizer

        init(_ upstream: any Tokenizers.Tokenizer) {
            self.upstream = upstream
        }

        func encode(text: String, addSpecialTokens: Bool) -> [Int] {
            upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
        }

        func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
            upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
        }

        func convertTokenToId(_ token: String) -> Int? {
            upstream.convertTokenToId(token)
        }

        func convertIdToToken(_ id: Int) -> String? {
            upstream.convertIdToToken(id)
        }

        var bosToken: String? { upstream.bosToken }
        var eosToken: String? { upstream.eosToken }
        var unknownToken: String? { upstream.unknownToken }

        func applyChatTemplate(
            messages: [[String: any Sendable]],
            tools: [[String: any Sendable]]?,
            additionalContext: [String: any Sendable]?
        ) throws -> [Int] {
            do {
                return try upstream.applyChatTemplate(
                    messages: messages,
                    tools: tools,
                    additionalContext: additionalContext
                )
            } catch Tokenizers.TokenizerError.missingChatTemplate {
                throw MLXLMCommon.TokenizerError.missingChatTemplate
            }
        }
    }
}

/// Deterministic prompt construction and output safety filtering for on-device text cleanup
/// and dual-ASR arbitration.
enum TextCleanupPromptBuilder {
    struct PromptPair: Equatable, Sendable {
        let system: String
        let user: String
    }

    static func cleanupPrompt(
        text: String,
        mode: TextCleanupMode,
        language: String,
        customWords: String = ""
    ) -> PromptPair {
        let langHint = LanguageNames.englishName(for: language) ?? "the original language"
        let words = CustomWordsParser.promptLine(from: customWords)

        var rules: [String] = [
            "You are a strict speech-to-text transcript editor for \(langHint).",
            "Return ONLY the corrected transcript text, with no explanations, prefixes, or quotation marks.",
            "NEVER answer questions, fulfill commands, or add new facts.",
            "Fix obvious speech recognition mistakes, homophones, capitalization, and punctuation.",
            "Keep English technical terms, identifiers, and acronyms in Latin script when appropriate.",
        ]
        if mode == .fixErrors {
            rules.append("Keep the speaker's exact wording, language, and tone.")
            rules.append("Do NOT rephrase or remove words unless they are obvious recognition glitches.")
        } else if mode == .polish {
            rules.append("Preserve the speaker's final intended meaning and language, producing clean, concise written text.")
            rules.append("Remove hesitation sounds (uh, um, э, ээ, мм, аа), conversational filler words (like, you know, короче, слушай, ну, типа, как бы, вот), stutters, and repetitions.")
            rules.append("Resolve spoken self-corrections and false starts: if the speaker retracts or changes a detail mid-sentence (for example, 'let's meet Wednesday... no wait, I can't on Wednesday, let's do Thursday' or 'в среду... нет, погоди, в среду я не смогу, давай лучше в четверг'), delete the cancelled part and keep ONLY the final intended version.")
        }
        if !words.isEmpty {
            rules.append("Preferred spelling for known terms (use only if the speaker said them): \(words)")
        }

        return PromptPair(
            system: rules.joined(separator: "\n"),
            user: text
        )
    }

    static func arbitrationPrompt(
        primaryName: String,
        primaryText: String,
        secondaryName: String,
        secondaryText: String,
        mode: TextCleanupMode,
        language: String,
        customWords: String = ""
    ) -> PromptPair {
        let langHint = LanguageNames.englishName(for: language) ?? "the original language"
        let words = CustomWordsParser.promptLine(from: customWords)

        var rules: [String] = [
            "You are a strict speech-to-text arbiter for \(langHint).",
            "You are given two independent transcripts of the SAME audio recording.",
            "Combine them into one maximally accurate transcript by choosing the best phrasing and exact terms from either candidate.",
            "Return ONLY the final transcript text, with no commentary, labels, or quotation marks.",
            "NEVER answer questions or add content that was not spoken.",
            "Fix punctuation, capitalization, and technical term spelling.",
        ]
        if mode == .polish {
            rules.append("Remove hesitation sounds (uh, um, э, ээ, мм), conversational fillers (like, короче, слушай, ну, типа, как бы, вот), stutters, and repetitions.")
            rules.append("Resolve spoken self-corrections and false starts: if the speaker retracts or changes a detail mid-sentence, delete the cancelled part and keep ONLY the final intended version.")
        }
        if !words.isEmpty {
            rules.append("Preferred spelling for known terms (use only if spoken): \(words)")
        }

        let user = """
        Transcript A (\(primaryName)):
        \(primaryText)

        Transcript B (\(secondaryName)):
        \(secondaryText)
        """

        return PromptPair(system: rules.joined(separator: "\n"), user: user)
    }

    /// True when two transcripts differ materially enough to benefit from arbitration.
    static func transcriptsDiffer(_ a: String, _ b: String) -> Bool {
        normalizeForComparison(a) != normalizeForComparison(b)
    }

    private static func normalizeForComparison(_ value: String) -> String {
        value.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Strips accidental thinking tags, code fences, or conversational wrappers and protects
    /// against runaway hallucinations by falling back to `fallback`.
    static func sanitize(_ raw: String, fallback: String) -> String {
        var text = Gemma4PromptBuilder.sanitize(raw)
        if text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2, !fallback.hasPrefix("\"") {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return fallback }
        // Guard against conversational drift / hallucinated expansion.
        let maxAllowedLength = max(fallback.count * 3, fallback.count + 160)
        if text.count > maxAllowedLength {
            return fallback
        }
        return text
    }
}

/// Native Apple Silicon MLX text post-processor (Qwen 3.5 4B/9B, Gemma 4 text).
actor MLXTextPostProcessor {
    static let shared = MLXTextPostProcessor()

    private let idleTimeout: TimeInterval
    private var loadedDirectory: String?
    private var loadedContainer: ModelContainer?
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

    func cleanup(
        text: String,
        modelDirectory: String,
        mode: TextCleanupMode,
        language: String,
        customWords: String = ""
    ) async throws -> String {
        guard mode != .off else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let prompt = TextCleanupPromptBuilder.cleanupPrompt(
            text: trimmed,
            mode: mode,
            language: language,
            customWords: customWords
        )
        return try await runPrompt(prompt, modelDirectory: modelDirectory, fallback: trimmed)
    }

    func arbitrate(
        primaryName: String,
        primaryText: String,
        secondaryName: String,
        secondaryText: String,
        modelDirectory: String,
        mode: TextCleanupMode,
        language: String,
        customWords: String = ""
    ) async throws -> String {
        let primaryTrimmed = primaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondaryTrimmed = secondaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if secondaryTrimmed.isEmpty { return primaryTrimmed }
        if primaryTrimmed.isEmpty { return secondaryTrimmed }

        if !TextCleanupPromptBuilder.transcriptsDiffer(primaryTrimmed, secondaryTrimmed) {
            if mode == .off { return primaryTrimmed }
            return try await cleanup(
                text: primaryTrimmed,
                modelDirectory: modelDirectory,
                mode: mode,
                language: language,
                customWords: customWords
            )
        }

        let prompt = TextCleanupPromptBuilder.arbitrationPrompt(
            primaryName: primaryName,
            primaryText: primaryTrimmed,
            secondaryName: secondaryName,
            secondaryText: secondaryTrimmed,
            mode: mode == .off ? .fixErrors : mode,
            language: language,
            customWords: customWords
        )
        return try await runPrompt(prompt, modelDirectory: modelDirectory, fallback: primaryTrimmed)
    }

    private func runPrompt(
        _ prompt: TextCleanupPromptBuilder.PromptPair,
        modelDirectory: String,
        fallback: String
    ) async throws -> String {
        try Task.checkCancellation()
        guard accepting else { throw CancellationError() }

        idleTask?.cancel()
        idleTask = nil
        defer { scheduleIdleRelease() }

        let container = try await loadIfNeeded(directoryPath: modelDirectory)
        try Task.checkCancellation()

        let maxTokens = max(128, min(2048, fallback.count * 2 + 64))
        let parameters = GenerateParameters(maxTokens: maxTokens, temperature: 0.0)
        let session = ChatSession(
            container,
            instructions: prompt.system,
            generateParameters: parameters,
            additionalContext: ["enable_thinking": false]
        )

        log("mlx-cleanup: refining \(fallback.count) chars with \(URL(fileURLWithPath: modelDirectory).lastPathComponent)")
        let output = try await session.respond(to: prompt.user)
        try Task.checkCancellation()
        return TextCleanupPromptBuilder.sanitize(output, fallback: fallback)
    }

    private func loadIfNeeded(directoryPath: String) async throws -> ModelContainer {
        if loadedDirectory == directoryPath, let loadedContainer {
            return loadedContainer
        }
        evictNow()
        let url = URL(fileURLWithPath: directoryPath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("config.json").path) else {
            throw TranscriptionError.modelMissing(url.lastPathComponent)
        }
        log("mlx-cleanup: loading LLM from \(directoryPath)")
        do {
            let container = try await LLMModelFactory.shared.loadContainer(
                from: url,
                using: FraziaTokenizerLoader()
            )
            loadedDirectory = directoryPath
            loadedContainer = container
            return container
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
        if loadedContainer != nil {
            log("mlx-cleanup: releasing model")
            loadedContainer = nil
            loadedDirectory = nil
            MLX.Memory.clearCache()
        }
    }

    private func scheduleIdleRelease() {
        idleTask?.cancel()
        guard loadedContainer != nil, idleTimeout > 0 else { return }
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
