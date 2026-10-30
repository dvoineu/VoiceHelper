import XCTest
@testable import VoiceHelper

final class OverlayStateTests: XCTestCase {
    func testLevelRingKeepsTheNewestValuesInOrder() {
        var ring = LevelRing(capacity: 4)
        XCTAssertEqual(ring.values, [0, 0, 0, 0])
        for value: Float in [0.1, 0.2, 0.3, 0.4, 0.5, 0.6] { ring.push(value) }
        XCTAssertEqual(ring.values, [0.3, 0.4, 0.5, 0.6])
        ring.push(.nan); ring.push(7); ring.push(-1)
        XCTAssertEqual(ring.values, [0.6, 0, 1, 0])
        ring.reset()
        XCTAssertEqual(ring.values, [0, 0, 0, 0])
    }

    @MainActor
    func testLevelHistoryIsThrottled() {
        let history = LevelHistory(capacity: 3, interval: 0.1)
        let start = Date()
        history.push(0.5, at: start)
        history.push(0.9, at: start.addingTimeInterval(0.05))
        history.push(0.7, at: start.addingTimeInterval(0.2))
        XCTAssertEqual(history.values, [0, 0.5, 0.7])
    }

    @MainActor
    func testResultDurationsAndRedOnlyForFailures() {
        XCTAssertEqual(AppState.HUDResult.inserted(words: 3).displayDuration, 0.9)
        XCTAssertEqual(AppState.HUDResult.failure("x").displayDuration, 6)
        XCTAssertFalse(AppState.HUDResult.inserted(words: 3).isFailure)
        XCTAssertFalse(AppState.HUDResult.notice("x").isFailure)
        XCTAssertTrue(AppState.HUDResult.failure("x").dismissibleByEscape)
        XCTAssertFalse(AppState.HUDResult.inserted(words: 1).dismissibleByEscape)
    }

    @MainActor
    func testTimerAndWordCount() {
        let start = Date()
        XCTAssertEqual(HUDView.timer(since: start, now: start.addingTimeInterval(7.9)), "0:07")
        XCTAssertEqual(HUDView.timer(since: start, now: start.addingTimeInterval(125)), "2:05")
        XCTAssertEqual(AppState.wordCount("  one two\nthree  "), 3)
        XCTAssertEqual(AppState.wordCount(""), 0)
    }

    @MainActor
    func testEscapeClosesAFailureWhileIdle() {
        let state = AppState(recorder: EpicRecorder(), systemIntegration: false)
        state.hudResult = .failure("Speech was not detected.")
        state.cancelDictation()
        XCTAssertEqual(state.hudResult, .none)
    }
}
