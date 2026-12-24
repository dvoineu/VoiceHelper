import XCTest
import AppKit
import ApplicationServices
@testable import Frazia

final class InsertionSafetyTests: XCTestCase {
    @MainActor
    func testRevokedConsentStopsQueuedDocumentRead() async throws {
        let f = InsertionFixture(), gate = InsertionGate(), consent = SessionLease()
        var reads = 0
        var client = f.client
        client.verify = { _, _, lease in
            await gate.wait()
            return (try? lease.withActive { reads += 1; return true }) ?? false
        }
        let task = Task { @MainActor in
            try await TextInjector.insert("private range", method: .accessibility, restoreClipboard: true,
                target: .target(f.target()), verify: true, verificationLease: consent,
                client: client, pasteboard: f.board, clipboard: f.owner)
        }
        while !gate.waiting { await Task.yield() }
        consent.cancel(); gate.resume()
        let result = try await task.value
        XCTAssertEqual(result, .attemptedUnverified); XCTAssertEqual(reads, 0)
    }

    @MainActor
    func testTurningVerificationOffDuringRecognitionRevokesCapturedSetting() async throws {
        let gate = InsertionGate()
        var allowed: Bool?
        let state = AppState(recorder: InsertionRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in await gate.wait(); return "text" },
            insertText: { _, _, _, _, verify in allowed = verify; return .attemptedUnverified })
        state.verifyInsertedText = true
        state.startDictation(); await state.waitForStartup(); state.finishDictation()
        while !gate.waiting { await Task.yield() }
        state.verifyInsertedText = false; gate.resume()
        await state.waitForCompletion()
        XCTAssertEqual(allowed, false); state.shutdown()
    }
    @MainActor
    func testInvalidAXRangeCannotMutateOrOverflow() async throws {
        for range in [NSRange(location: NSNotFound, length: 0), NSRange(location: Int.max - 3, length: 0)] {
            let f = InsertionFixture()
            let original = f.target(range: range); f.current = .target(original)
            let result = try await TextInjector.insert("overflow", method: .accessibility, restoreClipboard: true,
                target: .target(original), client: f.client, pasteboard: f.board, clipboard: f.owner)
            XCTAssertEqual(result, .requiresManualCopy(.unknownTarget)); XCTAssertEqual(f.axWrites, 0)
        }
    }

    @MainActor
    func testVerificationNeverRequestsAnOversizedDocumentRange() async throws {
        let f = InsertionFixture(); f.verified = true
        let result = try await f.insert(String(repeating: "a", count: 32769), verify: true)
        XCTAssertEqual(result, .attemptedUnverified); XCTAssertEqual(f.reads, 0)
    }
    @MainActor
    func testRevokedInsertionCannotMutateAfterQueuedAXWorkResumes() async throws {
        let f = InsertionFixture()
        let gate = InsertionGate()
        var changed = false
        var client = f.client
        client.replace = { _, _, lease in
            await gate.wait()
            return (try? lease.withActive { changed = true; return AXWriteResult.accepted }) ?? .refused(.cancelled)
        }
        let task = Task { @MainActor in
            try await TextInjector.insert("cancelled", method: .accessibility, restoreClipboard: true,
                target: .target(f.target()), client: client, pasteboard: f.board, clipboard: f.owner)
        }
        while !gate.waiting { await Task.yield() }
        task.cancel(); gate.resume()
        do { _ = try await task.value; XCTFail("Cancellation lost") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(changed); XCTAssertEqual(f.pastes, 0)
    }

    @MainActor
    func testPreparedClipboardCannotOverwriteNewCopyDuringFocusRecheck() async throws {
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        board.setString("old", forType: .string)
        let snapshot = try await PasteboardSnapshot.capture(pasteboard: board)
        board.clearContents(); board.setString("new user copy", forType: .string)
        XCTAssertThrowsError(try ClipboardWriter.copy("dictation", to: board, snapshot: snapshot))
        XCTAssertEqual(board.string(forType: .string), "new user copy")
    }

    @MainActor
    func testEveryInsertionOutcomeKeepsCopyableTranscriptAfterRestart() async throws {
        for outcome in [InsertionOutcome.inserted, .attemptedUnverified, .requiresManualCopy(.permissionDenied), .failed(.eventCreation)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh9-outcome-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
            let state = AppState(recorder: InsertionRecorder(), requestMicrophone: { true }, systemIntegration: false,
                recognize: { _, _ in "copyable result" }, insertText: { _, _, _, _, _ in outcome }, sessionStore: store)
            state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
            let rows = try await SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey()).list()
            XCTAssertEqual(rows.first?.text, "copyable result"); XCTAssertEqual(rows.first?.insertionOutcome, outcome)
            XCTAssertFalse(state.hudMessage.contains("✓")); state.shutdown()
        }
    }
    @MainActor
    func testClipboardWriteFailureRestoresOriginalAndPreservesAConcurrentCopy() throws {
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        XCTAssertThrowsError(try ClipboardWriter.copy("dictation", to: board, write: { _ in false }))
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertThrowsError(try ClipboardWriter.copy("dictation", to: board, write: { _ in
            board.clearContents(); board.setString("new user copy", forType: .string); return false
        }))
        XCTAssertEqual(board.string(forType: .string), "new user copy")
        XCTAssertThrowsError(try ClipboardWriter.copy("dictation", to: board, write: { items in
            _ = board.writeObjects(items)
            board.clearContents(); board.setString("copy after successful write", forType: .string)
            return true
        }))
        XCTAssertEqual(board.string(forType: .string), "copy after successful write")
    }

    @MainActor
    func testFailedRestoreRetainsSnapshotForRetryWithoutOverwritingNewCopy() throws {
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        var fail = true
        let owner = ClipboardRestoration(write: { items, board in fail ? false : board.writeObjects(items) })
        board.setString("original", forType: .string)
        let original = try PasteboardSnapshot(pasteboard: board)
        board.clearContents(); board.setString("dictation", forType: .string)
        owner.hold(original, pasteboard: board, changeCount: board.changeCount)
        XCTAssertFalse(owner.restorePending()); XCTAssertTrue(owner.hasPending)
        fail = false; XCTAssertTrue(owner.restorePending())
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    @MainActor
    func testUnconfirmedPastesChainAndKeepTheOriginalClipboard() async throws {
        let f = InsertionFixture(writable: false)
        let first = try await TextInjector.insert("first", method: .paste, restoreClipboard: false, target: .target(f.target()), verify: true,
            client: f.client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(first, .attemptedUnverified)
        let second = try await TextInjector.insert("second", method: .paste, restoreClipboard: false, target: .target(f.target()), verify: true,
            client: f.client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(second, .attemptedUnverified)
        XCTAssertEqual(f.board.string(forType: .string), "second"); XCTAssertEqual(f.pastes, 2)
        XCTAssertTrue(f.owner.restorePending())
        XCTAssertEqual(f.board.string(forType: .string), "original")
    }

    @MainActor
    func testPendingPasteOnAnotherPasteboardStillBlocks() async throws {
        let f = InsertionFixture(writable: false), other = NSPasteboard.withUniqueName(); defer { other.releaseGlobally() }
        other.setString("other", forType: .string)
        _ = try await f.insert("first")
        let blocked = try await TextInjector.insert("second", method: .paste, restoreClipboard: true, target: .target(f.target()),
            client: f.client, pasteboard: other, clipboard: f.owner)
        XCTAssertEqual(blocked, .requiresManualCopy(.previousPastePending)); XCTAssertEqual(f.pastes, 1)
    }

    @MainActor
    func testTerminalSelectionDriftDoesNotRefuseTheSameField() async throws {
        let f = InsertionFixture(writable: false)
        var original = f.target(); original.caretTracked = false
        var drifted = f.target(range: NSRange(location: 40, length: 0)); drifted.caretTracked = false
        f.current = .target(drifted); f.verified = true
        let outcome = try await TextInjector.insert("ls", method: .paste, restoreClipboard: true, target: .target(original), verify: true,
            client: f.client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(outcome, .attemptedUnverified); XCTAssertEqual(f.pastes, 1); XCTAssertEqual(f.reads, 0)
        f.current = .target(f.target(element: AXUIElementCreateApplication(20)))
        let moved = try await TextInjector.insert("ls", method: .paste, restoreClipboard: true, target: .target(original),
            client: f.client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(moved, .requiresManualCopy(.focusChanged)); XCTAssertEqual(f.pastes, 1)
    }
    @MainActor
    func testChangedAppFieldAndCaretNeverReceiveTextOrClipboard() async throws {
        for change in ["app", "field", "caret", "secure", "permission", "document", "readonly"] {
            let f = InsertionFixture()
            switch change {
            case "app": f.current = .target(f.target(pid: 19))
            case "field": f.current = .target(f.target(element: AXUIElementCreateApplication(20)))
            case "caret": f.current = .target(f.target(range: NSRange(location: 4, length: 0)))
            case "secure": f.current = .target(f.target(secure: true))
            case "permission": f.current = .manual(.permissionDenied)
            case "document": var changed = f.target(); changed.documentContext = "file:///another-document"; f.current = .target(changed)
            default: f.current = .target(f.target(editable: false))
            }
            let result = try await f.insert("private result")
            if case .requiresManualCopy = result {} else { XCTFail("Unsafe target accepted: \(change)") }
            XCTAssertTrue(f.typed.isEmpty); XCTAssertEqual(f.axWrites, 0); XCTAssertEqual(f.pastes, 0)
            XCTAssertEqual(f.board.string(forType: .string), "original")
        }
    }

    @MainActor
    func testAXSuccessWithoutConsentNeverReadsOrReportsVerified() async throws {
        let f = InsertionFixture()
        let outcome = try await f.insert("Привет 🙂")
        XCTAssertEqual(outcome, .attemptedUnverified)
        XCTAssertEqual(f.axWrites, 1); XCTAssertEqual(f.reads, 0); XCTAssertEqual(f.pastes, 0)
        XCTAssertEqual(f.board.string(forType: .string), "original")
    }

    @MainActor
    func testAXRefusalSurvivesVoiceSubmissionWithoutRetryOrVerification() async {
        let f = InsertionFixture()
        f.axResult = AXWriteResult(.attributeUnsupported)
        f.verified = true
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "Буду в пять. Отправь." }, insertionClient: f.client,
            captureInsertionTarget: { f.current }, sessionStore: temporaryStore(),
            pressReturn: { _ in XCTFail("Refused write sent Return"); return true })
        defer { state.shutdown() }
        state.insertMethod = .accessibility
        state.insertionReliability = .strict
        state.overlayMode = .nearText
        await runDictation(state)
        XCTAssertEqual(f.axWrites, 1)
        XCTAssertEqual(f.reads, 0)
        XCTAssertEqual(f.pastes, 0)
        XCTAssertEqual(state.hudResult.needsAction?.reason, .notEditable)
        XCTAssertEqual(state.dictations.latest?.bestText, "Буду в пять.")
        XCTAssertEqual(state.dictations.latest?.historyStatus, .notInserted)
    }

    @MainActor
    func testUncertainAXWriteNeverTriggersSecondPaste() async throws {
        let f = InsertionFixture(); f.axResult = AXWriteResult(.cannotComplete)
        let outcome = try await f.insert("text")
        XCTAssertEqual(outcome, .attemptedUnverified); XCTAssertEqual(f.axWrites, 1); XCTAssertEqual(f.pastes, 0)
    }

    @MainActor
    func testExplicitVerificationConfirmsOnlyExpectedText() async throws {
        let f = InsertionFixture(); f.verified = true
        let outcome = try await f.insert("Привет 🙂", verify: true)
        XCTAssertEqual(outcome, .inserted); XCTAssertEqual(f.readTexts, ["Привет 🙂"])
    }

    @MainActor
    func testPasteWithoutVerificationConsentIsUnverifiedAndNeverReadsText() async throws {
        let f = InsertionFixture(writable: false)
        let outcome = try await f.insert("text")
        XCTAssertEqual(outcome, .attemptedUnverified)
        XCTAssertEqual(f.reads, 0); XCTAssertEqual(f.pastes, 1)
    }

    @MainActor
    func testEventCreationFailureCannotChangeClipboardOrPostPartialShortcut() async throws {
        let f = InsertionFixture(writable: false); f.failEvents = true
        let outcome = try await f.insert("text", verify: true)
        XCTAssertEqual(outcome, .failed(.eventCreation)); XCTAssertEqual(f.pastes, 0)
        XCTAssertEqual(f.board.string(forType: .string), "original")
    }

    @MainActor
    func testDelayedPasteKeepsTranscriptUntilExplicitRestoreAndPreservesNewCopy() async throws {
        let f = InsertionFixture(writable: false)
        let outcome = try await f.insert("delayed text", verify: true)
        XCTAssertEqual(outcome, .attemptedUnverified)
        try await Task.sleep(nanoseconds: 850_000_000)
        XCTAssertEqual(f.board.string(forType: .string), "delayed text", "No 750ms early restoration")
        XCTAssertTrue(f.owner.hasPending)
        let chained = try await f.insert("second transcript", verify: true)
        XCTAssertEqual(chained, .attemptedUnverified); XCTAssertEqual(f.pastes, 2)
        f.board.clearContents(); f.board.setString("new user copy", forType: .string)
        f.owner.restorePending()
        XCTAssertEqual(f.board.string(forType: .string), "new user copy")
    }

    @MainActor
    func testVerifiedPasteRestoresAllOriginalRepresentations() async throws {
        let f = InsertionFixture(writable: false); f.verified = true
        let rtf = Data("{\\rtf1\\ansi original}".utf8)
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/AppIcon.png")
        let png = try Data(contentsOf: path)
        let rich = NSPasteboardItem(); rich.setString("original", forType: .string); rich.setData(rtf, forType: .rtf)
        let image = NSPasteboardItem(); image.setData(png, forType: .png)
        f.board.clearContents(); f.board.writeObjects([rich, image])
        let outcome = try await f.insert("text", verify: true)
        XCTAssertEqual(outcome, .inserted); XCTAssertFalse(f.owner.hasPending)
        XCTAssertEqual(f.board.pasteboardItems?.count, 2)
        XCTAssertEqual(f.board.pasteboardItems?[0].data(forType: .rtf), rtf)
        XCTAssertEqual(f.board.pasteboardItems?[1].data(forType: .png), png)
    }

    @MainActor
    func testCaretMovementCannotRestoreAnUnverifiedPaste() async throws {
        let f = InsertionFixture(writable: false)
        var client = f.client
        client.preparePaste = { _ in
            return { f.pastes += 1; f.current = .target(f.target(range: NSRange(location: 12, length: 0))) }
        }
        let outcome = try await TextInjector.insert("Привет 🙂", method: .paste, restoreClipboard: true,
            target: .target(f.target()), client: client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(outcome, .attemptedUnverified); XCTAssertEqual(f.reads, 0)
        XCTAssertEqual(f.board.string(forType: .string), "Привет 🙂"); XCTAssertTrue(f.owner.hasPending)
    }

    @MainActor
    func testTypingUsesOriginalPIDAndPreservesUnicodeAcrossChunks() async throws {
        let f = InsertionFixture()
        let text = String(repeating: "Привет 🙂 é!", count: 8)
        let outcome = try await f.insert(text, method: .type)
        XCTAssertEqual(outcome, .attemptedUnverified)
        XCTAssertEqual(String(decoding: f.typed.flatMap { $0 }, as: UTF16.self), text)
        XCTAssertTrue(f.postPIDs.allSatisfy { $0 == 11 })
        for units in f.typed { XCTAssertFalse((0xD800...0xDBFF).contains(units.last!)); XCTAssertFalse((0xDC00...0xDFFF).contains(units.first!)) }
    }

    @MainActor
    func testFocusChangeAfterFirstTypingChunkStopsRemainingText() async throws {
        let f = InsertionFixture(); f.changeAfterChunk = true
        let outcome = try await f.insert(String(repeating: "text", count: 30), method: .type)
        XCTAssertEqual(outcome, .typingInterrupted(.init(sentUTF16: 24, totalUTF16: 120), .focusChanged))
        XCTAssertEqual(f.typed.count, 1)
    }
    @MainActor
    func testEventDispatchCannotReportConfirmedSuccess() async throws {
        let store = SessionStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("vh-insertion-\(UUID())"))
        let state = AppState(recorder: InsertionRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "Привет 🙂" }, insertText: { _, _, _, _, _ in .attemptedUnverified }, sessionStore: store)
        state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
        XCTAssertFalse(state.hudMessage.contains("✓"), "Sending an event cannot prove delivery")
        await state.dictations.refresh()
        XCTAssertEqual(state.dictations.records.first?.text, "Привет 🙂")
        state.shutdown()
    }
}

@MainActor private final class InsertionGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func resume() { let c = continuation; continuation = nil; c?.resume() }
}

