import AppKit
import XCTest
@testable import Frazia

final class RecognitionReadinessTests: XCTestCase {
    private let hardware = MacHardware(chipName: "Apple M4", isAppleSilicon: true, memoryGB: 24)

    @MainActor
    private func items(_ state: AppState, installed: @escaping (String) -> Bool = { _ in true }) -> [CommandPaletteItem] {
        let updates = UpdateController(state: state, eligibility: .disabledDiagnostic, startSparkle: false)
        return CommandPaletteEngine.buildItems(state: state, updates: updates, hardware: hardware, isDownloaded: installed)
    }

    @MainActor
    func testMissingCloudKeyBlocksEveryStartBeforeMicrophoneTargetOrHistory() async throws {
        let recorder = EpicRecorder()
        let state = AppState(recorder: recorder, requestMicrophone: { XCTFail("Permission request"); return false },
                             systemIntegration: false, captureInsertionTarget: { XCTFail("Editor lookup"); return .manual(.unknownTarget) },
                             sessionStore: temporaryStore())
        defer { state.shutdown() }
        let delegate = AppDelegate(state: state, setupEnvironment: .clean)
        state.deepgramKey = " \n"
        for provider in [STTProvider.deepgram, .openai] {
            state.provider = provider
            let commands = items(state)
            let option = try XCTUnwrap(commands.first { $0.command == .selectProvider(provider) })
            XCTAssertFalse(option.isEnabled)
            XCTAssertTrue(option.subtitle.contains("Settings"))
            XCTAssertEqual(commands.first { $0.command == .toggleDictation }?.isEnabled, false)
            XCTAssertEqual(delegate.setupProblem?.section, .recognition)
            XCTAssertFalse(state.onboardingEngineReady(isDownloaded: { _ in true }))
            let menu = NSMenu()
            delegate.menuWillOpen(menu)
            XCTAssertEqual(menu.items.first { $0.title == "Start Dictation" }?.isEnabled, false)
            state.handleTogglePressed()
            state.handlePTTPressed()
            state.toggleDictation()
            await state.waitForStartup()
            XCTAssertEqual(state.phase, .idle)
            XCTAssertTrue(state.hudIsError)
            XCTAssertEqual(state.provider, provider)
            XCTAssertTrue(state.dictations.records.isEmpty)
            XCTAssertEqual(recorder.startCount, 0)
        }
    }

