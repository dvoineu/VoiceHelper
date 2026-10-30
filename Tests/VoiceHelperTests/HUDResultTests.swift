import XCTest
@testable import VoiceHelper

/// From #50 (PR #65), adapted to the overlay states of #52/#53: a refused
/// insertion is a `needsAction` card with the recognized text, and the
/// capsule clears success within a second.
final class HUDResultTests: XCTestCase {
    private let refusal = AppState.NeedsAction(reason: .notEditable, text: "text")

    func testNeedsActionIsNeverDismissedByATimer() {
        XCTAssertNil(AppState.HUDResult.needsAction(refusal).displayDuration)
    }

    func testTransientResultsDismissThemselves() {
        XCTAssertEqual(AppState.HUDResult.inserted(words: 1).displayDuration, 0.9)
        XCTAssertEqual(AppState.HUDResult.notice("Dictation cancelled").displayDuration, 2.5)
        XCTAssertEqual(AppState.HUDResult.failure("Microphone access is denied").displayDuration, 6)
    }

    func testOnlyRecordingAndRecognitionErrorsUseTheErrorState() {
        // A refusal is amber and actionable, not red; Esc can still close it.
        XCTAssertFalse(AppState.HUDResult.needsAction(refusal).isFailure)
        XCTAssertTrue(AppState.HUDResult.needsAction(refusal).dismissibleByEscape)
        XCTAssertTrue(AppState.HUDResult.failure("Microphone access is denied").isFailure)
        XCTAssertFalse(AppState.HUDResult.inserted(words: 1).isFailure)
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
        refused.overlayMode = .nearText; delivered.overlayMode = .nearText
        refused.startDictation(); await refused.waitForStartup(); refused.finishDictation()
        delivered.startDictation(); await delivered.waitForStartup(); delivered.finishDictation()
        await refused.waitForCompletion(); await delivered.waitForCompletion()

        XCTAssertEqual(refused.hudResult, .needsAction(refusal))
        XCTAssertTrue(refused.isHUDVisible)
        XCTAssertEqual(delivered.hudResult, .inserted(words: 1))

        // Longer than the success window, which already cleared the delivered text.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(refused.hudResult, .needsAction(refusal))
        XCTAssertTrue(refused.isHUDVisible)
        XCTAssertEqual(delivered.hudResult, .none)

        refused.shutdown(); delivered.shutdown()
    }

    /// The card shows the short reason, not the multi-sentence recovery text.
    @MainActor
    func testRefusedInsertionShowsTheShortReason() async throws {
        let state = AppState(recorder: HUDTestRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "text" },
            insertText: { _, _, _, _, _ in .requiresManualCopy(.clipboardWrite) })
        state.overlayMode = .nearText
        state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
        let action = try XCTUnwrap(state.hudResult.needsAction)
        XCTAssertEqual(action.detail, InsertionReason.clipboardWrite.shortMessage)
        XCTAssertFalse(action.detail.contains("Dictations"), "The card shows the reason only")
        XCTAssertFalse(state.hudMessage.contains("Dictations"))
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
