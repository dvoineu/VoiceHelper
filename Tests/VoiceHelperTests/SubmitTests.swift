import XCTest
import AppKit
import ApplicationServices
import Carbon
@testable import VoiceHelper

final class SubmitTests: XCTestCase {
    func testShiftUnlessTheShortcutUsesShift() {
        XCTAssertEqual(SubmitKey.modifier(stoppingWith: .toggleDefault), .maskShift)
        XCTAssertEqual(SubmitKey.modifier(stoppingWith: .pasteLastDefault), .maskControl)
        XCTAssertEqual(SubmitKey.modifier(stoppingWith: nil), .maskShift)
        XCTAssertTrue(SubmitKey.isHeld([.maskShift, .maskAlternate], stoppingWith: .toggleDefault))
        XCTAssertFalse(SubmitKey.isHeld([.maskAlternate], stoppingWith: .toggleDefault))
        XCTAssertFalse(SubmitKey.isHeld([.maskShift], stoppingWith: .pasteLastDefault))
    }

    @MainActor
    private func makeState(outcome: InsertionOutcome, flags: CGEventFlags, returns: @escaping (pid_t) -> Void) -> AppState {
        let element = AXUIElementCreateApplication(31)
        let target = InsertionTarget(pid: 31, bundleID: "test.chat", element: element, window: nil,
            selection: NSRange(location: 0, length: 0), editable: true, secure: false, axWritable: true)
        return AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "ship it" }, insertText: { _, _, _, _, _ in outcome },
            captureInsertionTarget: { .target(target) }, sessionStore: temporaryStore(),
            modifierFlags: { flags }, pressReturn: { returns($0) })
    }

    @MainActor
    func testReturnIsSentOnceOnlyAfterASuccessfulInsertion() async {
        for outcome in [InsertionOutcome.inserted, .attemptedUnverified] {
            var pids: [pid_t] = []
            let state = makeState(outcome: outcome, flags: .maskShift) { pids.append($0) }
            state.startDictation(); await state.waitForStartup()
            state.handleTogglePressed(); await state.waitForCompletion()
            XCTAssertEqual(pids, [31], "\(outcome)")
            XCTAssertEqual(state.hudResult, .inserted(words: 2, submitted: true))
            XCTAssertEqual(state.hudMessage, "Inserted and sent")
            state.shutdown()
        }
    }

    @MainActor
    func testNoReturnOnRefusalWithoutModifierWhenDisabledOrCancelled() async {
        var pids: [pid_t] = []
        let refused = makeState(outcome: .requiresManualCopy(.focusChanged), flags: .maskShift) { pids.append($0) }
        refused.startDictation(); await refused.waitForStartup(); refused.handleTogglePressed(); await refused.waitForCompletion()
        let plain = makeState(outcome: .inserted, flags: []) { pids.append($0) }
        plain.startDictation(); await plain.waitForStartup(); plain.handleTogglePressed(); await plain.waitForCompletion()
        let disabled = makeState(outcome: .inserted, flags: .maskShift) { pids.append($0) }
        disabled.submitWithModifier = false
        disabled.startDictation(); await disabled.waitForStartup(); disabled.handleTogglePressed(); await disabled.waitForCompletion()
        let cancelled = makeState(outcome: .inserted, flags: .maskShift) { pids.append($0) }
        cancelled.startDictation(); await cancelled.waitForStartup(); cancelled.handleTogglePressed(); cancelled.cancelDictation()
        await cancelled.waitForCompletion()
        XCTAssertEqual(pids, [])
        for state in [refused, plain, disabled, cancelled] { state.shutdown() }
    }
}