    @MainActor
    func testCloudValidationDoesNotRequireNetworkOnEveryStartOrUseOtherProvidersKey() async {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
                             recognize: { _, config in XCTAssertEqual(config.provider, .openai); return "example" },
                             insertText: { _, _, _, _, _ in .inserted }, sessionStore: temporaryStore())
        defer { state.shutdown() }
        state.provider = .openai
        state.openAIKey = "fixture"
        func canRecord() -> Bool { state.recognitionReadiness(isDownloaded: { _ in false }).canRecord }
        XCTAssertTrue(canRecord())
        XCTAssertFalse(state.onboardingEngineReady(isDownloaded: { _ in true }))
        state.keyCheck = .ok(model: state.openAIModel, at: Date())
        XCTAssertTrue(state.onboardingEngineReady(isDownloaded: { _ in false }))
        state.openAIKeyError = "fixture failure"
        XCTAssertFalse(canRecord())
        state.openAIKeyError = nil
        state.openAIBaseURL = "invalid"
        XCTAssertFalse(canRecord())
        state.openAIBaseURL = "http://127.0.0.1:8000/v1"
        state.openAIModel = "  "
        XCTAssertFalse(canRecord())
        state.openAIModel = "fixture"
        state.keyCheck = .rejected(code: 401)
        XCTAssertFalse(canRecord())
        state.deepgramKey = "fixture"
        XCTAssertTrue(state.recognitionReadiness(for: .deepgram, isDownloaded: { _ in false }).canRecord)
        state.keyCheck = .offline(host: "fixture")
        XCTAssertTrue(canRecord())
        await runDictation(state)
        XCTAssertEqual(state.dictations.latest?.bestText, "example")
    }

    @MainActor
    func testPaletteRechecksStaleSelectionsAndNeverEnablesAnIncompletePreset() throws {
        let state = AppState(recorder: EpicRecorder(), systemIntegration: false, sessionStore: temporaryStore(),
                             modelStore: ModelStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        defer { state.shutdown() }
        let onlySpeech: (String) -> Bool = { $0 == "large-v3-turbo" }
        let partial = items(state, installed: onlySpeech)
        XCTAssertEqual(partial.first { $0.command == .selectPreset(.ultraFast) }?.isEnabled, true)
        let maximum = try XCTUnwrap(partial.first { $0.command == .selectPreset(.maximumAccuracy) })
        XCTAssertFalse(maximum.isEnabled)
        XCTAssertTrue(maximum.subtitle.contains("Download"))
        state.deepgramKey = "fixture"
        let available = items(state)
        let provider = try XCTUnwrap(available.first { $0.command == .selectProvider(.deepgram) })
        let preset = try XCTUnwrap(available.first { $0.command == .selectPreset(.maximumAccuracy) })
        XCTAssertTrue(provider.isEnabled && preset.isEnabled)
        let delegate = AppDelegate(state: state, setupEnvironment: .clean)
        let controller = delegate.makeCommandPaletteController()
        state.deepgramKey = ""
        controller.execute(provider)
        XCTAssertEqual(state.provider, .local)
        let original = state.localModelID
        controller.execute(preset)
        XCTAssertEqual(state.localModelID, original)
        state.applyLocalPreset(.maximumAccuracy, hardware: hardware, isDownloaded: onlySpeech)
        XCTAssertEqual(state.localModelID, original)
    }

    @MainActor
    func testOnlySelectedSpeechDownloadCanQueueAndAdditionalModelsRemainRequired() async {
        let models = ModelStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let recorder = EpicRecorder()
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
                             recognize: { _, _ in "pending" }, insertText: { _, _, _, _, _ in .inserted },
                             sessionStore: temporaryStore(), modelStore: models)
        defer { state.shutdown() }
        let none: (String) -> Bool = { _ in false }
        let delegate = AppDelegate(state: state, setupEnvironment: .init(microphoneDenied: { false },
            accessibilityTrusted: { true }, isLocalModelDownloaded: none))
        state.localModelID = "small"
        state.simulatedDownloadingModel = ("base", 0.4)
        XCTAssertFalse(state.onboardingEngineReady(isDownloaded: none))
        XCTAssertEqual(delegate.setupProblem?.section, .recognition)
        state.startDictation()
        await state.waitForStartup()
        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertTrue(state.dictations.records.isEmpty)
        state.simulatedDownloadingModel = ("small", 0.4)
        XCTAssertTrue(state.onboardingEngineReady(isDownloaded: none))
        XCTAssertEqual(state.recognitionReadiness(isDownloaded: none), .downloading("small"))
        XCTAssertNil(delegate.setupProblem)
        XCTAssertEqual(items(state, installed: none).first { $0.command == .toggleDictation }?.isEnabled, true)
        state.textCleanupMode = .polish
        XCTAssertEqual(state.recognitionReadiness(isDownloaded: none), .missingModel(state.cleanupModelID))
        state.textCleanupMode = .off
        await runDictation(state)
        XCTAssertEqual(recorder.startCount, 1)
        state.handleModelDownloadEnded(modelID: "small", completed: true)
        await state.waitForCompletion()
        XCTAssertEqual(state.dictations.latest?.bestText, "pending")
    }

    @MainActor
    func testCachedAvailabilityIsRecheckedBeforeRecordingIfFilesDisappear() async throws {
        let models = ModelStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let index = try XCTUnwrap(models.rows.firstIndex { $0.id == "base" })
        models.rows[index].isDownloaded = true
        let recorder = EpicRecorder()
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
                             sessionStore: temporaryStore(), modelStore: models)
        defer { state.shutdown() }
        XCTAssertTrue(state.recognitionReadiness(isDownloaded: models.isInstalledInSnapshot).canRecord)
        state.startDictation()
        await state.waitForStartup()
        XCTAssertFalse(models.isInstalledInSnapshot("base"))
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertTrue(state.dictations.records.isEmpty)
    }

    @MainActor
    func testMissingInputAfterRefreshRecoversAndLackOfAccessibilityAllowsManualCopy() async {
        var snapshot = AudioInputSnapshot()
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, selectedUID: "mic",
                                         inventory: { snapshot })
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
                             recognize: { _, _ in "keep for copy" },
                             insertText: { _, _, _, _, _ in .requiresManualCopy(.permissionDenied) },
                             audioDevices: devices, sessionStore: temporaryStore())
        defer { state.shutdown() }
        let delegate = AppDelegate(state: state, setupEnvironment: .init(microphoneDenied: { false },
            accessibilityTrusted: { false }, isLocalModelDownloaded: { _ in true }))
        XCTAssertEqual(delegate.setupProblem?.section, .microphone)
        XCTAssertEqual(items(state).first { $0.command == .toggleDictation }?.isEnabled, false)
        snapshot = .init(inputs: [.init(id: 1, uid: "mic", name: "Fixture", sampleRate: 48000, channels: 1)], defaultID: 1)
        await devices.refreshAsync()
        XCTAssertEqual(delegate.setupProblem?.section, .general)
        XCTAssertEqual(items(state).first { $0.command == .toggleDictation }?.isEnabled, true)
        state.startDictation()
        await state.waitForStartup()
        state.provider = .deepgram
        XCTAssertEqual(items(state).first { $0.command == .toggleDictation }?.isEnabled, true, "Stop is always available")
        state.finishDictation()
        await state.waitForCompletion()
        XCTAssertEqual(state.dictations.latest?.bestText, "keep for copy")
        XCTAssertEqual(state.dictations.latest?.historyStatus, .notInserted)
    }

    @MainActor
    func testEmptyInventoryMeansUnknownUntilFirstRefresh() async {
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, backgroundInventory: { .init() })
        defer { devices.shutdown() }
        XCTAssertFalse(devices.isInputUnavailable)
        await devices.refreshAsync()
        XCTAssertTrue(devices.isInputUnavailable)
    }
}
