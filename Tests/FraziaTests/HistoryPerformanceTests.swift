import XCTest
@testable import Frazia

/// Opt in with VH_HISTORY_BENCH=1. Only synthetic history under a unique temporary root.
final class HistoryPerformanceTests: XCTestCase {
    @MainActor
    func testHistoryLatency() async throws {
        guard ProcessInfo.processInfo.environment["VH_HISTORY_BENCH"] == "1" else {
            throw XCTSkip("Opt-in history latency measurements")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = SavedRecognitionConfig(provider: .local, model: "tiny", language: "en")
        let app = TargetApp(name: "Fixture", bundleID: "test.fixture")
        let recording = AudioRecorder.Recording(samples: Array(repeating: 0.125, count: 16000), duration: 1)
        let raw = String(repeating: "Synthetic sentence. ", count: 8)
        let runs = max(20, Int(ProcessInfo.processInfo.environment["VH_HISTORY_RUNS"] ?? "") ?? 20)
        var cases: [(Int, SessionStore, DictationLibrary)] = []
        for count in [0, 90, 180] {
            let store = SessionStore(directory: root.appendingPathComponent(String(count)), retention: .sevenDays,
                                     keyProvider: FixtureSessionKey())
            for _ in 0..<count {
                let row = try await store.begin(config: config)
                _ = try await store.finishAudio(row.id, recording: recording)
                let saved = try await store.saveTranscript(row.id, raw: raw, text: raw)
                XCTAssertTrue(saved.isDurable)
                await store.release(row.id)
            }
            let library = DictationLibrary(store: store)
            await library.refresh()
            XCTAssertEqual(library.records.count, count)
            cases.append((count, store, library))
        }
        // Rotate the order to spread thermal and background load across sizes.
        for round in -2..<runs {
            for index in cases.indices {
                let (count, store, library) = cases[(round + cases.count + index) % cases.count]
                let id = UUID()
                let before = try await store.quotaScanMetrics()
                let start = ContinuousClock.now
                try await library.begin(id, config: config)
                await library.setTargetApp(id, app: app)
                let startMS = SpeechCorpusTests.milliseconds(start.duration(to: .now))
                let opened = try await store.quotaScanMetrics()
                try await library.finishAudio(id, recording: recording)
                try await library.recognizing(id)
                let recognized = try await store.quotaScanMetrics()
                let ready = ContinuousClock.now
                try await library.save(id, raw: raw, text: raw, keepAudio: true)
                try await library.save(id, raw: raw, text: raw)
                try await library.recordInsertion(id, outcome: .attemptedUnverified, lease: nil)
                let insertMS = SpeechCorpusTests.milliseconds(ready.duration(to: .now))
                let saved = try await store.quotaScanMetrics()
                XCTAssertEqual(library.records.first(where: { $0.id == id })?.isDurable, true)
                await library.finish(id, insertionRequested: false)
                await library.delete(id)
                XCTAssertEqual(library.records.count, count)
                if round >= 0 {
                    let startScan = SpeechCorpusTests.milliseconds(opened.time - before.time)
                    let insertScan = SpeechCorpusTests.milliseconds(saved.time - recognized.time)
                    print("HISTORY_MS rows=\(count) round=\(round) start=\(startMS) insert=\(insertMS) startScan=\(startScan) insertScan=\(insertScan) scans=\(saved.count - before.count)")
                }
            }
        }
    }
}
