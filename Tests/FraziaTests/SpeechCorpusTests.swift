import XCTest
import CryptoKit
@testable import Frazia

final class SpeechCorpusTests: XCTestCase {
    struct Manifest: Decodable { let version: String; let cases: [Fixture] }
    struct Fixture: Decodable {
        let id: String; let file: String; let expected: String; let language: String
        let split: String; let label: String; let base: String; let variant: String; let sha256: String
    }

    @MainActor
    func testMeasuredSpeechCorpus() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["VH_SPEECH_CORPUS"], let tiny = env["VH_TEST_MODEL_PATH"], let large = env["VH_LARGE_MODEL_PATH"] else {
            throw XCTSkip("Opt-in generated corpus; set VH_SPEECH_CORPUS + both model paths")
        }
        let url = URL(fileURLWithPath: path), folder = url.deletingLastPathComponent()
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        let split = env["VH_SPEECH_SPLIT"] ?? "holdout"
        let fixtures = manifest.cases.filter { $0.split == split }
        XCTAssertFalse(fixtures.isEmpty)
        var rows: [[String: Any]] = []
        let detector = SpeechDetector()
        for model in [tiny, large] {
            let engine = WhisperEngine()
            var filterLoss = 0, baselineFalseText = 0, candidateFalseText = 0
            var added: [Double] = []
            for fixture in fixtures {
                let file = folder.appendingPathComponent(fixture.file), bytes = try Data(contentsOf: file)
                XCTAssertEqual(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), fixture.sha256)
                let recording = try XCTUnwrap(AudioEncoding.readWAV(file))
                let start = ContinuousClock.now
                let assessment = try await detector.assess(recording.samples)
                let vadMs = Self.milliseconds(start.duration(to: .now)); added.append(vadMs)
                let rawStart = ContinuousClock.now
                // Actual unchanged native decoder once per input. Both policies
                // consume this same measured output to isolate filter loss from
                // random decoding/fallback differences. No fabricated ASR text.
                let raw = try await engine.transcribe(samples: recording.samples, modelPath: model, language: fixture.language)
                let asrMs = Self.milliseconds(rawStart.duration(to: .now))
                let trim = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let baselineRequests = assessment.peak >= 0.01 && recording.samples.count > 4000
                let baseline = baselineRequests && !(trim.hasPrefix("[") && trim.hasSuffix("]")) ? trim : ""
                var candidate = "", review = false, failure = "", requests = false
                do {
                    let result = try await SpeechRecognition.perform(samples: recording.samples, provider: .local,
                        assess: { _ in assessment }, transcribe: { _ in requests = true; return raw })
                    candidate = result.text; review = result.requiresReview
                } catch let speech as SpeechRecognitionFailure { failure = speech.code }
                if fixture.label == "speech", !trim.isEmpty, candidate.isEmpty, assessment.decision == .nonSpeech { filterLoss += 1 }
                if fixture.label == "nonSpeech" {
                    baselineFalseText += baseline.isEmpty ? 0 : 1
                    candidateFalseText += candidate.isEmpty ? 0 : 1 // includes review text, not just insertion
                }
                var row: [String: Any] = ["id": fixture.id, "base": fixture.base, "variant": fixture.variant,
                    "split": split, "language": fixture.language, "label": fixture.label,
                    "expected": fixture.expected, "model": URL(fileURLWithPath: model).lastPathComponent,
                    "duration_s": recording.duration, "peak": assessment.peak,
                    "vad": assessment.decision.rawValue, "vad_ms": vadMs, "asr_ms": asrMs,
                    "raw_asr": raw, "baseline": baseline, "candidate": candidate, "review": review,
                    "failure": failure, "baseline_requests_asr": baselineRequests, "candidate_requests_asr": requests,
                    "baseline_composed_ms": baselineRequests ? asrMs : 0,
                    "candidate_composed_ms": vadMs + (requests ? asrMs : 0)]
                if let probability = assessment.maxProbability { row["vad_max_probability"] = probability }
                if fixture.label == "speech" {
                    row["baseline_wer"] = SpeechMetric.wer(fixture.expected, baseline)
                    row["candidate_wer"] = SpeechMetric.wer(fixture.expected, candidate)
                    row["baseline_cer"] = SpeechMetric.cer(fixture.expected, baseline)
                    row["candidate_cer"] = SpeechMetric.cer(fixture.expected, candidate)
                }
                rows.append(row)
                print("SPEECH_CORPUS \(URL(fileURLWithPath: model).lastPathComponent) \(fixture.id) vad=\(assessment.decision.rawValue) ms=\(vadMs) candidate=\(!candidate.isEmpty) review=\(review)")
                fflush(stdout)
            }
            XCTAssertTrue(engine.shutdownAndWait(timeout: 10))
            XCTAssertEqual(filterLoss, 0, "Confirmed speech ASR output was rejected by VAD")
            XCTAssertLessThanOrEqual(candidateFalseText, baselineFalseText, "Includes unconfirmed/review false text")
            XCTAssertLessThan(Self.percentile(added, 0.95), 100, "Unexpected VAD overhead for short fixtures")
        }
        let result: [String: Any] = ["version": manifest.version, "split": split,
            "measurement": "Same real native output for before/after; composed latency = measured VAD + measured ASR if called; synthetic corpus only",
            "rows": rows]
        let output = folder.appendingPathComponent("results-\(split).json")
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output)
        print("SPEECH_CORPUS_RESULT \(output.path)")
    }

    func testTenMinuteDetectionBudgetAndCancellation() async throws {
        guard ProcessInfo.processInfo.environment["VH_SPEECH_LONG_AUDIO"] == "1" else { throw XCTSkip("Opt-in maximum capture resource check") }
        let samples = (0..<ResourceLimits.recordingSamples).map { Float(sin(Double($0) * 0.15)) * 0.01 }
        var load: Double = 0
        _ = getloadavg(&load, 1)
        let detector = SpeechDetector(), start = ContinuousClock.now
        let assessment = try await detector.assess(samples)
        let ms = Self.milliseconds(start.duration(to: .now))
        print("SPEECH_VAD_600S_MS \(ms) frames=\(assessment.frameProbabilities.count) decision=\(assessment.decision.rawValue) timedOut=\(assessment.timedOut) load1=\(load)")
        XCTAssertFalse(assessment.timedOut)
        XCTAssertEqual(assessment.frameProbabilities.count, (samples.count + 511) / 512)
        XCTAssertLessThan(ms, 2000)
        let task = Task { try await detector.assess(samples) }
        while detector.pendingAnalysisCount == 0 { await Task.yield() }
        let cancelled = ContinuousClock.now; task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled full-length detection succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let cancelMS = Self.milliseconds(cancelled.duration(to: .now))
        print("SPEECH_CANCEL_MS \(cancelMS)")
        XCTAssertLessThan(cancelMS, 500)
    }

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        values.sorted()[max(0, Int(ceil(Double(values.count) * fraction)) - 1)]
    }
}

