import XCTest
import Carbon
@testable import Frazia

final class PasteLastTests: XCTestCase {
    func testLatestIsTheNewestRecordWithTextWhateverItsStatus() {
        let old = savedRecord("old", at: 10)
        var failed = savedRecord("failed insertion", at: 20); failed.insertionCode = "requiresManualCopy"
        let empty = savedRecord("   ", at: 30)
        let none = savedRecord(nil, at: 40)
        XCTAssertEqual(DictationLibrary.latest(in: [old, failed, empty, none])?.text, "failed insertion")
        XCTAssertNil(DictationLibrary.latest(in: [empty, none]))
        var raw = savedRecord(nil, at: 50); raw.rawText = "raw only"
        XCTAssertEqual(DictationLibrary.latest(in: [old, raw])?.bestText, "raw only")
    }

    func testDefaultShortcutIsOffWhenItClashesWithAnotherFraziaShortcut() {
        XCTAssertEqual(Hotkey.migratedPasteLast(toggle: .toggleDefault, pushToTalk: nil), .pasteLastDefault)
        XCTAssertNil(Hotkey.migratedPasteLast(toggle: .pasteLastDefault, pushToTalk: nil))
        XCTAssertNil(Hotkey.migratedPasteLast(toggle: .toggleDefault, pushToTalk: .pasteLastDefault))
        XCTAssertEqual(Hotkey.pasteLastDefault.display, "⌥⇧V")
    }

    @MainActor
    func testDuplicateShortcutsAreReportedAndNotRegistered() {
        var registered: [UInt32] = []
        let manager = HotkeyManager(registerKey: { _, id, _ in registered.append(id.id); return noErr }, installHandler: false)
        let failures = manager.register(toggle: .toggleDefault, pushToTalk: nil, pasteLast: .toggleDefault)
        XCTAssertEqual(registered, [1]); XCTAssertEqual(failures.count, 1)
    }

    @MainActor
    func testPasteLastInsertsTheSameTextAgainAndCountsRepeats() async {
        var inserted: [String] = []
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "hello world" },
            insertText: { text, _, _, _, _ in inserted.append(text); return inserted.count == 1 ? .requiresManualCopy(.focusChanged) : .attemptedUnverified },
            sessionStore: temporaryStore())
        await runDictation(state)
        XCTAssertEqual(state.hudIsError, true)
        state.pasteLastDictation(); await state.waitForCompletion()
        state.pasteLastDictation(); await state.waitForCompletion()
        XCTAssertEqual(inserted, ["hello world", "hello world", "hello world"])
        XCTAssertEqual(state.phase, .idle)
        await state.dictations.refresh()
        let row = state.dictations.latest
        XCTAssertEqual(row?.repeatPastes, 2)
        XCTAssertEqual(row?.insertionOutcome, .attemptedUnverified)
        XCTAssertEqual(state.hudResult, .notice(InsertionOutcome.attemptedUnverified.shortMessage))
        state.shutdown()
    }

    @MainActor
    func testPasteLastIsIgnoredDuringADictationAndWithoutText() async {
        var calls = 0
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "text" }, insertText: { _, _, _, _, _ in calls += 1; return .attemptedUnverified },
            sessionStore: temporaryStore())
        state.pasteLastDictation()
        XCTAssertEqual(state.hudMessage, "No dictation to paste"); XCTAssertEqual(calls, 0)
        await runDictation(state)
        state.startDictation(); await state.waitForStartup()
        state.pasteLastDictation()
        XCTAssertEqual(state.phase, .recording); XCTAssertEqual(calls, 1)
        XCTAssertEqual(state.hudMessage, "Wait for the dictation to finish")
        state.cancelDictation(); state.shutdown()
    }
}