@MainActor
private final class InsertionFixture {
    let element = AXUIElementCreateApplication(11)
    let board = NSPasteboard.withUniqueName()
    let owner = ClipboardRestoration()
    let writable: Bool
    var current: InsertionDestination!
    var axWrites = 0, pastes = 0, reads = 0
    var axResult = AXWriteResult.accepted
    var verified = false, failEvents = false, changeAfterChunk = false
    var typed: [[UniChar]] = [], postPIDs: [pid_t] = [], readTexts: [String] = []
    init(writable: Bool = true) {
        self.writable = writable
        current = .target(target()); board.setString("original", forType: .string)
    }
    deinit { board.releaseGlobally() }
    func target(pid: pid_t = 11, element: AXUIElement? = nil, range: NSRange = NSRange(location: 3, length: 0), secure: Bool = false, editable: Bool = true) -> InsertionTarget {
        .init(pid: pid, bundleID: "test.editor", element: element ?? self.element, window: nil,
              selection: range, editable: editable, secure: secure, axWritable: writable)
    }
    var client: InsertionClient {
        .init(capture: { self.current }, replace: { target, text, _ in self.axWrites += 1; return self.axResult },
              verify: { _, text, _ in self.reads += 1; self.readTexts.append(text); return self.verified },
              preparePaste: { pid in
            if self.failEvents { throw TextInjector.InjectionError.eventCreation }
            return { self.pastes += 1; self.postPIDs.append(pid) }
        }, postUnicode: { units, pid in
            if self.failEvents { throw TextInjector.InjectionError.eventCreation }
            self.typed.append(units); self.postPIDs.append(pid)
            if self.changeAfterChunk { self.current = .target(self.target(pid: 19)) }
            else if case .target(let current) = self.current {
                self.current = .target(self.target(range: NSRange(location: current.selection!.location + units.count, length: 0)))
            }
        })
    }
    func insert(_ text: String, method: TextInjector.Method? = nil, verify: Bool = false) async throws -> InsertionOutcome {
        try await TextInjector.insert(text, method: method ?? (writable ? .accessibility : .paste), restoreClipboard: true,
            target: .target(target()), verify: verify, client: client, pasteboard: board, clipboard: owner)
    }
}

private final class InsertionRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    func start() throws {}
    func stop() -> AudioRecorder.Recording { .init(samples: [Float](repeating: 0.1, count: 5000), duration: 0.3125) }
    func cancel() {}
}
