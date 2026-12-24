import XCTest
@testable import Frazia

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
    func testPermissionDeniedCardRequestsAccessibilityAndDismissesWithoutPasting() async {
        var insertAttempts = 0
        var requestedAccessibility = 0
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "keep this text" },
            insertText: { _, _, _, _, _ in insertAttempts += 1; return .failed(.permissionDenied) },
            sessionStore: temporaryStore(),
            requestAccessibilitySettings: { requestedAccessibility += 1 }
        )
        state.overlayMode = .nearText
        await runDictation(state)
        XCTAssertEqual(state.hudResult.needsAction?.opensAccessibilitySettings, true)
        XCTAssertEqual(insertAttempts, 1)

        state.pasteFromCard()
        XCTAssertEqual(requestedAccessibility, 1)
        XCTAssertEqual(insertAttempts, 1)
        XCTAssertEqual(state.hudResult, .none)
        state.shutdown()
    }

    @MainActor
    func testCopyReplacesTheCardWithCopied() async {
        let state = await refusedState()
        state.copyFromCard()
        XCTAssertEqual(state.hudResult, .copied)
        XCTAssertEqual(AppState.HUDResult.copied.displayDuration, 0.9)
        XCTAssertEqual(AppState.HUDResult.copied(noField: true).displayDuration, 2.0)
        XCTAssertEqual(AppState.HUDResult.copied(noField: true).message, "Copied · ⌘V to paste")
        state.shutdown()
    }

    @MainActor
    func testProblemCardsWaitForUserAndCloseOnEscape() async {
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { false },
            systemIntegration: false,
            recognize: { _, _ in "unused" },
            insertText: { _, _, _, _, _ in .inserted },
            sessionStore: temporaryStore()
        )
        state.overlayMode = .nearText
        state.startDictation()
        await state.waitForStartup()
        XCTAssertEqual(state.hudResult, .problem(.init(kind: .microphoneDenied)))
        XCTAssertNil(state.hudResult.displayDuration)
        XCTAssertTrue(state.hudResult.dismissibleByEscape)
        state.cancelDictation()
        XCTAssertEqual(state.hudResult, .none)
        state.shutdown()
    }

    @MainActor
    func testDownloadingModelQueuesDictationAndTranscribesWhenFinished() async {
        var inserted: [String] = []
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "queued result" },
            insertText: { text, _, _, _, _ in inserted.append(text); return .inserted },
            sessionStore: temporaryStore()
        )
        state.overlayMode = .nearText
        state.provider = .local
        state.localModelID = "small"
        state.simulatedDownloadingModel = (id: "small", progress: 0.42)

        await runDictation(state)
        XCTAssertEqual(state.hudResult, .problem(.init(kind: .modelDownloading(progress: 0.42, model: "small"))))
        XCTAssertEqual(inserted, [])

        state.handleModelDownloadEnded(modelID: "small", completed: true)
        await state.waitForCompletion()
        XCTAssertEqual(inserted, ["queued result"])
        XCTAssertEqual(state.hudResult, .inserted(words: 2))
        state.shutdown()
    }

    @MainActor
    func testCancelWhileWaitingForModelPreventsAutomaticRecognition() async throws {
        let store = temporaryStore()
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in XCTFail("Cancelled recording resumed"); return "unexpected" },
            insertText: { _, _, _, _, _ in XCTFail("Cancelled recording inserted"); return .inserted },
            sessionStore: store)
        defer { state.shutdown() }
        state.simulatedDownloadingModel = ("base", 0.4)
        await runDictation(state)
        XCTAssertEqual(state.phase, .idle)
        state.cancelDictation()
        state.handleModelDownloadEnded(modelID: "base", completed: true)
        await state.waitForCompletion()
        XCTAssertEqual(state.phase, .idle)
        let rows = try await store.list()
        let saved = try XCTUnwrap(rows.first)
        XCTAssertEqual(saved.status, .cancelled)
        XCTAssertEqual(saved.audioBytes, 32000)
    }

    @MainActor
    func testShutdownPreservesWaitingRecordingWithoutResumingIt() async throws {
        let store = temporaryStore()
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in XCTFail("Recognition after shutdown"); return "unexpected" },
            sessionStore: store)
        state.simulatedDownloadingModel = ("base", 0.4)
        await runDictation(state)
        state.shutdown()
        state.handleModelDownloadEnded(modelID: "base", completed: true)
        await state.waitForCompletion()
        let rows = try await store.list()
        let saved = try XCTUnwrap(rows.first)
        XCTAssertEqual(saved.status, .interrupted)
        XCTAssertEqual(saved.audioBytes, 32000)
    }

    @MainActor
    func testExplicitRetryOfWaitingRecordingSupersedesAutomaticInsertion() async throws {
        let store = temporaryStore()
        var calls = 0
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in calls += 1; return "retry" },
            insertText: { _, _, _, _, _ in XCTFail("Manual retry auto-inserted"); return .inserted },
            sessionStore: store)
        defer { state.shutdown() }
        state.simulatedDownloadingModel = ("base", 0.4)
        await runDictation(state)
        let rows = try await store.list()
        state.retryDictation(try XCTUnwrap(rows.first))
        await state.waitForCompletion()
        state.handleModelDownloadEnded(modelID: "base", completed: true)
        await state.waitForCompletion()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(state.dictations.latest?.bestText, "retry")
    }

    @MainActor
    func testQueuedDictationIsNotInsertedIntoANewRecording() async {
        var inserted: [String] = []
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "queued result" },
            insertText: { text, _, _, _, _ in inserted.append(text); return .inserted },
            sessionStore: temporaryStore()
        )
        state.overlayMode = .nearText
        state.provider = .local
        state.localModelID = "small"
        state.simulatedDownloadingModel = (id: "small", progress: 0.42)

        await runDictation(state)
        state.startDictation()
        await state.waitForStartup()
        XCTAssertEqual(state.phase, .recording)

        state.handleModelDownloadEnded(modelID: "small", completed: true)
        XCTAssertEqual(state.phase, .recording)
        XCTAssertEqual(inserted, [])
        state.shutdown()
    }

    func testProblemTonesFollowReferenceDesign() {
        XCTAssertEqual(AppState.Problem(kind: .noSpeech(microphone: "Mic", quiet: false)).tone, .attention)
        XCTAssertEqual(AppState.Problem(kind: .microphoneDenied).tone, .attention)
        XCTAssertEqual(AppState.Problem(kind: .modelMissing(model: "small")).tone, .attention)
        XCTAssertEqual(AppState.Problem(kind: .modelDownloading(progress: 0.5, model: "small")).tone, .accent)
    }
}
