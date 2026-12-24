import XCTest
@testable import Frazia

final class SpeechPipelinePerformanceTests: XCTestCase {
    func testBatchedDetectorMatchesReferenceOnQuietSpeechNoisePausesAndLongPhrases() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let speech = try XCTUnwrap(AudioEncoding.readWAV(root.appendingPathComponent("Vendor/whisper.cpp/samples/jfk.wav"))).samples
        let pause = [Float](repeating: 0, count: 16003)
        let long = speech + speech + speech
        let spaced = pause + speech + pause + speech + pause + speech + pause
        var seed: UInt32 = 776
        let noise: [Float] = (0..<long.count).map { _ in
            seed = 1664525 &* seed &+ 1013904223
            return Float(Int32(bitPattern: seed)) / Float(Int32.max)
        }
        let reference = SpeechDetector(useBatchedInference: false)
        let batched = SpeechDetector()
        for (name, samples) in [("quiet", long.map { $0 * 0.001 }), ("noise", noise),
                                ("pauses", spaced), ("long", long)] {
            let a = try await reference.assess(samples)
            let b = try await batched.assess(samples)
            XCTAssertFalse(a.usedBatchedInference, name)
            XCTAssertTrue(b.usedBatchedInference, name)
            XCTAssertFalse(a.timedOut || b.timedOut, name)
            XCTAssertEqual(a.decision, b.decision, name)
            XCTAssertEqual(a.isQuiet, b.isQuiet, name)
            XCTAssertEqual(a.frameProbabilities.count, (samples.count + 511) / 512)
            XCTAssertEqual(a.frameProbabilities.count, b.frameProbabilities.count)
            let error = zip(a.frameProbabilities, b.frameProbabilities).map { abs($0 - $1) }
            let mean = error.reduce(0, +) / Float(error.count)
            let changed = zip(a.frameProbabilities, b.frameProbabilities).filter { ($0 >= 0.5) != ($1 >= 0.5) }.count
            XCTAssertLessThan(mean, 0.005, name)
            XCTAssertLessThanOrEqual(changed, max(1, error.count / 100), name)
            if name == "noise" { XCTAssertNotEqual(b.decision, .speech) }
            else { XCTAssertEqual(b.decision, .speech) }
            let old = SpeechDetector.chunkRanges(a, totalSamples: samples.count, kept: samples.indices, limit: 400000)
            let new = SpeechDetector.chunkRanges(b, totalSamples: samples.count, kept: samples.indices, limit: 400000)
            print("VAD_PARITY fixture=\(name) frames=\(error.count) mean=\(mean) max=\(error.max() ?? 0) changed=\(changed) decision=\(b.decision.rawValue) identicalChunks=\(old == new)")
            XCTAssertEqual(a.speechRange, b.speechRange, name)
            XCTAssertEqual(old.count, new.count, name)
            for (x, y) in zip(old, new) {
                XCTAssertLessThanOrEqual(abs(x.lowerBound - y.lowerBound), 512, name)
                XCTAssertLessThanOrEqual(abs(x.upperBound - y.upperBound), 512, name)
                XCTAssertLessThanOrEqual(y.count, 400000)
            }
        }
    }

    func testCancellationDuringLongAnalysis() async throws {
        let detector = SpeechDetector()
        let samples = [Float](repeating: 0.01, count: ResourceLimits.recordingSamples)
        let task = Task { try await detector.assess(samples) }
        let deadline = ContinuousClock.now + .seconds(2)
        while detector.pendingAnalysisCount == 0 && ContinuousClock.now < deadline { await Task.yield() }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(detector.pendingAnalysisCount, 1)
        let start = ContinuousClock.now
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled detector returned a result")
        } catch is CancellationError {}
        let ms = SpeechCorpusTests.milliseconds(start.duration(to: .now))
        print("VAD_CANCEL_RUNNING_MS \(ms)")
        XCTAssertLessThan(ms, 500)
    }

    @MainActor
    func testOneAssessmentSuppliesTrimAndChunksToBothRecognizers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(directory: root)
        let secondary = "qwen3-asr-1.7b-8bit", cleaner = "qwen3.5-4b-4bit"
        for id in [secondary, cleaner] {
            let directory = store.path(for: try XCTUnwrap(store.model(for: id)))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: directory.appendingPathComponent("config.json"))
            try Data("ok".utf8).write(to: directory.appendingPathComponent(ModelStore.completionMarkerName))
        }
        var probabilities = Array(repeating: Float(0), count: 1520)
        for i in 41..<701 { probabilities[i] = 0.9 }
        for i in 800..<1411 { probabilities[i] = 0.9 }
        let kept = (41 * 512 - 4000)..<(1411 * 512 + 4000)
        let samples = (0..<(probabilities.count * 512)).map { Float($0) }
        let recording = AudioRecorder.Recording(samples: samples, duration: Double(samples.count) / 16000)
        let expected = [0..<(660 * 512 + 8000), ((800 - 41) * 512)..<kept.count]
        var checks = 0
        var passes: [String] = []
        let deps = LocalTranscriptionPipeline.Dependencies(
            transcribeModel: { audio, modelID, _, _, _, _, chunking, _ in
                passes.append(modelID)
                XCTAssertEqual(audio.samples.count, kept.count)
                XCTAssertEqual(audio.chunkRanges, expected)
                var starts: [Float] = []
                let text = try await LocalTranscriptionPipeline.transcribeInChunks(
                    samples: audio.samples, useVADChunking: chunking, chunkRanges: audio.chunkRanges,
                    splitWithVAD: { _, _ in XCTFail("Repeated VAD"); return [] }) { chunk in
                        starts.append(chunk[0])
                        return "speech"
                    }
                XCTAssertEqual(starts, [Float(kept.lowerBound), Float(800 * 512 - 4000)])
                return text
            }, evictSpeechModels: {}, arbitrate: { _, primary, _, _, _, _, _, _ in primary })
        let coordinator = DictationTranscriptionCoordinator(modelStore: store, localPipelineDependencies: deps,
            assessSpeech: { _ in
                checks += 1
                return .init(decision: .speech, peak: 0.25, speechRange: kept, frameProbabilities: probabilities)
            }, makeDeepgramStream: { DeepgramStream(config: $0) })
        let config = DictationTranscriptionConfig(provider: .local, modelID: "base", language: "en",
            openAI: .init(baseURL: "", apiKey: "", model: "", language: "en"),
            deepgram: .init(apiKey: "", model: "", language: "en", baseURL: nil))
        let pipeline = LocalPipelineConfig(modelID: "base", language: "en", customWords: "", trimSilence: true,
            cleanupMode: .polish, cleanupModelID: cleaner, secondaryModelID: secondary, useWhisperBeamSearch: false)
        let result = try await coordinator.recognize(recording, config: config, localConfig: pipeline, activeDeepgram: nil)
        _ = try await coordinator.refine(result.result.text, preparedLocalAudio: result.preparedLocalAudio,
                                         config: config, localConfig: pipeline)
        XCTAssertEqual(passes, ["base", secondary])
        XCTAssertEqual(checks, 1)
    }

    @MainActor
    func testUncertainLocalSpeechIsSavedForReviewAndNeverInserted() async throws {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            insertText: { _, _, _, _, _ in XCTFail("Uncertain text inserted"); return .attemptedUnverified },
            sessionStore: temporaryStore(),
            localPipelineDependencies: .init(transcribeModel: { _, _, _, _, _, _, _, _ in "possible words" }),
            assessSpeech: { _ in .init(decision: .uncertain, peak: 0.1, timedOut: true) })
        defer { state.shutdown() }
        await runDictation(state)
        let record = try XCTUnwrap(state.dictations.latest)
        XCTAssertEqual(record.bestText, "possible words")
        XCTAssertEqual(record.failureCode, "speech-review")
        XCTAssertNil(record.insertionOutcome)
    }

    @MainActor
    func testUncertainAnalysisDoesNotRetryDetectionOrDropSamples() async throws {
        let input = Array(repeating: Float(0.01), count: 410123)
        let prepared = try await LocalTranscriptionPipeline.prepareSamples(
            input, trimSilence: true, assessment: .init(decision: .uncertain, peak: 0.01, speechRange: 8000..<50000, timedOut: true))
        XCTAssertEqual(prepared.samples.count, input.count)
        XCTAssertEqual(prepared.chunkRanges, [0..<400000, 400000..<input.count])
    }
}
