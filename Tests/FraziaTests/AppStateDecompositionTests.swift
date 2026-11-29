import CoreAudio
import XCTest
@testable import Frazia

final class AppStateDecompositionTests: XCTestCase {
    @MainActor
    func testMicrophoneMonitorAutoStopsAfterDurationAndReleasesInput() async {
        let recorder = MonitorTestRecorder()
        let device = AudioInputDevice(id: 7, uid: "mic-1", name: "Studio Mic", sampleRate: 16000, channels: 1)
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: { .init(inputs: [device], defaultID: 7) }
        )
        defer { devices.shutdown() }

        var states: [MicrophoneMonitorController.State] = []
        let controller = MicrophoneMonitorController(
            recorder: recorder,
            audioDevices: devices,
            requestMicrophone: { true },
            onInterruption: { _ in XCTFail("Unexpected interruption") },
            onStateChange: { states.append($0) }
        )

        controller.startTest(duration: 0.05, canStart: { true })
        XCTAssertTrue(controller.isTesting)

        await controller.waitForWork()

        XCTAssertFalse(controller.isTesting)
        XCTAssertEqual(controller.state.level, 0)
        XCTAssertEqual(controller.state.verdict, .quiet)
        XCTAssertEqual(recorder.starts, 1)
        XCTAssertEqual(recorder.cancels, 1)
        XCTAssertNil(devices.activeInput, "Audio device must be released after auto-stop")
        XCTAssertEqual(
            controller.state.message,
            String(localized: "Microphone test finished. Audio discarded.")
        )
        XCTAssertFalse(states.isEmpty)
    }

    @MainActor
    func testMicrophoneMonitorHandlesAudioInterruptionAndIgnoresStaleCallbacksAfterStop() async {
        let recorder = MonitorTestRecorder()
        let device = AudioInputDevice(id: 9, uid: "mic-2", name: "USB Mic", sampleRate: 48000, channels: 1)
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: { .init(inputs: [device], defaultID: 9) }
        )
        defer { devices.shutdown() }

        var interruptions: [AudioInterruption] = []
        let controller = MicrophoneMonitorController(
            recorder: recorder,
            audioDevices: devices,
            requestMicrophone: { true },
            onInterruption: { reason in
                interruptions.append(reason)
            },
            onStateChange: { _ in }
        )

        controller.startMonitor(canStart: { true })
        while !recorder.running { await Task.yield() }

        let capturedLevel = recorder.onLevel
        let capturedInterruption = recorder.onInterruption
        capturedLevel?(0.45)
        for _ in 0..<10 where controller.state.level == 0 { await Task.yield() }
        XCTAssertEqual(controller.state.level, 0.45, accuracy: 0.001)
        XCTAssertEqual(controller.state.verdict, .good)

        // Simulate device interruption routed through handleInterruption.
        XCTAssertTrue(controller.handleInterruption(.deviceUnavailable))
        XCTAssertFalse(controller.isTesting)
        XCTAssertEqual(controller.state.level, 0)
        XCTAssertEqual(controller.state.message, AudioInterruption.deviceUnavailable.message)
        XCTAssertNil(devices.activeInput)

        // Stale recorder callbacks captured before stop must not mutate state or re-fire interruptions.
        capturedLevel?(0.9)
        capturedInterruption?(.conversionFailed)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(controller.state.level, 0)
        XCTAssertTrue(interruptions.isEmpty)
    }

    @MainActor
    func testMicrophoneMonitorDoesNotStartWhenDisallowedOrPermissionDenied() async {
        let recorder = MonitorTestRecorder()
        let device = AudioInputDevice(id: 3, uid: "mic-3", name: "Built-in Mic", sampleRate: 16000, channels: 1)
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: { .init(inputs: [device], defaultID: 3) }
        )
        defer { devices.shutdown() }

        let controller = MicrophoneMonitorController(
            recorder: recorder,
            audioDevices: devices,
            requestMicrophone: { false },
            onInterruption: { _ in },
            onStateChange: { _ in }
        )

        controller.startTest(duration: 1, canStart: { false })
        XCTAssertFalse(controller.isTesting)
        XCTAssertEqual(recorder.starts, 0)

        controller.startTest(duration: 1, canStart: { true })
        await controller.waitForWork()
        XCTAssertFalse(controller.isTesting)
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertTrue(controller.state.message.contains("Microphone") || !controller.state.message.isEmpty)
    }

    @MainActor
    func testDictationTranscriptionCoordinatorDispatchesLocalAndCloudAndBuildsSavedConfig() async throws {
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("frazia-coord-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let store = ModelStore(directory: modelRoot)
        let cleaner = try XCTUnwrap(store.model(for: "qwen3.5-4b-4bit"))
        let cleanerDir = store.path(for: cleaner)
        try FileManager.default.createDirectory(at: cleanerDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: cleanerDir.appendingPathComponent("config.json"))
        try Data("ok\n".utf8).write(to: cleanerDir.appendingPathComponent(ModelStore.completionMarkerName))
        store.refresh()

        var openAICalls = 0
        var localASRCalls = 0
        var cleanupCalls = 0

        let deps = LocalTranscriptionPipeline.Dependencies(
            hardware: MacHardware(chipName: "Apple M2", isAppleSilicon: true, memoryGB: 16),
            trimSilence: { $0 },
            transcribeModel: { _, _, _, _, _, _, _, _ in
                localASRCalls += 1
                return "local raw"
            },
            evictSpeechModels: {},
            cleanup: { text, _, _, _, _ in
                cleanupCalls += 1
                return text + " (clean)"
            }
        )

        let coordinator = DictationTranscriptionCoordinator(
            modelStore: store,
            localPipelineDependencies: deps,
            assessSpeech: { _ in .init(decision: .speech, peak: 0.25) },
            makeDeepgramStream: { DeepgramStream(config: $0) },
            transcribeOpenAI: { _, _ in
                openAICalls += 1
                return "cloud raw"
            }
        )

        let recording = AudioRecorder.Recording(samples: [Float](repeating: 0.2, count: 16000), duration: 1.0)
        let openAIConfig = OpenAITranscriber.Config(baseURL: "https://api.openai.com/v1", apiKey: "k", model: "whisper-1", language: "en")
        let deepgramConfig = DeepgramStream.Config(apiKey: "k", model: "nova-3", language: "en", baseURL: nil)

        // 1. Local dispatch + refine
        let localCfg = DictationTranscriptionConfig(provider: .local, modelID: "base", language: "en", openAI: openAIConfig, deepgram: deepgramConfig)
        let localPipeCfg = LocalPipelineConfig(
            modelID: "base",
            language: "en",
            customWords: "",
            trimSilence: true,
            useVADChunking: true,
            cleanupMode: .polish,
            cleanupModelID: "qwen3.5-4b-4bit",
            secondaryModelID: nil,
            useWhisperBeamSearch: false
        )
        let localOutcome = try await coordinator.recognize(recording, config: localCfg, localConfig: localPipeCfg, activeDeepgram: nil)
        XCTAssertEqual(localOutcome.result.text, "local raw")
        XCTAssertNotNil(localOutcome.preparedLocalAudio)
        let refinedLocal = try await coordinator.refine(localOutcome.result.text, preparedLocalAudio: localOutcome.preparedLocalAudio, config: localCfg, localConfig: localPipeCfg)
        XCTAssertEqual(refinedLocal, "local raw (clean)")
        XCTAssertEqual(localASRCalls, 1)

        // 2. OpenAI dispatch + local cleanup
        let cloudCfg = DictationTranscriptionConfig(provider: .openai, modelID: "base", language: "en", openAI: openAIConfig, deepgram: deepgramConfig)
        let cloudOutcome = try await coordinator.recognize(recording, config: cloudCfg, localConfig: localPipeCfg, activeDeepgram: nil)
        XCTAssertEqual(cloudOutcome.result.text, "cloud raw")
        XCTAssertNil(cloudOutcome.preparedLocalAudio)
        let refinedCloud = try await coordinator.refine(cloudOutcome.result.text, preparedLocalAudio: cloudOutcome.preparedLocalAudio, config: cloudCfg, localConfig: localPipeCfg)
        XCTAssertEqual(refinedCloud, "cloud raw (clean)")
        XCTAssertEqual(openAICalls, 1)
        XCTAssertEqual(cleanupCalls, 2)

        // 3. SavedRecognitionConfig & engineLabel snapshots
        XCTAssertEqual(localCfg.savedConfig.model, "base")
        XCTAssertNil(localCfg.savedConfig.endpoint)
        XCTAssertEqual(cloudCfg.savedConfig.model, "whisper-1")
        XCTAssertEqual(cloudCfg.savedConfig.endpoint, "https://api.openai.com/v1")
        let dgCfg = DictationTranscriptionConfig(provider: .deepgram, modelID: "base", language: "ru", openAI: openAIConfig, deepgram: deepgramConfig)
        XCTAssertEqual(dgCfg.savedConfig.model, "nova-3")
        XCTAssertEqual(dgCfg.engineLabel, "Deepgram · nova-3")
    }
}

private final class MonitorTestRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    var onInterruption: ((AudioInterruption) -> Void)?
    var inputDeviceID: AudioDeviceID?
    private(set) var starts = 0
    private(set) var cancels = 0
    private(set) var running = false

    func start() throws {
        starts += 1
        running = true
    }

    func stop() -> AudioRecorder.Recording {
        running = false
        return .init(samples: [Float](repeating: 0.1, count: 16000), duration: 1)
    }

    func cancel() {
        cancels += 1
        running = false
    }
}
