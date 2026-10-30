import XCTest
@testable import VoiceHelper

final class HUDResultTests: XCTestCase {
    func testNeedsActionIsNeverDismissedByATimer() {
        XCTAssertNil(AppState.HUDResult.needsAction("The field is not editable").autoDismissDelay)
    }

    func testTransientResultsDismissThemselves() {
        XCTAssertEqual(AppState.HUDResult.inserted.autoDismissDelay, 2.5)
        XCTAssertEqual(AppState.HUDResult.notice("Dictation cancelled").autoDismissDelay, 2.5)
        XCTAssertEqual(AppState.HUDResult.failure("Microphone access is denied").autoDismissDelay, 4.5)
    }

    func testEveryFailureCarriesTheErrorState() {
        XCTAssertTrue(AppState.HUDResult.needsAction("The field is not editable").isFailure)
        XCTAssertTrue(AppState.HUDResult.failure("Microphone access is denied").isFailure)
        XCTAssertFalse(AppState.HUDResult.inserted.isFailure)
        XCTAssertFalse(AppState.HUDResult.notice("Dictation cancelled").isFailure)
        XCTAssertFalse(AppState.HUDResult.none.isFailure)
    }

    /// A refusal waits for the user, while a delivered text clears itself.
    @MainActor
    func testRefusedInsertionOutlivesTheWindowThatClearsASuccess() async throws {
        let refused = AppState(recorder: HUDTestRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "text" },
            insertText: { _, _, _, _, _ in .requiresManualCopy(.notEditable) })
        let delivered = AppState(recorder: HUDTestRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "text" },
            insertText: { _, _, _, _, _ in .inserted })
        refused.startDictation(); await refused.waitForStartup(); refused.finishDictation()
        delivered.startDictation(); await delivered.waitForStartup(); delivered.finishDictation()
        await refused.waitForCompletion(); await delivered.waitForCompletion()

        let waiting = AppState.HUDResult.needsAction(InsertionReason.notEditable.shortMessage)
        XCTAssertEqual(refused.hudResult, waiting)
        XCTAssertTrue(refused.hudNeedsAction); XCTAssertTrue(refused.isHUDVisible)
        XCTAssertEqual(delivered.hudResult, .inserted)

        // Longer than the success window, which already cleared the delivered text.
        try await Task.sleep(nanoseconds: 2_800_000_000)
        XCTAssertEqual(refused.hudResult, waiting)
        XCTAssertTrue(refused.isHUDVisible)
        XCTAssertEqual(delivered.hudResult, .none)

        refused.shutdown(); delivered.shutdown()
    }

    /// The refusal shows the short reason, not the multi-sentence recovery text.
    @MainActor
    func testRefusedInsertionShowsTheShortReason() async throws {
        let state = AppState(recorder: HUDTestRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "text" },
            insertText: { _, _, _, _, _ in .requiresManualCopy(.clipboardWrite) })
        state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
        XCTAssertEqual(state.hudMessage, InsertionReason.clipboardWrite.shortMessage)
        XCTAssertFalse(state.hudMessage.contains("Dictations"), "The capsule shows the reason only")
        state.shutdown()
    }
}

private final class HUDTestRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws {}
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3125) }
    func cancel() {}
}
