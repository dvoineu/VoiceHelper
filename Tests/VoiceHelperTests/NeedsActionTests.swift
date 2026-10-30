import XCTest
@testable import VoiceHelper

final class NeedsActionTests: XCTestCase {
    private let reasons: [InsertionReason] = [.focusChanged, .permissionDenied, .secureField, .notEditable, .unknownTarget,
                                              .eventCreation, .clipboardRead, .clipboardWrite, .previousPastePending, .cancelled]

    @MainActor
    func testEveryReasonHasItsOwnShortTitle() {
        let titles = reasons.map(\.shortMessage)
        XCTAssertEqual(Set(titles).count, reasons.count)
        for (reason, title) in zip(reasons, titles) {
            XCTAssertLessThan(title.count, 60, "\(reason)")
            XCTAssertFalse(title.contains("Dictations"), "\(reason)")
        }
    }

    @MainActor
    func testOnlyRefusalsBecomeCardsAndCardsWait() {
        XCTAssertNil(AppState.NeedsAction(.inserted, text: "x"))
        XCTAssertNil(AppState.NeedsAction(.attemptedUnverified, text: "x"))
        let refusal = AppState.NeedsAction(.requiresManualCopy(.focusChanged), text: "hello")
        XCTAssertEqual(refusal?.title, "Not inserted")
        XCTAssertEqual(refusal?.detail, InsertionReason.focusChanged.shortMessage)
        XCTAssertNil(AppState.HUDResult.needsAction(refusal!).displayDuration)
        XCTAssertTrue(AppState.HUDResult.needsAction(refusal!).dismissibleByEscape)
        XCTAssertFalse(AppState.HUDResult.needsAction(refusal!).isFailure)

        let partial = AppState.NeedsAction(.typingInterrupted(.init(sentUTF16: 3, totalUTF16: 9), .focusChanged), text: "abc")
        XCTAssertEqual(partial?.partial, true); XCTAssertEqual(partial?.title, "Partly inserted"); XCTAssertNotNil(partial?.warning)
        XCTAssertEqual(AppState.NeedsAction(.failed(.permissionDenied), text: "x")?.opensAccessibilitySettings, true)
    }

    @MainActor
    private func refusedState(_ log: @escaping (String) -> Void = { _ in }) async -> AppState {
        var calls = 0
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "keep this text" },
            insertText: { text, _, _, _, _ in calls += 1; log(text); return calls == 1 ? .requiresManualCopy(.focusChanged) : .inserted },
            sessionStore: temporaryStore())
        state.overlayMode = .nearText
        await runDictation(state)
        return state
    }

    @MainActor
    func testCardStaysUntilEscapeOrANewDictation() async {
        let state = await refusedState()
        XCTAssertEqual(state.hudResult.needsAction?.text, "keep this text")
        state.cancelDictation()
        XCTAssertEqual(state.hudResult, .none)

        let second = await refusedState()
        second.startDictation()
        XCTAssertEqual(second.hudResult, .none)
        second.cancelDictation(); state.shutdown(); second.shutdown()
    }

    @MainActor
    func testPasteHereInsertsTheCardTextIntoTheFocusedField() async {
        var texts: [String] = []
        let state = await refusedState { texts.append($0) }
        state.pasteFromCard(); await state.waitForCompletion()
        XCTAssertEqual(texts, ["keep this text", "keep this text"])
        XCTAssertEqual(state.hudResult, .inserted(words: 3))
        state.shutdown()
    }

    @MainActor
    func testCopyReplacesTheCardWithCopied() async {
        let state = await refusedState()
        state.copyFromCard()
        XCTAssertEqual(state.hudResult, .copied)
        state.shutdown()
    }
}
