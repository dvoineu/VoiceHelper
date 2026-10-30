import XCTest
@testable import VoiceHelper

final class PressAndHoldTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 100)

    func testShortTapKeepsRecordingUntilTheNextPress() {
        var machine = PressAndHold()
        XCTAssertEqual(machine.press(at: t0, idle: true, recording: false), .start)
        XCTAssertEqual(machine.release(at: t0.addingTimeInterval(0.12), recording: true), .none)
        XCTAssertEqual(machine.press(at: t0.addingTimeInterval(5), idle: false, recording: true), .stop)
        XCTAssertEqual(machine.release(at: t0.addingTimeInterval(5.1), recording: false), .none)
    }

    func testLongHoldStopsOnRelease() {
        var machine = PressAndHold()
        XCTAssertEqual(machine.press(at: t0, idle: true, recording: false), .start)
        XCTAssertFalse(machine.isHolding(at: t0.addingTimeInterval(0.2)))
        XCTAssertTrue(machine.isHolding(at: t0.addingTimeInterval(PressAndHold.threshold + 0.01)))
        XCTAssertEqual(machine.release(at: t0.addingTimeInterval(PressAndHold.threshold + 0.01), recording: true), .stop)
    }

    func testKeyRepeatAndBusyPhasesAreIgnored() {
        var machine = PressAndHold()
        XCTAssertEqual(machine.press(at: t0, idle: true, recording: false), .start)
        for step in 1...10 { XCTAssertEqual(machine.press(at: t0.addingTimeInterval(Double(step) * 0.03), idle: false, recording: true), .none) }
        XCTAssertEqual(machine.release(at: t0.addingTimeInterval(1), recording: true), .stop)
        XCTAssertEqual(machine.press(at: t0.addingTimeInterval(2), idle: false, recording: false), .none)
        XCTAssertEqual(machine.release(at: t0.addingTimeInterval(3), recording: false), .none)
    }

    func testCancelResetsEveryState() {
        var machine = PressAndHold()
        _ = machine.press(at: t0, idle: true, recording: false)
        machine.reset()
        XCTAssertEqual(machine.release(at: t0.addingTimeInterval(2), recording: true), .none)
        XCTAssertFalse(machine.isHolding(at: t0.addingTimeInterval(2)))
        XCTAssertEqual(machine.press(at: t0.addingTimeInterval(3), idle: true, recording: false), .start)
    }

    func testPushToTalkUsersKeepSeparateKeys() {
        XCTAssertEqual(HotkeyMode.migrated(stored: nil, hasPushToTalk: true), .separateKeys)
        XCTAssertEqual(HotkeyMode.migrated(stored: nil, hasPushToTalk: false), .pressAndHold)
        XCTAssertEqual(HotkeyMode.migrated(stored: "toggleOnly", hasPushToTalk: true), .toggleOnly)
    }

    @MainActor
    func testAppStateHoldAndTapThroughTheToggleKey() async {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "words" }, insertText: { _, _, _, _, _ in .inserted }, sessionStore: temporaryStore())
        state.hotkeyMode = .pressAndHold
        state.handleTogglePressed(); await state.waitForStartup()
        XCTAssertEqual(state.phase, .recording)
        state.handleToggleReleased()
        XCTAssertEqual(state.phase, .recording, "a quick tap keeps recording")
        state.handleTogglePressed()
        XCTAssertEqual(state.phase, .transcribing)
        await state.waitForCompletion(); state.handleToggleReleased()
        XCTAssertEqual(state.phase, .idle)
        state.handleTogglePressed(); await state.waitForStartup()
        state.cancelDictation(); state.handleToggleReleased()
        XCTAssertEqual(state.phase, .idle)
        state.shutdown()
    }
}