/// Test-only corpus metrics: punctuation/case ignored; Cyrillic ё normalized to е.
/// WER/CER are lexical diagnostics, not a claim of semantic equivalence.
private enum SpeechMetric {
    static func normalized(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "ё", with: "е").map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
    }
    static func wer(_ reference: String, _ text: String) -> Double {
        let words = normalized(reference).split(whereSeparator: \.isWhitespace).map(String.init)
        return Double(distance(words, normalized(text).split(whereSeparator: \.isWhitespace).map(String.init))) / Double(max(1, words.count))
    }
    static func cer(_ reference: String, _ text: String) -> Double {
        let letters = normalized(reference).filter { !$0.isWhitespace }
        return Double(distance(Array(letters), Array(normalized(text).filter { !$0.isWhitespace }))) / Double(max(1, letters.count))
    }
    static func distance<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        var previous = Array(0...b.count)
        for (i, source) in a.enumerated() {
            var current = [i + 1]
            for (j, target) in b.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (source == target ? 0 : 1)))
            }
            previous = current
        }
        return previous[b.count]
    }
}

final class SpeechMetricTests: XCTestCase {
    func testLexicalMetricsCountSubstitutionsDeletionsAndCyrillicCharacters() {
        XCTAssertEqual(SpeechMetric.wer("a b c", "a x"), 2.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(SpeechMetric.cer("кот", "кит"), 1.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(SpeechMetric.wer("Ёж, идёт!", "еж идет"), 0)
    }
}
