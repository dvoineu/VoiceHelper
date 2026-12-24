import XCTest
@testable import Frazia

/// Exercise both sides of AppState without audio hardware, inference or external apps.
final class DictationSessionPerformanceTests: XCTestCase {
    @MainActor
    func testSessionLatency() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VH_SESSION_BENCH"] == "1")
        let recorder = EpicRecorder()
        var insertion: ContinuousClock.Instant?
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
            insertText: { _, _, _, _, _ in insertion = .now; return .inserted },
            sessionStore: temporaryStore(),
            localPipelineDependencies: .init(transcribeModel: { _, _, _, _, _, _, _, _ in "example" }),
            assessSpeech: { _ in .init(decision: .speech, peak: 0.1) })
        defer { state.shutdown() }
        state.customWords = "Frazia, XCTest"
        for i in -10..<100 {
            insertion = nil
            let start = ContinuousClock.now
            state.startDictation()
            await state.waitForStartup()
            let ready = ContinuousClock.now
            state.finishDictation()
            await state.waitForCompletion()
            let inserted = try XCTUnwrap(insertion)
            if i >= 0 {
                let startMS = SpeechCorpusTests.milliseconds(start.duration(to: ready))
                let finishMS = SpeechCorpusTests.milliseconds(ready.duration(to: inserted))
                print("SESSION_METRIC startMS=\(startMS) finishToInsertMS=\(finishMS)")
            }
            let id = try XCTUnwrap(state.dictations.latest?.id)
            await state.dictations.delete(id)
        }
        XCTAssertEqual(recorder.startCount, 110)
    }
}
