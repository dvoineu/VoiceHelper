import Combine
import CryptoKit
import XCTest
@testable import Frazia

final class LocalMultiModelTests: XCTestCase {
    @MainActor
    func testRecordingAndNextSessionUseTheirOwnSettings() async {
        var calls: [String] = []
        var inserts: [String] = []
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            insertText: { _, method, restore, _, _ in
                inserts.append("\(method.rawValue) \(restore)")
                return .inserted
            }, sessionStore: temporaryStore(),
            localPipelineDependencies: .init(trimSilence: { Array($0.prefix(8000)) },
                transcribeModel: { audio, model, language, words, mode, _, chunk, _ in
                    calls.append("\(model) \(language) \(words) \(mode.rawValue) \(chunk) \(audio.samples.count)")
                    return "example"
                }), assessSpeech: { _ in .init(decision: .speech, peak: 0.1) })
        defer { state.shutdown() }
        state.languageCode = "en"
        state.customWords = "alpha"
        state.startDictation()
        await state.waitForStartup()
        state.languageCode = "ru"
        state.localModelID = "small"
        state.customWords = "beta"
        state.vadTrimSilenceEnabled = false
        state.textCleanupMode = .fixErrors
        state.cleanupModelID = ""
        state.insertMethod = .type
        state.restoreClipboard = false
        state.finishDictation()
        await state.waitForCompletion()
        await runDictation(state)
        XCTAssertEqual(calls, ["base en alpha off true 8000", "small ru beta fixErrors false 16000"])
        XCTAssertEqual(inserts, ["paste true", "type false"])
    }

    @MainActor
    func testModelWaitKeepsOriginalRefinementAndDictionary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(directory: root)
        let secondary = "qwen3-asr-1.7b-8bit", cleaner = "qwen3.5-4b-4bit"
        try installFakeRepoModel(secondary, in: store)
        try installFakeRepoModel(cleaner, in: store)
        store.refresh()
        var calls: [String] = []
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            insertText: { _, _, _, _, verify in
                XCTAssertFalse(verify, "Consent revoked while waiting")
                return .attemptedUnverified
            }, sessionStore: temporaryStore(), modelStore: store,
            localPipelineDependencies: .init(transcribeModel: { _, model, language, words, _, _, _, _ in
                calls.append("\(model) \(language) \(words)")
                return "example"
            }, evictSpeechModels: {}, arbitrate: { _, primary, _, _, _, mode, language, words in
                calls.append("\(mode.rawValue) \(language) \(words)")
                return primary
            }), assessSpeech: { _ in .init(decision: .speech, peak: 0.1) })
        defer { state.shutdown() }
        state.languageCode = "en"
        state.customWords = "alpha"
        state.textCleanupMode = .polish
        state.cleanupModelID = cleaner
        state.secondaryLocalModelID = secondary
        state.crossCheckEnabled = true
        state.verifyInsertedText = true
        state.simulatedDownloadingModel = ("base", 0.2)
        await runDictation(state)
        XCTAssertTrue(calls.isEmpty)
        state.verifyInsertedText = false
        state.verifyInsertedText = true
        state.customWords = "beta"
        state.textCleanupMode = .off
        state.cleanupModelID = ""
        state.crossCheckEnabled = false
        state.secondaryLocalModelID = ""
        state.localModelID = "small"
        state.handleModelDownloadEnded(modelID: "base", completed: true)
        await state.waitForCompletion()
        XCTAssertEqual(calls, ["base en alpha", "\(secondary) en alpha", "polish en alpha"])
    }

    @MainActor
    func testRetryUsesSavedIdentityAndSettingsAtClickWithoutInsertion() async throws {
        let store = temporaryStore()
        var calls: [String] = []
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            insertText: { _, _, _, _, _ in XCTFail("Manual retry inserted"); return .inserted },
            sessionStore: store, localPipelineDependencies: .init(transcribeModel: { _, model, language, words, _, _, _, _ in
                calls.append("\(model) \(language) \(words)")
                return calls.count == 1 ? "" : "retry"
            }), assessSpeech: { _ in .init(decision: .speech, peak: 0.1) })
        defer { state.shutdown() }
        state.languageCode = "en"
        state.customWords = "alpha"
        await runDictation(state)
        await store.flush()
        await state.dictations.refresh()
        let row = try XCTUnwrap(state.dictations.records.first)
        state.languageCode = "ru"
        state.localModelID = "small"
        state.customWords = "beta"
        state.retryDictation(row)
        state.customWords = "gamma"
        await state.waitForCompletion()
        XCTAssertEqual(calls, ["base en alpha", "base en beta"])
        XCTAssertEqual(state.dictations.latest?.bestText, "retry")
    }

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
        let mac8GB = MacHardware(chipName: "Apple M1", isAppleSilicon: true, memoryGB: 8)
        let mac16GB = MacHardware(chipName: "Apple M3", isAppleSilicon: true, memoryGB: 16)
        let mac36GB = MacHardware(chipName: "Apple M5 Max", isAppleSilicon: true, memoryGB: 36)
        let intelMac = MacHardware(chipName: "Intel Core i7", isAppleSilicon: false, memoryGB: 16)

        // Hardware-based recommendations.
        XCTAssertEqual(LocalRecognitionPreset.recommended(for: mac8GB), .balanced)
        XCTAssertEqual(LocalRecognitionPreset.recommended(for: mac16GB), .balanced)
        XCTAssertEqual(LocalRecognitionPreset.recommended(for: mac36GB), .highAccuracy)
        XCTAssertEqual(LocalRecognitionPreset.recommended(for: intelMac), .ultraFast)

        let allDownloaded: Set<String> = [
            "base", "small", "large-v3-turbo", "gemma-4-e2b-q4",
            "gemma-4-e4b-text-4bit", "qwen3.5-4b-4bit",
        ]

        // 8 GB Apple Silicon: 3 modes supported, Maximum accuracy requires 16 GB+ RAM.
        let fast8 = LocalRecognitionPreset.ultraFast.resolve(hardware: mac8GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertTrue(fast8.isSupported)
        XCTAssertEqual(fast8.primaryModelID, "small")
        XCTAssertEqual(fast8.cleanupMode, .off)

        let balanced8 = LocalRecognitionPreset.balanced.resolve(hardware: mac8GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertTrue(balanced8.isSupported)
        XCTAssertEqual(balanced8.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(balanced8.cleanupMode, .off)

        let high8 = LocalRecognitionPreset.highAccuracy.resolve(hardware: mac8GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertTrue(high8.isSupported)
        XCTAssertEqual(high8.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(high8.cleanupModelID, "qwen3.5-4b-4bit")
        XCTAssertEqual(high8.cleanupMode, .polish)

        let max8 = LocalRecognitionPreset.maximumAccuracy.resolve(hardware: mac8GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertFalse(max8.isSupported)
        XCTAssertNotNil(max8.unsupportedReason)

        // 16 GB+ Apple Silicon: all 4 modes supported.
        let fast16 = LocalRecognitionPreset.ultraFast.resolve(hardware: mac16GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertEqual(fast16.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(fast16.cleanupMode, .off)

        let balanced16 = LocalRecognitionPreset.balanced.resolve(hardware: mac16GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertEqual(balanced16.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(balanced16.cleanupModelID, "qwen3.5-4b-4bit")
        XCTAssertFalse(balanced16.crossCheckEnabled)

        let high36 = LocalRecognitionPreset.highAccuracy.resolve(hardware: mac36GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertEqual(high36.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(high36.cleanupModelID, "gemma-4-e4b-text-4bit")
        XCTAssertFalse(high36.crossCheckEnabled)

        let max36 = LocalRecognitionPreset.maximumAccuracy.resolve(hardware: mac36GB, isDownloaded: { allDownloaded.contains($0) })
        XCTAssertTrue(max36.isSupported)
        XCTAssertEqual(max36.primaryModelID, "large-v3-turbo")
        XCTAssertEqual(max36.secondaryModelID, "gemma-4-e2b-q4")
        XCTAssertEqual(max36.cleanupModelID, "gemma-4-e4b-text-4bit")
        XCTAssertTrue(max36.crossCheckEnabled)

        // Partial download: only missing models are listed.
        let partial: Set<String> = ["large-v3-turbo", "gemma-4-e4b-text-4bit"]
        let partialMax = LocalRecognitionPreset.maximumAccuracy.resolve(hardware: mac36GB, isDownloaded: { partial.contains($0) })
        XCTAssertEqual(partialMax.requiredModelIDs, ["large-v3-turbo", "gemma-4-e2b-q4", "gemma-4-e4b-text-4bit"])
        XCTAssertEqual(partialMax.missingModelIDs, ["gemma-4-e2b-q4"])

        // Intel Mac: MLX modes are cleanly marked unsupported.
        XCTAssertFalse(LocalRecognitionPreset.highAccuracy.resolve(hardware: intelMac, isDownloaded: { _ in false }).isSupported)
        XCTAssertFalse(LocalRecognitionPreset.maximumAccuracy.resolve(hardware: intelMac, isDownloaded: { _ in false }).isSupported)

        // Matching identifies each active preset and nil (custom).
        XCTAssertEqual(
            LocalRecognitionPreset.matching(
                provider: .local,
                localModelID: "large-v3-turbo",
                secondaryLocalModelID: "",
                cleanupModelID: "",
                cleanupMode: .off,
                crossCheckEnabled: false,
                vadTrimSilenceEnabled: true,
                hardware: mac36GB,
                isDownloaded: { allDownloaded.contains($0) }
            ),
            .ultraFast
        )
        XCTAssertEqual(
            LocalRecognitionPreset.matching(
                provider: .local,
                localModelID: "large-v3-turbo",
                secondaryLocalModelID: "",
                cleanupModelID: "qwen3.5-4b-4bit",
                cleanupMode: .polish,
                crossCheckEnabled: false,
                vadTrimSilenceEnabled: true,
                hardware: mac16GB,
                isDownloaded: { allDownloaded.contains($0) }
            ),
            .balanced
        )
        XCTAssertEqual(
            LocalRecognitionPreset.matching(
                provider: .local,
                localModelID: "large-v3-turbo",
                secondaryLocalModelID: "",
                cleanupModelID: "gemma-4-e4b-text-4bit",
                cleanupMode: .polish,
                crossCheckEnabled: false,
                vadTrimSilenceEnabled: true,
                hardware: mac36GB,
                isDownloaded: { allDownloaded.contains($0) }
            ),
            .highAccuracy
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
                hardware: mac36GB,
                isDownloaded: { allDownloaded.contains($0) }
            ),
            .maximumAccuracy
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
                hardware: mac36GB,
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

    @MainActor
    func testModelStoreUnusedModelsCalculationAndDeletion() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-unused-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ModelStore(directory: tempDir)
        let qwen = try XCTUnwrap(store.model(for: "qwen3-asr-1.7b-8bit"))
        let cleaner = try XCTUnwrap(store.model(for: "qwen3.5-4b-4bit"))
        let gemmaText = try XCTUnwrap(store.model(for: "gemma-4-e4b-text-4bit"))

        for model in [qwen, cleaner, gemmaText] {
            let dir = store.path(for: model)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
            try Data("ok\n".utf8).write(to: dir.appendingPathComponent(ModelStore.completionMarkerName))
        }
        store.refresh()

        let keep: Set<String> = ["gemma-4-e4b-text-4bit"]
        let unusedIDs = Set(store.unusedDownloadedModels(keeping: keep).map(\.id))
        XCTAssertEqual(unusedIDs, ["qwen3-asr-1.7b-8bit", "qwen3.5-4b-4bit"])
        XCTAssertEqual(store.unusedDownloadedBytes(keeping: keep), qwen.expectedBytes + cleaner.expectedBytes)

        let removed = store.deleteUnusedModels(keeping: keep)
        XCTAssertEqual(removed, 2)
        XCTAssertTrue(store.isDownloaded("gemma-4-e4b-text-4bit"))
        XCTAssertFalse(store.isDownloaded("qwen3-asr-1.7b-8bit"))
        XCTAssertFalse(store.isDownloaded("qwen3.5-4b-4bit"))
        XCTAssertTrue(store.unusedDownloadedModels(keeping: keep).isEmpty)
    }

    @MainActor
    func testModelStoreReflectsExternalDeletionImmediatelyAndPreservesActiveDownloadOnRefresh() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-live-disk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingDownloadProtocol.self]
        let store = ModelStore(directory: tempDir, configuration: config)
        let qwen = try XCTUnwrap(store.model(for: "qwen3-asr-1.7b-8bit"))
        let gemmaText = try XCTUnwrap(store.model(for: "gemma-4-e4b-text-4bit"))
        let tiny = try XCTUnwrap(store.model(for: "tiny"))

        for model in [qwen, gemmaText] {
            let dir = store.path(for: model)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
            try Data("ok\n".utf8).write(to: dir.appendingPathComponent(ModelStore.completionMarkerName))
        }
        store.refresh()
        XCTAssertEqual(store.totalDownloadedBytes, qwen.expectedBytes + gemmaText.expectedBytes)
        XCTAssertEqual(store.unusedDownloadedBytes(keeping: [qwen.id]), gemmaText.expectedBytes)

        // External deletion (e.g. Finder) must immediately reflect in storage totals even before refresh().
        try FileManager.default.removeItem(at: store.path(for: gemmaText))
        XCTAssertEqual(store.totalDownloadedBytes, qwen.expectedBytes)
        XCTAssertEqual(store.unusedDownloadedBytes(keeping: [qwen.id]), 0)
        XCTAssertTrue(store.unusedDownloadedModels(keeping: [qwen.id]).isEmpty)

        // Starting a standalone download exposes standaloneDownloadRow and survives refresh().
        store.download(tiny)
        defer { store.cancelDownload(tiny) }
        XCTAssertTrue(store.isDownloading)
        XCTAssertEqual(store.standaloneDownloadRow?.model.id, tiny.id)
        if let idx = store.rows.firstIndex(where: { $0.id == tiny.id }) {
            store.rows[idx].progress = 0.42
        }

        store.refresh()
        XCTAssertTrue(store.isDownloading)
        XCTAssertEqual(store.standaloneDownloadRow?.model.id, tiny.id)
        XCTAssertEqual(store.standaloneDownloadRow?.progress ?? 0, 0.42, accuracy: 0.001)
        XCTAssertEqual(store.cleanupRows.first(where: { $0.id == gemmaText.id })?.isDownloaded, false)

        store.cancelDownload(tiny)
        XCTAssertFalse(store.isDownloading)
        XCTAssertNil(store.standaloneDownloadRow)
    }

    @MainActor
    func testHUDMissingModelDownloadUsesActivePresetAndFallsBackToStandaloneBanner() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-hud-download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingDownloadProtocol.self]
        let store = ModelStore(directory: tempDir, configuration: config)
        let mac36GB = MacHardware(chipName: "Apple M5 Max", isAppleSilicon: true, memoryGB: 36)

        // When active settings match a preset (Ultra-fast), HUD download runs as a visible preset batch.
        let state = AppState(systemIntegration: false)
        state.provider = .local
        state.localModelID = "large-v3-turbo"
        state.textCleanupMode = .off
        state.crossCheckEnabled = false
        state.vadTrimSilenceEnabled = true

        state.downloadMissingModelFromHUD("large-v3-turbo", store: store, hardware: mac36GB)
        XCTAssertEqual(state.settingsTab, .recognition)
        XCTAssertTrue(store.isDownloading)
        XCTAssertEqual(store.presetDownload?.preset, .ultraFast)
        XCTAssertEqual(store.presetDownload?.modelIDs, ["large-v3-turbo"])
        XCTAssertNil(store.standaloneDownloadRow)

        store.cancelPresetDownload()
        XCTAssertFalse(store.isDownloading)
        XCTAssertNil(store.presetDownload)

        // When active settings are a custom/legacy model (not a preset), HUD download is exposed via standaloneDownloadRow.
        state.localModelID = "base"
        state.downloadMissingModelFromHUD("base", store: store, hardware: mac36GB)
        let baseModel = try XCTUnwrap(store.model(for: "base"))
        defer { store.cancelDownload(baseModel) }
        XCTAssertTrue(store.isDownloading)
        XCTAssertNil(store.presetDownload)
        XCTAssertEqual(store.standaloneDownloadRow?.model.id, "base")

        store.cancelDownload(baseModel)
        XCTAssertFalse(store.isDownloading)
        XCTAssertNil(store.standaloneDownloadRow)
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

    @MainActor
    func testGemma4ChunkingRunsSinglePassForShortAudioAndSplitsLongAudioSafely() async throws {
        // 1. Short audio (10s <= 25s): single call, no VAD chunking overhead.
        let shortSamples = [Float](repeating: 0.1, count: 10 * 16000)
        var vadCalls = 0
        var receivedCounts: [Int] = []
        let shortOut = try await LocalTranscriptionPipeline.transcribeInChunks(
            samples: shortSamples,
            maxChunkSeconds: LocalTranscriptionPipeline.vadChunkSeconds,
            useVADChunking: true,
            hardMaxChunkSamples: LocalTranscriptionPipeline.gemmaHardMaxChunkSamples,
            splitWithVAD: { _, _ in
                vadCalls += 1
                return []
            },
            transcribeChunk: { chunk in
                receivedCounts.append(chunk.count)
                return "Короткая фраза."
            }
        )
        XCTAssertEqual(shortOut, "Короткая фраза.")
        XCTAssertEqual(vadCalls, 0)
        XCTAssertEqual(receivedCounts, [shortSamples.count])

        // 2. Long audio (200s = 3m20s): VAD splits into pause-aligned chunks, blank chunks are skipped.
        let longSamples = [Float](repeating: 0.1, count: 200 * 16000)
        var longCounts: [Int] = []
        var callIndex = 0
        let vadChunks = [
            [Float](repeating: 0.1, count: 20 * 16000),
            [Float](repeating: 0.1, count: 24 * 16000),
            [Float](repeating: 0.1, count: 18 * 16000),
        ]
        let longOut = try await LocalTranscriptionPipeline.transcribeInChunks(
            samples: longSamples,
            maxChunkSeconds: LocalTranscriptionPipeline.vadChunkSeconds,
            useVADChunking: true,
            hardMaxChunkSamples: LocalTranscriptionPipeline.gemmaHardMaxChunkSamples,
            splitWithVAD: { _, _ in vadChunks },
            transcribeChunk: { chunk in
                longCounts.append(chunk.count)
                callIndex += 1
                if callIndex == 2 { return "[BLANK_AUDIO]" }
                return "Фрагмент \(callIndex)."
            }
        )
        XCTAssertEqual(longOut, "Фрагмент 1. Фрагмент 3.")
        XCTAssertEqual(longCounts, vadChunks.map(\.count))

        // 3. Hard ceiling enforcement: even when VAD returns an unsplit 200s buffer or VAD chunking is off,
        //    every chunk sent to Gemma 4 stays <= gemmaHardMaxChunkSamples (28s).
        for useVAD in [false, true] {
            var clampedCounts: [Int] = []
            let joined = try await LocalTranscriptionPipeline.transcribeInChunks(
                samples: longSamples,
                maxChunkSeconds: LocalTranscriptionPipeline.vadChunkSeconds,
                useVADChunking: useVAD,
                hardMaxChunkSamples: LocalTranscriptionPipeline.gemmaHardMaxChunkSamples,
                splitWithVAD: { input, _ in [input] },
                transcribeChunk: { chunk in
                    clampedCounts.append(chunk.count)
                    return "ok"
                }
            )
            XCTAssertEqual(clampedCounts.count, 8) // ceil(200 / 28) == 8
            XCTAssertTrue(clampedCounts.allSatisfy { $0 <= LocalTranscriptionPipeline.gemmaHardMaxChunkSamples })
            XCTAssertEqual(clampedCounts.reduce(0, +), longSamples.count)
            XCTAssertEqual(joined.split(separator: " ").count, 8)
        }

        // 4. Token budget for max Gemma 4 chunk (28s = ~700 audio tokens) leaves >1000 tokens headroom inside -c 4096.
        let maxChunkTokens = LlamaAudioEngine.recommendedMaxTokens(forSampleCount: LocalTranscriptionPipeline.gemmaHardMaxChunkSamples)
        XCTAssertEqual(LlamaAudioEngine.recommendedMaxTokens(forSampleCount: 2 * 16000), 266)
        XCTAssertEqual(maxChunkTokens, 2048)
        XCTAssertLessThan(700 + 200 + maxChunkTokens, 4096)
    }

    @MainActor
    func testGemma4ChunkingHonorsCancellationBetweenChunks() async {
        let longSamples = [Float](repeating: 0.1, count: 90 * 16000)
        var calls = 0
        let task = Task { @MainActor in
            try await LocalTranscriptionPipeline.transcribeInChunks(
                samples: longSamples,
                maxChunkSeconds: LocalTranscriptionPipeline.vadChunkSeconds,
                useVADChunking: false,
                hardMaxChunkSamples: LocalTranscriptionPipeline.gemmaHardMaxChunkSamples,
                transcribeChunk: { _ in
                    calls += 1
                    try await Task.sleep(nanoseconds: 50_000_000)
                    return "part \(calls)"
                }
            )
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            XCTAssertLessThanOrEqual(calls, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    private func installFakeRepoModel(_ id: String, in store: ModelStore) throws {
        let model = try XCTUnwrap(store.model(for: id))
        let dir = store.path(for: model)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        try Data("ok\n".utf8).write(to: dir.appendingPathComponent(ModelStore.completionMarkerName))
    }

    @MainActor
    private func installFakeSingleFileModel(_ id: String, in store: ModelStore) throws {
        let model = try XCTUnwrap(store.model(for: id))
        let file = store.path(for: model)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The real readiness check validates the catalog size before the
        // injected recognizer runs. Use a sparse file without model contents.
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(model.expectedBytes))
        XCTAssertTrue(store.isDownloaded(id))
    }

    @MainActor
    func testAppStateLocalPipelineEvictsSpeechModelsBeforeCleanupOn8GBMacAndSkipsOn16GB() async throws {
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-evict-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let modelStore = ModelStore(directory: modelRoot)
        try installFakeSingleFileModel("large-v3-turbo", in: modelStore)
        try installFakeRepoModel("qwen3.5-4b-4bit", in: modelStore)
        modelStore.refresh()

        let profiles: [(hardware: MacHardware, expectEvict: Bool, expectBeam: Bool)] = [
            (MacHardware(chipName: "Apple M1", isAppleSilicon: true, memoryGB: 8), true, false),
            (MacHardware(chipName: "Apple M2 Pro", isAppleSilicon: true, memoryGB: 16), false, true),
        ]

        for profile in profiles {
            var events: [String] = []
            var observedBeam: Bool?
            var inserted: String?
            let deps = LocalTranscriptionPipeline.Dependencies(
                hardware: profile.hardware,
                trimSilence: { samples in
                    events.append("trim")
                    return Array(samples.prefix(8000))
                },
                transcribeModel: { _, modelID, _, _, cleanupMode, useBeam, useVADChunking, _ in
                    events.append("asr:\(modelID)")
                    XCTAssertEqual(cleanupMode, .off, "Primary ASR stays faithful when a cleanup LLM will run")
                    XCTAssertTrue(useVADChunking)
                    observedBeam = useBeam
                    return "raw hello world"
                },
                evictSpeechModels: {
                    events.append("evict")
                },
                cleanup: { text, _, mode, _, _ in
                    events.append("cleanup")
                    XCTAssertEqual(text, "raw hello world")
                    XCTAssertEqual(mode, .polish)
                    return "Hello, world."
                }
            )

            let state = AppState(
                recorder: PipelineFixtureRecorder(),
                requestMicrophone: { true },
                systemIntegration: false,
                insertText: { text, _, _, _, _ in inserted = text; return .inserted },
                modelStore: modelStore,
                localPipelineDependencies: deps,
                assessSpeech: { _ in .init(decision: .speech, peak: 0.2) }
            )
            state.provider = .local
            state.localModelID = "large-v3-turbo"
            state.vadTrimSilenceEnabled = true
            state.textCleanupMode = .polish
            state.cleanupModelID = "qwen3.5-4b-4bit"
            state.crossCheckEnabled = false

            state.startDictation()
            await state.waitForStartup()
            state.finishDictation()
            await state.waitForCompletion()
            state.shutdown()

            XCTAssertEqual(inserted, "Hello, world.")
            XCTAssertEqual(observedBeam, profile.expectBeam)
            let expectedEvents = profile.expectEvict
                ? ["trim", "asr:large-v3-turbo", "evict", "cleanup"]
                : ["trim", "asr:large-v3-turbo", "cleanup"]
            XCTAssertEqual(events, expectedEvents)
        }
    }

    @MainActor
    func testAppStateCrossCheckTrimsSilenceOnceAndPropagatesVADChunkingFlag() async throws {
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-crosscheck-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let modelStore = ModelStore(directory: modelRoot)
        try installFakeSingleFileModel("large-v3-turbo", in: modelStore)
        try installFakeRepoModel("qwen3-asr-1.7b-8bit", in: modelStore)
        try installFakeRepoModel("qwen3.5-4b-4bit", in: modelStore)
        modelStore.refresh()

        for vadEnabled in [true, false] {
            var trimCount = 0
            var events: [String] = []
            var recordedChunkFlags: [String: Bool] = [:]
            var recordedSampleCounts: [String: Int] = [:]
            var inserted: String?
            let deps = LocalTranscriptionPipeline.Dependencies(
                hardware: MacHardware(chipName: "Apple M1", isAppleSilicon: true, memoryGB: 8),
                trimSilence: { samples in
                    trimCount += 1
                    events.append("trim")
                    return Array(samples.prefix(6400))
                },
                transcribeModel: { audio, modelID, _, _, _, _, useVADChunking, _ in
                    events.append("asr:\(modelID)")
                    recordedChunkFlags[modelID] = useVADChunking
                    recordedSampleCounts[modelID] = audio.samples.count
                    return modelID == "large-v3-turbo" ? "primary text" : "secondary text"
                },
                evictSpeechModels: {
                    events.append("evict")
                },
                arbitrate: { _, primary, _, secondary, _, _, _, _ in
                    events.append("arbitrate")
                    XCTAssertEqual(primary, "primary text")
                    XCTAssertEqual(secondary, "secondary text")
                    return "Arbitrated text."
                }
            )

            let state = AppState(
                recorder: PipelineFixtureRecorder(),
                requestMicrophone: { true },
                systemIntegration: false,
                insertText: { text, _, _, _, _ in inserted = text; return .inserted },
                modelStore: modelStore,
                localPipelineDependencies: deps,
                assessSpeech: { _ in .init(decision: .speech, peak: 0.2) }
            )
            state.provider = .local
            state.localModelID = "large-v3-turbo"
            state.vadTrimSilenceEnabled = vadEnabled
            state.textCleanupMode = .polish
            state.cleanupModelID = "qwen3.5-4b-4bit"
            state.crossCheckEnabled = true
            state.secondaryLocalModelID = "qwen3-asr-1.7b-8bit"

            state.startDictation()
            await state.waitForStartup()
            state.finishDictation()
            await state.waitForCompletion()
            state.shutdown()

            XCTAssertEqual(inserted, "Arbitrated text.")
            XCTAssertEqual(trimCount, vadEnabled ? 1 : 0, "trimSilence must run at most once even with cross-check")
            XCTAssertEqual(recordedChunkFlags["large-v3-turbo"], vadEnabled)
            XCTAssertEqual(recordedChunkFlags["qwen3-asr-1.7b-8bit"], vadEnabled)
            let expectedCount = vadEnabled ? 6400 : 16000
            XCTAssertEqual(recordedSampleCounts["large-v3-turbo"], expectedCount)
            XCTAssertEqual(recordedSampleCounts["qwen3-asr-1.7b-8bit"], expectedCount)
            let expectedEvents = vadEnabled
                ? ["trim", "asr:large-v3-turbo", "asr:qwen3-asr-1.7b-8bit", "evict", "arbitrate"]
                : ["asr:large-v3-turbo", "asr:qwen3-asr-1.7b-8bit", "evict", "arbitrate"]
            XCTAssertEqual(events, expectedEvents)
        }
    }

    @MainActor
    func testAppStateLocalCleanupFailurePreservesRawTranscriptInDictations() async throws {
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-cleanup-fail-models-\(UUID().uuidString)", isDirectory: true)
        let sessionRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-cleanup-fail-sessions-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: modelRoot)
            try? FileManager.default.removeItem(at: sessionRoot)
        }

        let modelStore = ModelStore(directory: modelRoot)
        try installFakeSingleFileModel("large-v3-turbo", in: modelStore)
        try installFakeRepoModel("qwen3.5-4b-4bit", in: modelStore)
        modelStore.refresh()

        let sessionStore = SessionStore(directory: sessionRoot, retention: .oneDay, keyProvider: FixtureSessionKey())
        let deps = LocalTranscriptionPipeline.Dependencies(
            hardware: MacHardware(chipName: "Apple M1", isAppleSilicon: true, memoryGB: 8),
            trimSilence: { $0 },
            transcribeModel: { _, _, _, _, _, _, _, _ in "preserved raw local transcript" },
            evictSpeechModels: {},
            cleanup: { _, _, _, _, _ in throw URLError(.timedOut) }
        )

        let state = AppState(
            recorder: PipelineFixtureRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            insertText: { _, _, _, _, _ in
                XCTFail("Cleanup failed; text must not be inserted")
                return .attemptedUnverified
            },
            sessionStore: sessionStore,
            modelStore: modelStore,
            localPipelineDependencies: deps,
            assessSpeech: { _ in .init(decision: .speech, peak: 0.2) }
        )
        state.provider = .local
        state.localModelID = "large-v3-turbo"
        state.textCleanupMode = .polish
        state.cleanupModelID = "qwen3.5-4b-4bit"

        state.startDictation()
        await state.waitForStartup()
        state.finishDictation()
        await state.waitForCompletion()
        state.shutdown()

        let rows = try await SessionStore(directory: sessionRoot, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.rawText, "preserved raw local transcript")
        XCTAssertGreaterThan(rows.first?.audioBytes ?? 0, 0)
    }

    @MainActor
    func testLocalTranscriptionPipelineRunUsesUnifiedStagesAndEvictsOn8GB() async throws {
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-pipeline-run-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let modelStore = ModelStore(directory: modelRoot)
        try installFakeSingleFileModel("large-v3-turbo", in: modelStore)
        try installFakeRepoModel("qwen3-asr-1.7b-8bit", in: modelStore)
        try installFakeRepoModel("qwen3.5-4b-4bit", in: modelStore)
        modelStore.refresh()

        var events: [String] = []
        let deps = LocalTranscriptionPipeline.Dependencies(
            hardware: MacHardware(chipName: "Apple M1", isAppleSilicon: true, memoryGB: 8),
            trimSilence: { samples in
                events.append("trim")
                return samples
            },
            transcribeModel: { _, modelID, _, _, _, _, _, _ in
                events.append("asr:\(modelID)")
                return modelID == "large-v3-turbo" ? "first draft" : "second draft"
            },
            evictSpeechModels: {
                events.append("evict")
            },
            arbitrate: { _, first, _, second, _, _, _, _ in
                events.append("arbitrate")
                return "\(first) + \(second)"
            }
        )

        let result = try await LocalTranscriptionPipeline.run(
            samples: [Float](repeating: 0.1, count: 16000),
            config: LocalPipelineConfig(
                modelID: "large-v3-turbo",
                language: "en",
                customWords: "",
                trimSilence: true,
                useVADChunking: true,
                cleanupMode: .polish,
                cleanupModelID: "qwen3.5-4b-4bit",
                secondaryModelID: "qwen3-asr-1.7b-8bit",
                useWhisperBeamSearch: false
            ),
            store: modelStore,
            dependencies: deps
        )

        XCTAssertEqual(result.rawText, "first draft")
        XCTAssertEqual(result.secondaryText, "second draft")
        XCTAssertEqual(result.finalText, "first draft + second draft")
        XCTAssertEqual(events, ["trim", "asr:large-v3-turbo", "asr:qwen3-asr-1.7b-8bit", "evict", "arbitrate"])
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

    @MainActor
    func testAllCatalogModelsPinImmutableHuggingFaceRevisions() {
        let store = ModelStore(directory: FileManager.default.temporaryDirectory)
        XCTAssertFalse(store.allModels.isEmpty)

        func extractResolveRevision(from url: URL) -> String? {
            let parts = url.pathComponents
            guard let resolveIndex = parts.firstIndex(of: "resolve"),
                  resolveIndex + 1 < parts.count else { return nil }
            return parts[resolveIndex + 1]
        }

        for model in store.allModels {
            XCTAssertFalse(model.url.absoluteString.contains("/resolve/main/"), "Unpinned main URL on \(model.id)")
            switch model.spec {
            case .singleFile(let url, _, _, let sha256):
                let rev = extractResolveRevision(from: url)
                XCTAssertNotNil(rev, "Missing /resolve/<sha>/ on \(model.id)")
                XCTAssertTrue(rev.map(HuggingFaceRepoClient.isCommitSHA) ?? false, "Non-SHA revision \(rev ?? "") on \(model.id)")
                XCTAssertEqual(sha256.count, 64, "Missing SHA-256 on \(model.id)")

            case .multiFile(_, let files):
                XCTAssertFalse(files.isEmpty)
                for file in files {
                    XCTAssertFalse(file.url.absoluteString.contains("/resolve/main/"), "Unpinned main URL on \(model.id)/\(file.fileName)")
                    let rev = extractResolveRevision(from: file.url)
                    XCTAssertNotNil(rev, "Missing /resolve/<sha>/ on \(model.id)/\(file.fileName)")
                    XCTAssertTrue(rev.map(HuggingFaceRepoClient.isCommitSHA) ?? false, "Non-SHA revision \(rev ?? "") on \(model.id)/\(file.fileName)")
                    XCTAssertEqual(file.sha256.count, 64)
                }

            case .huggingFaceRepo(_, _, let revision, _):
                XCTAssertTrue(HuggingFaceRepoClient.isCommitSHA(revision), "Non-SHA revision \(revision) on \(model.id)")
                XCTAssertTrue(model.url.absoluteString.contains("/tree/\(revision)"), "Tree URL missing revision on \(model.id)")
            }
        }
    }

    func testHuggingFaceRepoClientUsesPinnedRevisionAndVerifiesLFSAndNonLFSFiles() async throws {
        let revision = "89e96d92ba34aca20b3e29fb10cc284097d1219f"
        let configBytes = Data("{\"model_type\":\"qwen3_asr\"}".utf8)
        let weightsBytes = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        let expectedConfigGitBlob = Self.gitBlobSHA1(configBytes)
        let expectedWeightsSHA256 = Self.sha256Hex(weightsBytes)

        var requestedAPIURLs: [String] = []
        let apiPayload = """
        {
          "siblings": [
            { "rfilename": "README.md", "size": 12, "blobId": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" },
            { "rfilename": "config.json", "size": \(configBytes.count), "blobId": "\(expectedConfigGitBlob)" },
            {
              "rfilename": "model.safetensors",
              "size": 134,
              "blobId": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              "lfs": { "sha256": "\(expectedWeightsSHA256)", "size": \(weightsBytes.count) }
            }
          ]
        }
        """

        StubHuggingFaceProtocol.handler = { request in
            let urlString = request.url?.absoluteString ?? ""
            requestedAPIURLs.append(urlString)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(apiPayload.utf8))
        }
        defer { StubHuggingFaceProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHuggingFaceProtocol.self]

        let files = try await HuggingFaceRepoClient.listRequiredFiles(
            repoID: "mlx-community/Qwen3-ASR-0.6B-8bit",
            revision: revision,
            configuration: config
        )

        XCTAssertEqual(
            requestedAPIURLs,
            ["https://huggingface.co/api/models/mlx-community/Qwen3-ASR-0.6B-8bit/revision/\(revision)?blobs=true"]
        )
        XCTAssertEqual(files.count, 2)
        let cfg = try XCTUnwrap(files.first(where: { $0.relativePath == "config.json" }))
        XCTAssertEqual(cfg.url.absoluteString, "https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-8bit/resolve/\(revision)/config.json")
        XCTAssertEqual(cfg.size, Int64(configBytes.count))
        XCTAssertNil(cfg.sha256)
        XCTAssertEqual(cfg.gitBlobSHA1, expectedConfigGitBlob)

        let weights = try XCTUnwrap(files.first(where: { $0.relativePath == "model.safetensors" }))
        XCTAssertEqual(weights.url.absoluteString, "https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-8bit/resolve/\(revision)/model.safetensors")
        XCTAssertEqual(weights.size, Int64(weightsBytes.count))
        XCTAssertEqual(weights.sha256, expectedWeightsSHA256)
        XCTAssertNil(weights.gitBlobSHA1, "LFS files must verify payload SHA-256, not pointer git blob SHA-1")
    }

    @MainActor
    func testHuggingFaceRepoDownloadWritesRevisionMarkerRejectsTamperedNonLFSAndKeepsLegacyCompat() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-hf-pin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHuggingFaceProtocol.self]
        let store = ModelStore(directory: tempDir, configuration: config)
        let model = try XCTUnwrap(store.model(for: "qwen3-asr-0.6b-8bit"))
        guard case .huggingFaceRepo(_, let repoID, let revision, _) = model.spec else {
            return XCTFail("Expected huggingFaceRepo spec")
        }

        let validConfig = Data("{\"model_type\":\"qwen3_asr\",\"ok\":true}".utf8)
        let tamperedConfig = Data("{\"model_type\":\"qwen3_asr\",\"ok\":evil}".utf8) // exact same byte length!
        XCTAssertEqual(validConfig.count, tamperedConfig.count)
        let weightsBytes = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60])
        let validConfigBlob = Self.gitBlobSHA1(validConfig)
        let weightsSHA256 = Self.sha256Hex(weightsBytes)

        let apiJSON = """
        {
          "siblings": [
            { "rfilename": "config.json", "size": \(validConfig.count), "blobId": "\(validConfigBlob)" },
            { "rfilename": "model.safetensors", "size": 120, "blobId": "cccccccccccccccccccccccccccccccccccccccc",
              "lfs": { "sha256": "\(weightsSHA256)", "size": \(weightsBytes.count) } }
          ]
        }
        """

        // 1. Tampered non-LFS file (same byte size, wrong git blob SHA-1) must fail verification.
        StubHuggingFaceProtocol.handler = { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.absoluteString.contains("/api/models/") { return (response, Data(apiJSON.utf8)) }
            if url.lastPathComponent == "config.json" { return (response, tamperedConfig) }
            if url.lastPathComponent == "model.safetensors" { return (response, weightsBytes) }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { StubHuggingFaceProtocol.handler = nil }

        var tamperedResult: Bool?
        let tamperedDone = expectation(description: "tampered download finishes")
        let tamperedSub = store.downloadEvents.sink { event in
            guard event.modelID == model.id else { return }
            tamperedResult = event.completed
            tamperedDone.fulfill()
        }
        store.download(model)
        await fulfillment(of: [tamperedDone], timeout: 5)
        tamperedSub.cancel()
        XCTAssertEqual(tamperedResult, false)
        XCTAssertFalse(store.isDownloaded(model.id))
        XCTAssertNotNil(store.rows.first(where: { $0.id == model.id })?.error)

        // 2. Valid LFS + non-LFS download succeeds and writes `revision=<sha>\n` to `.frazia-complete`.
        StubHuggingFaceProtocol.handler = { request in
            let url = request.url!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.absoluteString.contains("/api/models/") { return (response, Data(apiJSON.utf8)) }
            if url.lastPathComponent == "config.json" { return (response, validConfig) }
            if url.lastPathComponent == "model.safetensors" { return (response, weightsBytes) }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        var validResult: Bool?
        let validDone = expectation(description: "valid download finishes")
        let validSub = store.downloadEvents.sink { event in
            guard event.modelID == model.id else { return }
            validResult = event.completed
            validDone.fulfill()
        }
        store.download(model)
        await fulfillment(of: [validDone], timeout: 5)
        validSub.cancel()
        XCTAssertEqual(validResult, true)
        XCTAssertTrue(store.isDownloaded(model.id))
        XCTAssertEqual(store.installedRevision(for: model.id), revision)
        let markerPath = store.path(for: model).appendingPathComponent(ModelStore.completionMarkerName)
        let markerText = try String(contentsOf: markerPath, encoding: .utf8)
        XCTAssertEqual(markerText, "revision=\(revision)\n")
        _ = repoID

        // 3. Legacy `"ok\n"` marker stays recognized as downloaded while reporting nil installedRevision.
        let legacyModel = try XCTUnwrap(store.model(for: "qwen3.5-4b-4bit"))
        let legacyDir = store.path(for: legacyModel)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: legacyDir.appendingPathComponent("config.json"))
        try Data("ok\n".utf8).write(to: legacyDir.appendingPathComponent(ModelStore.completionMarkerName))
        XCTAssertTrue(store.isDownloaded(legacyModel.id))
        XCTAssertNil(store.installedRevision(for: legacyModel.id))
    }

    @MainActor
    func testModelStoreDownloadEventsSupportIndependentSubscribersAndCleanUnsubscribe() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-events-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingDownloadProtocol.self]
        let store = ModelStore(directory: tempDir, configuration: config)
        let tiny = try XCTUnwrap(store.model(for: "tiny"))

        var eventsA: [ModelStore.DownloadEvent] = []
        var eventsB: [ModelStore.DownloadEvent] = []
        let subA = store.downloadEvents.sink { eventsA.append($0) }
        var subB: AnyCancellable? = store.downloadEvents.sink { eventsB.append($0) }

        // First download + instant cancel: both A and B receive exactly one cancellation event.
        store.download(tiny)
        XCTAssertTrue(store.isDownloading)
        store.cancelDownload(tiny)
        XCTAssertFalse(store.isDownloading)
        try await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertEqual(eventsA.count, 1)
        XCTAssertEqual(eventsB.count, 1)
        XCTAssertEqual(eventsA.first, ModelStore.DownloadEvent(modelID: "tiny", completed: false, errorMessage: nil))

        // Unsubscribe B, trigger a second cycle: only A receives the new event (no leaked listener).
        subB?.cancel()
        subB = nil
        store.download(tiny)
        store.cancelDownload(tiny)
        try await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertEqual(eventsA.count, 2)
        XCTAssertEqual(eventsB.count, 1)
        subA.cancel()
    }

    func testVerifiedFileDownloaderAtomicInstallAndStagingCleanupOnError() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-vfd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = Data("payload-alpha".utf8)
        let fileB = Data("payload-beta-123".utf8)
        let urlA = URL(string: "https://example.invalid/a.bin")!
        let urlB = URL(string: "https://example.invalid/b.bin")!

        StubHuggingFaceProtocol.handler = { request in
            let url = request.url!
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url == urlA { return (ok, fileA) }
            if url == urlB { return (ok, fileB) }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { StubHuggingFaceProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHuggingFaceProtocol.self]

        // 1. Multi-file success installs atomically into destination directory.
        let multiDest = tempDir.appendingPathComponent("multi-model", isDirectory: true)
        let multiSpec = ModelDownloadSpec.multiFile(directoryName: "multi-model", files: [
            PinnedModelFile(fileName: "a.bin", url: urlA, expectedBytes: Int64(fileA.count), sha256: Self.sha256Hex(fileA)),
            PinnedModelFile(fileName: "b.bin", url: urlB, expectedBytes: Int64(fileB.count), sha256: Self.sha256Hex(fileB)),
        ])
        try await VerifiedFileDownloader.downloadModel(
            spec: multiSpec,
            destination: multiDest,
            parentDirectory: tempDir,
            configuration: config,
            availableBytes: { nil },
            onProgress: { _ in }
        )
        XCTAssertEqual(try Data(contentsOf: multiDest.appendingPathComponent("a.bin")), fileA)
        XCTAssertEqual(try Data(contentsOf: multiDest.appendingPathComponent("b.bin")), fileB)

        // 2. Failing second file leaves existing destination intact and does not leave a partial destination.
        let failDest = tempDir.appendingPathComponent("fail-model", isDirectory: true)
        let failSpec = ModelDownloadSpec.multiFile(directoryName: "fail-model", files: [
            PinnedModelFile(fileName: "a.bin", url: urlA, expectedBytes: Int64(fileA.count), sha256: Self.sha256Hex(fileA)),
            PinnedModelFile(fileName: "b.bin", url: urlB, expectedBytes: Int64(fileB.count), sha256: String(repeating: "0", count: 64)),
        ])
        do {
            try await VerifiedFileDownloader.downloadModel(
                spec: failSpec,
                destination: failDest,
                parentDirectory: tempDir,
                configuration: config,
                availableBytes: { nil },
                onProgress: { _ in }
            )
            XCTFail("Expected SHA-256 verification error")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: failDest.path))
        }

        // 3. Pre-cancelled task aborts immediately via ActiveTransferHandle before network transfer completes.
        let hangConfig = URLSessionConfiguration.ephemeral
        hangConfig.protocolClasses = [HangingDownloadProtocol.self]
        let cancelTask = Task {
            try await VerifiedFileDownloader.downloadVerifiedFile(
                from: urlA,
                expectedBytes: Int64(fileA.count),
                sha256: Self.sha256Hex(fileA),
                configuration: hangConfig,
                onBytesWritten: { _ in }
            )
        }
        cancelTask.cancel()
        do {
            _ = try await cancelTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func gitBlobSHA1(_ data: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(data.count)\0".utf8))
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class PipelineFixtureRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws { onChunk?(SessionStore.pcm([Float](repeating: 0.1, count: 16000))) }
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0.1, count: 16000), duration: 1) }
    func cancel() {}
}

private final class HangingDownloadProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

private final class StubHuggingFaceProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
