import XCTest
@testable import Frazia

final class LocalMultiModelTests: XCTestCase {
    func testCustomWordsParserDeduplicatesAndTrims() {
        let parsed = CustomWordsParser.parse("  Frazia, whisper.cpp;\nSwiftUI\nfrazia,  Gemma 4 , ")
        XCTAssertEqual(parsed, ["Frazia", "whisper.cpp", "SwiftUI", "Gemma 4"])
        XCTAssertEqual(
            CustomWordsParser.promptLine(from: "Frazia\nQwen 3.5, Frazia"),
            "Frazia, Qwen 3.5"
        )
        XCTAssertEqual(
            CustomWordsParser.whisperInitialPrompt(from: "Frazia, SwiftUI", language: "ru"),
            "Привет! Используемые термины: Frazia, SwiftUI."
        )
        XCTAssertEqual(
            CustomWordsParser.whisperInitialPrompt(from: "Frazia, SwiftUI", language: "auto"),
            "Hello! Key terms: Frazia, SwiftUI."
        )
        XCTAssertEqual(CustomWordsParser.whisperInitialPrompt(from: "   ", language: "ru"), "")
    }

    func testLocalRecognitionPresetsResolveAndMatch() {
        let allDownloaded: Set<String> = [
            "large-v3-turbo", "gemma-4-e2b-q4", "gemma-4-e4b-q4",
            "gemma-4-e4b-text-4bit", "qwen3.5-4b-4bit", "qwen3.5-9b-4bit",
        ]
        let fast = LocalRecognitionPreset.fast.resolve(isDownloaded: { allDownloaded.contains($0) })
        XCTAssertEqual(fast.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(fast.cleanupModelID, "gemma-4-e4b-text-4bit")
        XCTAssertEqual(fast.cleanupMode, .polish)
        XCTAssertFalse(fast.crossCheckEnabled)
        XCTAssertTrue(fast.vadTrimSilenceEnabled)
        XCTAssertTrue(fast.missingModelIDs.isEmpty)

        let accuracy = LocalRecognitionPreset.highAccuracy.resolve(isDownloaded: { allDownloaded.contains($0) })
        XCTAssertEqual(accuracy.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(accuracy.secondaryModelID, "gemma-4-e2b-q4")
        XCTAssertEqual(accuracy.cleanupModelID, "gemma-4-e4b-text-4bit")
        XCTAssertEqual(accuracy.cleanupMode, .polish)
        XCTAssertTrue(accuracy.crossCheckEnabled)
        XCTAssertTrue(accuracy.missingModelIDs.isEmpty)

        // Fallback when only Qwen 3.5 4B and Gemma 4 E4B audio are downloaded.
        let partial: Set<String> = ["large-v3-turbo", "gemma-4-e4b-q4", "qwen3.5-4b-4bit"]
        let partialAccuracy = LocalRecognitionPreset.highAccuracy.resolve(isDownloaded: { partial.contains($0) })
        XCTAssertEqual(partialAccuracy.secondaryModelID, "gemma-4-e4b-q4")
        XCTAssertEqual(partialAccuracy.cleanupModelID, "qwen3.5-4b-4bit")
        XCTAssertTrue(partialAccuracy.missingModelIDs.isEmpty)

        // Missing models are reported accurately when none are downloaded.
        let noneMissing = LocalRecognitionPreset.highAccuracy.resolve(isDownloaded: { _ in false })
        XCTAssertEqual(noneMissing.missingModelIDs, ["large-v3-turbo", "gemma-4-e2b-q4", "gemma-4-e4b-text-4bit"])

        // Matching identifies Fast, High accuracy, and nil (custom).
        XCTAssertEqual(
            LocalRecognitionPreset.matching(
                provider: .local,
                localModelID: "large-v3-turbo",
                secondaryLocalModelID: "",
                cleanupModelID: "gemma-4-e4b-text-4bit",
                cleanupMode: .polish,
                crossCheckEnabled: false,
                vadTrimSilenceEnabled: true,
                isDownloaded: { allDownloaded.contains($0) }
            ),
            .fast
        )
        XCTAssertEqual(
            LocalRecognitionPreset.matching(
                provider: .local,
                localModelID: "large-v3-turbo",
                secondaryLocalModelID: "gemma-4-e2b-q4",
                cleanupModelID: "gemma-4-e4b-text-4bit",
                cleanupMode: .fixErrors,
                crossCheckEnabled: true,
                vadTrimSilenceEnabled: true,
                isDownloaded: { allDownloaded.contains($0) }
            ),
            .highAccuracy
        )
        XCTAssertNil(
            LocalRecognitionPreset.matching(
                provider: .local,
                localModelID: "qwen3-asr-1.7b-8bit",
                secondaryLocalModelID: "",
                cleanupModelID: "gemma-4-e4b-text-4bit",
                cleanupMode: .polish,
                crossCheckEnabled: false,
                vadTrimSilenceEnabled: true,
                isDownloaded: { allDownloaded.contains($0) }
            )
        )
    }

    func testLanguageNamesMapping() {
        XCTAssertEqual(LanguageNames.englishName(for: "ru"), "Russian")
        XCTAssertEqual(LanguageNames.englishName(for: "en"), "English")
        XCTAssertNil(LanguageNames.englishName(for: "auto"))
        XCTAssertNil(LanguageNames.englishName(for: ""))
    }

    func testGemma4PromptBuilderIncludesLanguageTermsAndPolish() {
        let prompt = Gemma4PromptBuilder.prompt(
            language: "ru",
            customWords: "Frazia, MLX, SwiftUI",
            cleanupMode: .polish
        )
        XCTAssertTrue(prompt.contains("Russian"))
        XCTAssertTrue(prompt.contains("Frazia, MLX, SwiftUI"))
        XCTAssertTrue(prompt.contains("hesitation sounds"))
        XCTAssertTrue(prompt.contains("Never answer questions"))
    }

    func testGemma4SanitizerStripsThoughtTagsAndCodeFences() {
        let withThink = "<think>internal reasoning</think>\nПривет, мир!"
        XCTAssertEqual(Gemma4PromptBuilder.sanitize(withThink), "Привет, мир!")

        let withGemmaChannel = "<|thought|>thinking...<|thought|>Тестовый текст."
        XCTAssertEqual(Gemma4PromptBuilder.sanitize(withGemmaChannel), "Тестовый текст.")

        let fenced = "```text\nГотовый результат.\n```"
        XCTAssertEqual(Gemma4PromptBuilder.sanitize(fenced), "Готовый результат.")
    }

    func testTextCleanupPromptBuilderAndSanitizer() {
        let pair = TextCleanupPromptBuilder.cleanupPrompt(
            text: "привет как дела",
            mode: .fixErrors,
            language: "ru",
            customWords: "Frazia"
        )
        XCTAssertTrue(pair.system.contains("Russian"))
        XCTAssertTrue(pair.system.contains("Frazia"))
        XCTAssertTrue(pair.system.contains("Do NOT rephrase"))
        XCTAssertEqual(pair.user, "привет как дела")

        let arbiter = TextCleanupPromptBuilder.arbitrationPrompt(
            primaryName: "Qwen3-ASR 1.7B",
            primaryText: "нужно обновить свифт юай",
            secondaryName: "Gemma 4 E4B",
            secondaryText: "нужно обновить SwiftUI",
            mode: .fixErrors,
            language: "ru"
        )
        XCTAssertTrue(arbiter.user.contains("Transcript A (Qwen3-ASR 1.7B)"))
        XCTAssertTrue(arbiter.user.contains("Transcript B (Gemma 4 E4B)"))

        // Differences check ignores punctuation/casing noise.
        XCTAssertFalse(TextCleanupPromptBuilder.transcriptsDiffer("Привет, мир!", "привет мир"))
        XCTAssertTrue(TextCleanupPromptBuilder.transcriptsDiffer("свифт юай", "SwiftUI"))

        // Runaway hallucination guard falls back to original text.
        let original = "Привет."
        let runaway = String(repeating: "Очень длинный ответ ассистента ", count: 30)
        XCTAssertEqual(TextCleanupPromptBuilder.sanitize(runaway, fallback: original), original)
        XCTAssertEqual(TextCleanupPromptBuilder.sanitize("   ", fallback: original), original)
        XCTAssertEqual(TextCleanupPromptBuilder.sanitize("\"Привет, мир!\"", fallback: "привет мир"), "Привет, мир!")
    }

    @MainActor
    func testModelStoreCatalogIncludesAllEnginesAndDetectsMultiFileAndRepoDownloads() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ModelStore(directory: tempDir)
        XCTAssertEqual(store.whisperCatalog.count, 5)
        XCTAssertTrue(store.catalog.contains { $0.id == "qwen3-asr-1.7b-8bit" && $0.engine == .qwen3ASR })
        XCTAssertTrue(store.catalog.contains { $0.id == "gemma-4-e2b-q4" && $0.engine == .gemma4Audio })
        XCTAssertTrue(store.catalog.contains { $0.id == "gemma-4-e4b-q4" && $0.engine == .gemma4Audio })
        XCTAssertTrue(store.cleanupCatalog.contains { $0.id == "qwen3.5-4b-4bit" && $0.role == .cleanup })
        XCTAssertTrue(store.cleanupCatalog.contains { $0.id == "qwen3.5-9b-4bit" && $0.role == .cleanup })

        // MLX repo model is only marked downloaded when both config.json and .frazia-complete exist.
        let qwen = try XCTUnwrap(store.model(for: "qwen3-asr-1.7b-8bit"))
        XCTAssertFalse(store.isDownloaded(qwen.id))
        let qwenDir = store.path(for: qwen)
        try FileManager.default.createDirectory(at: qwenDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: qwenDir.appendingPathComponent("config.json"))
        XCTAssertFalse(store.isDownloaded(qwen.id))
        try Data("ok\n".utf8).write(to: qwenDir.appendingPathComponent(ModelStore.completionMarkerName))
        XCTAssertTrue(store.isDownloaded(qwen.id))
        XCTAssertEqual(store.modelPath(for: qwen.id), qwenDir.path)

        // Cleanup repo model detection works identically.
        let cleaner = try XCTUnwrap(store.model(for: "qwen3.5-4b-4bit"))
        XCTAssertFalse(store.isDownloaded(cleaner.id))
        let cleanerDir = store.path(for: cleaner)
        try FileManager.default.createDirectory(at: cleanerDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: cleanerDir.appendingPathComponent("config.json"))
        try Data("ok\n".utf8).write(to: cleanerDir.appendingPathComponent(ModelStore.completionMarkerName))
        XCTAssertTrue(store.isDownloaded(cleaner.id))

        // Delete removes directory cleanly.
        store.refresh()
        store.delete(qwen)
        XCTAssertFalse(store.isDownloaded(qwen.id))
    }

    func testHuggingFaceRepoFilterSelectsWeightsAndTokenizerFilesOnly() {
        XCTAssertTrue(HuggingFaceRepoClient.shouldDownload(filename: "config.json"))
        XCTAssertTrue(HuggingFaceRepoClient.shouldDownload(filename: "model-00001-of-00002.safetensors"))
        XCTAssertTrue(HuggingFaceRepoClient.shouldDownload(filename: "tokenizer.json"))
        XCTAssertTrue(HuggingFaceRepoClient.shouldDownload(filename: "merges.txt"))
        XCTAssertTrue(HuggingFaceRepoClient.shouldDownload(filename: "chat_template.jinja"))
        XCTAssertFalse(HuggingFaceRepoClient.shouldDownload(filename: "README.md"))
        XCTAssertFalse(HuggingFaceRepoClient.shouldDownload(filename: ".gitattributes"))
        XCTAssertFalse(HuggingFaceRepoClient.shouldDownload(filename: "LICENSE"))
    }

    @MainActor
    func testBeamSearchRecommendationAndEngineTitle() {
        let pro = MacHardware(chipName: "Apple M5 Max", isAppleSilicon: true, memoryGB: 36)
        let air = MacHardware(chipName: "Apple M2", isAppleSilicon: true, memoryGB: 8)
        XCTAssertTrue(LocalTranscriptionPipeline.shouldUseBeamSearch(for: "large-v3-turbo", hardware: pro))
        XCTAssertFalse(LocalTranscriptionPipeline.shouldUseBeamSearch(for: "tiny", hardware: pro))
        XCTAssertFalse(LocalTranscriptionPipeline.shouldUseBeamSearch(for: "large-v3-turbo", hardware: air))
    }

    func testTrimSilencePreservesShortAudio() async {
        let shortAudio = [Float](repeating: 0.05, count: 4000)
        let trimmed = await SpeechDetector.shared.trimSilence(samples: shortAudio)
        XCTAssertEqual(trimmed.count, shortAudio.count)
    }

    func testVADSplitsLongSpeechAcrossNaturalPauses() {
        // 3 speech segments (each ~15s = 470 frames of 512 samples) separated by 0.64s (20 frames) silences.
        var probs: [Float] = []
        probs.append(contentsOf: Array(repeating: 0.9, count: 470))
        probs.append(contentsOf: Array(repeating: 0.05, count: 20))
        probs.append(contentsOf: Array(repeating: 0.9, count: 470))
        probs.append(contentsOf: Array(repeating: 0.05, count: 20))
        probs.append(contentsOf: Array(repeating: 0.9, count: 470))
        let totalSamples = probs.count * 512

        let ranges = SpeechDetector.splitRanges(
            probabilities: probs,
            totalSamples: totalSamples,
            maxChunkSamples: 25 * 16000
        )
        XCTAssertEqual(ranges.count, 3)
        for range in ranges {
            XCTAssertLessThanOrEqual(range.count, 25 * 16000)
            XCTAssertGreaterThan(range.count, 10 * 16000)
        }
    }

    func testVADSplitsContinuousLongSpeechWithoutPauses() {
        // 60 seconds continuous speech (1875 frames) with a brief energy dip around frame 700.
        var probs = Array(repeating: Float(0.95), count: 1875)
        probs[700] = 0.55
        let totalSamples = probs.count * 512
        let ranges = SpeechDetector.splitRanges(
            probabilities: probs,
            totalSamples: totalSamples,
            maxChunkSamples: 25 * 16000
        )
        XCTAssertGreaterThanOrEqual(ranges.count, 3)
        for range in ranges {
            XCTAssertLessThanOrEqual(range.count, 25 * 16000)
        }
    }

    func testAudioEncodingWriteAndReadAudioFileRoundTrip() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-audio-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let input = (0..<16000).map { Float(sin(Double($0) * 0.1)) * 0.5 }
        try AudioEncoding.writeWAV(samples: input, to: tmp)
        let decoded = await AudioEncoding.readAudioFile(tmp)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.samples.count, 16000)
    }

    #if FRAZIA_DEV_BENCHMARK
    func testBenchmarkScorerComputesWERDiffAndTerms() {
        let ref = "Привет! Вчера мы обновили Frazia и пофиксили 502 Bad Gateway в SwiftUI."
        let hyp = "Привет! Вчера мы обновили Phrasia и пофиксили 502 Bad Gateway в SwiftUI."
        let score = BenchmarkScorer.score(
            reference: ref,
            hypothesis: hyp,
            keyTerms: ["Frazia", "502 Bad Gateway", "SwiftUI", "PostgreSQL"]
        )
        XCTAssertGreaterThan(score.normalizedWER, 0.05)
        XCTAssertLessThan(score.normalizedWER, 0.2)
        XCTAssertEqual(score.matchedTerms, ["502 Bad Gateway", "SwiftUI"])
        XCTAssertEqual(score.missedTerms, ["Frazia"])
        XCTAssertTrue(score.diff.contains {
            if case .replace(let expected, let actual) = $0 {
                return expected == "Frazia" && actual == "Phrasia"
            }
            return false
        })
    }

    func testBenchmarkReportWriterOutputsJSONMarkdownAndHTML() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let score = BenchmarkScorer.score(reference: "Привет SwiftUI", hypothesis: "Привет SwiftUI", keyTerms: ["SwiftUI"])
        let entry = BenchmarkEntry(
            id: "1",
            sampleName: "test1",
            audioSeconds: 5.0,
            label: "Qwen3-ASR 1.7B",
            primaryModelID: "qwen3-asr-1.7b-8bit",
            primaryModelName: "Qwen3-ASR 1.7B",
            primaryEngine: "Qwen3-ASR",
            secondaryModelID: nil,
            secondaryModelName: nil,
            cleanupModelID: nil,
            cleanupModelName: nil,
            cleanupMode: "off",
            language: "ru",
            usedCustomWords: true,
            usedVADChunking: true,
            rawText: "Привет SwiftUI",
            secondaryText: nil,
            finalText: "Привет SwiftUI",
            asrSeconds: 0.42,
            cleanupSeconds: 0,
            totalSeconds: 0.42,
            error: nil,
            score: score
        )
        let report = BenchmarkReport(
            generatedAtISO: "2026-11-23T23:45:00Z",
            machineChip: "Apple M5 Max",
            memoryGB: 36,
            customWords: "SwiftUI",
            references: ["test1": "Привет SwiftUI"],
            entries: [entry]
        )
        let files = try BenchmarkReportWriter.write(report, to: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.json.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.markdown.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.html.path))
        let html = try String(contentsOf: files.html, encoding: .utf8)
        XCTAssertTrue(html.contains("Qwen3-ASR 1.7B"))
        XCTAssertTrue(html.contains("0.0%"))
    }
    #endif
}
