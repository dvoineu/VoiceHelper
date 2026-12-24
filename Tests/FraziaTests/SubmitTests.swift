import XCTest
import AppKit
import ApplicationServices
import Carbon
@testable import Frazia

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
    private func makeState(outcome: InsertionOutcome, flags: CGEventFlags,
                           changeField: Bool = false, changeCaret: Bool = false, eventCreated: Bool = true,
                           beforeReturn: @escaping () -> Void = {}, verify: @escaping (Bool) -> Void = { _ in },
                           returns: @escaping (pid_t) -> Void) -> AppState {
        let element = AXUIElementCreateApplication(31)
        var caret = 0
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "ship 🙂" }, insertText: { text, _, _, _, allowed in
                verify(allowed)
                caret = text.utf16.count
                return outcome
            },
            captureInsertionTarget: {
                if caret > 0 { beforeReturn() }
                return .target(.init(pid: 31, bundleID: "test.chat", element: element, window: nil,
                    selection: NSRange(location: changeCaret ? 0 : caret, length: 0), editable: true,
                    secure: false, axWritable: true, fieldIdentifier: changeField && caret > 0 ? "other" : "original"))
            }, sessionStore: temporaryStore(),
            modifierFlags: { flags }, pressReturn: { returns($0); return eventCreated })
        state.insertionReliability = .strict
        return state
    }

    @MainActor
    func testStartingConsentAndModifierCannotBeEnabledMidRecording() async {
        for verifyAtStart in [false, true] {
            var permissions: [Bool] = []
            let state = makeState(outcome: .inserted, flags: .maskShift,
                verify: { permissions.append($0) }) { _ in XCTFail("Unexpected Return") }
            defer { state.shutdown() }
            state.verifyInsertedText = verifyAtStart
            state.submitWithModifier = !verifyAtStart
            state.startDictation()
            await state.waitForStartup()
            state.verifyInsertedText = true
            state.submitWithModifier = true
            state.handleTogglePressed()
            await state.waitForCompletion()
            XCTAssertEqual(permissions, [verifyAtStart])
        }
    }

    @MainActor
    func testRevocationDuringFinalTargetCheckPreventsReturnEvenIfReenabled() async {
        for revokeVerification in [false, true] {
            weak var current: AppState?
            let state = makeState(outcome: .inserted, flags: .maskShift, beforeReturn: {
                if revokeVerification {
                    current?.verifyInsertedText = false
                    current?.verifyInsertedText = true
                } else {
                    current?.submitWithModifier = false
                    current?.submitWithModifier = true
                }
            }) { _ in XCTFail("Return after revocation") }
            current = state
            defer { state.shutdown() }
            state.startDictation()
            await state.waitForStartup()
            state.handleTogglePressed()
            await state.waitForCompletion()
            XCTAssertEqual(state.hudResult, .inserted(words: 2))
        }
    }

    @MainActor
    func testReturnOnceOnlyAfterVerifiedTextAndNeverOnRepeat() async {
        var pids: [pid_t] = []
        let state = makeState(outcome: .inserted, flags: .maskShift) { pids.append($0) }
        defer { state.shutdown() }
        state.startDictation(); await state.waitForStartup()
        state.handleTogglePressed(); await state.waitForCompletion()
        XCTAssertEqual(pids, [31])
        XCTAssertEqual(state.hudResult, .inserted(words: 2, submitted: true))
        XCTAssertEqual(state.hudMessage, "Inserted · Return pressed")
        state.pasteLastDictation()
        await state.waitForCompletion()
        XCTAssertEqual(state.hudResult, .inserted(words: 2))
        XCTAssertEqual(pids, [31])
    }

    @MainActor
    func testDefaultVerificationNeverRequestsReturnOrReadsTheFieldAgain() async {
        let state = makeState(outcome: .inserted, flags: .maskShift,
                              beforeReturn: { XCTFail("No further field reads") },
                              verify: { XCTAssertFalse($0) }) { _ in XCTFail("Return") }
        defer { state.shutdown() }
        state.insertionReliability = .balanced
        state.startDictation(); await state.waitForStartup()
        state.handleTogglePressed(); await state.waitForCompletion()
        XCTAssertEqual(state.dictations.latest?.historyStatus, .inserted)
    }

    @MainActor
    func testUnconfirmedInsertionDoesNotRecheckOrSendReturn() async {
        let state = makeState(outcome: .attemptedUnverified, flags: .maskShift,
                              beforeReturn: { XCTFail("No extra lookup for unconfirmed text") }) { _ in XCTFail("Return") }
        defer { state.shutdown() }
        state.startDictation(); await state.waitForStartup()
        state.handleTogglePressed(); await state.waitForCompletion()
        XCTAssertEqual(state.hudResult, .notice(InsertionOutcome.attemptedUnverified.shortMessage))
        XCTAssertEqual(state.dictations.latest?.historyStatus, .unconfirmed)
        XCTAssertEqual(state.dictations.latest?.bestText, "ship 🙂")
    }

    @MainActor
    func testReturnDoesNotFollowFocusOrCaretAndReportsEventFailureHonestly() async {
        for variant in ["field", "caret", "event", "cancel", "revoke"] {
            var dispatches = 0
            weak var current: AppState?
            let state = makeState(outcome: .inserted, flags: .maskShift,
                                  changeField: variant == "field", changeCaret: variant == "caret",
                                  eventCreated: variant != "event", beforeReturn: {
                if variant == "cancel" { current?.cancelDictation() }
                if variant == "revoke" { current?.verifyInsertedText = false }
            }) { _ in dispatches += 1 }
            current = state
            state.startDictation(); await state.waitForStartup()
            state.handleTogglePressed(); await state.waitForCompletion()
            XCTAssertEqual(dispatches, variant == "event" ? 1 : 0, variant)
            XCTAssertNotEqual(state.hudResult, .inserted(words: 2, submitted: true), variant)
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
