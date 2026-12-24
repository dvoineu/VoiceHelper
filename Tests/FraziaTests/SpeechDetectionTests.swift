import XCTest
@testable import Frazia

final class SpeechDetectionTests: XCTestCase {
    func testShortNonemptyAudioReachesLocalInferenceInsteadOfSilentlyDisappearing() async throws {
        let engine = WhisperEngine(inference: { samples, _, _, _ in
            XCTAssertEqual(samples.count, 1600); return "Go"
        })
        let text = try await engine.transcribe(samples: [Float](repeating: 0.1, count: 1600), modelPath: "fixture", language: "en")
        XCTAssertEqual(text, "Go"); XCTAssertTrue(engine.shutdownAndWait())
    }

    @MainActor
    func testQuietConfirmedSpeechReachesRecognizerAndPreservesBracketedText() async throws {
        let samples = [Float](repeating: 0.001, count: 16000)
        let result = try await SpeechRecognition.perform(samples: samples, provider: .local,
            assess: { _ in .init(decision: .speech, peak: 0.001) }, transcribe: { _ in " [TODO] " })
        XCTAssertEqual(result.text, "[TODO]"); XCTAssertFalse(result.requiresReview)
    }

    @MainActor
    func testOnlyKnownLocalStandaloneMarkerIsDiscarded() async throws {
        for (provider, input, expected) in [(STTProvider.local, "[TODO]", "[TODO]"), (.local, "[MUSIC]", "[MUSIC]"),
            (.local, "[BLANK_AUDIO] actual words", "[BLANK_AUDIO] actual words"), (.openai, "[BLANK_AUDIO]", "[BLANK_AUDIO]")] {
            let result = try await SpeechRecognition.perform(samples: [0.1], provider: provider,
                assess: { _ in .init(decision: .speech, peak: 0.1) }, transcribe: { _ in input })
            XCTAssertEqual(result.text, expected)
        }
        do {
            _ = try await SpeechRecognition.perform(samples: [0.1], provider: .local,
                assess: { _ in .init(decision: .speech, peak: 0.1) }, transcribe: { _ in " \n[BLANK_AUDIO] " })
            XCTFail("Blank marker became accepted text")
        } catch { XCTAssertEqual(error as? SpeechRecognitionFailure, .empty) }
    }

    @MainActor
    func testNoSpeechSkipsPaidRecognitionButExplicitRetryAndExistingStreamKeepText() async throws {
        var calls = 0
        do {
            _ = try await SpeechRecognition.perform(samples: [0], provider: .openai,
                assess: { _ in .init(decision: .nonSpeech, peak: 0) }, transcribe: { _ in calls += 1; return "hallucination" })
            XCTFail("No-speech input sent to a new paid request")
        } catch { XCTAssertEqual(error as? SpeechRecognitionFailure, .noSpeech) }
        XCTAssertEqual(calls, 0)
        for (manual, streaming) in [(true, false), (false, true)] {
            let result = try await SpeechRecognition.perform(samples: [0.001], provider: .deepgram, manualRetry: manual, alreadyStreaming: streaming,
                assess: { _ in .init(decision: .nonSpeech, peak: 0.001) }, transcribe: { _ in calls += 1; return "available final words" })
            XCTAssertEqual(result.text, "available final words"); XCTAssertTrue(result.requiresReview)
        }
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testUncertainDetectionReachesASRButRequiresReviewAndEmptyQuietResultIsRecoverable() async throws {
        let result = try await SpeechRecognition.perform(samples: [0.001], provider: .openai,
            assess: { _ in .init(decision: .uncertain, peak: 0.001) }, transcribe: { _ in "possible words" })
        XCTAssertEqual(result.text, "possible words"); XCTAssertTrue(result.requiresReview)
        do {
            _ = try await SpeechRecognition.perform(samples: [0.001], provider: .local,
                assess: { _ in .init(decision: .uncertain, peak: 0.001) }, transcribe: { _ in "" })
            XCTFail("Quiet empty result accepted")
        } catch { XCTAssertEqual(error as? SpeechRecognitionFailure, .lowSignal) }
    }

    func testPackagedModelMissingOrCorruptIsUncertainRatherThanSilenceOrCrash() async throws {
        let missing = SpeechDetector(modelURL: { URL(fileURLWithPath: "/nonexistent-vad-model") })
        let a = try await missing.assess([Float](repeating: 0.001, count: 16000))
        XCTAssertEqual(a.decision, .uncertain); XCTAssertTrue(a.isQuiet)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("vh12-corrupt-\(UUID()).bin")
        defer { try? FileManager.default.removeItem(at: path) }
        try Data("not a model".utf8).write(to: path)
        let corrupt = SpeechDetector(modelURL: { path })
        let b = try await corrupt.assess([Float](repeating: 0.1, count: 16000))
        XCTAssertEqual(b.decision, .uncertain)
    }

    func testInvalidPCMNeverReachesNativeDetector() async throws {
        for invalid in [Float.nan, .infinity, -.infinity] {
            var samples = [Float](repeating: 0.001, count: 32000)
            samples[16385] = invalid
            do { _ = try await SpeechDetector().assess(samples); XCTFail("Nonfinite audio accepted") }
            catch { XCTAssertEqual(error as? SpeechRecognitionFailure, .invalid) }
        }
    }

    func testBundledVADRejectsDigitalSilenceAndDoesNotCallShortInputSilence() async throws {
        let detector = SpeechDetector()
        let silence = try await detector.assess([Float](repeating: 0, count: 16000))
        XCTAssertEqual(silence.decision, .nonSpeech)
        let short = try await detector.assess([Float](repeating: 0.001, count: 1600))
        XCTAssertEqual(short.decision, .uncertain)
    }
}
