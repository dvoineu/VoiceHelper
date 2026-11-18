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
}
