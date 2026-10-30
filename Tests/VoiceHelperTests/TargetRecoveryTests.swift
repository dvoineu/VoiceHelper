import XCTest
import AppKit
import ApplicationServices
@testable import VoiceHelper

final class TargetRecoveryTests: XCTestCase {
    func testFocusedFieldWinsOverSeveralCandidates() {
        XCTAssertEqual(TargetRecovery.decide(focused: 1, candidates: 4), .focusedTarget)
    }

    func testSingleCandidateIsChosenOnlyWithoutFocus() {
        XCTAssertEqual(TargetRecovery.decide(focused: 0, candidates: 1), .onlyCandidate)
    }

    func testEmptyAmbiguousOrMultipleFocusRefuses() {
        XCTAssertEqual(TargetRecovery.decide(focused: 0, candidates: 0), .refuse)
        XCTAssertEqual(TargetRecovery.decide(focused: 0, candidates: 2), .refuse)
        XCTAssertEqual(TargetRecovery.decide(focused: 2, candidates: 2), .refuse)
        XCTAssertEqual(TargetRecovery.decide(focused: 3, candidates: 1), .refuse)
    }

    func testFocusedTextFieldIsDeliverableWithoutEditableSignals() {
        // Terminal.app: AXTextArea in focus, no editable signals at all.
        XCTAssertTrue(TargetRecovery.deliverable(role: "AXTextArea", enabled: true))
        XCTAssertTrue(TargetRecovery.deliverable(role: "AXTextField", enabled: true))
        XCTAssertFalse(TargetRecovery.deliverable(role: "AXTextArea", enabled: false))
        XCTAssertFalse(TargetRecovery.deliverable(role: "AXGroup", enabled: true))
        XCTAssertFalse(TargetRecovery.deliverable(role: nil, enabled: true))
    }

    func testInferenceNeedsExplicitEditableSignals() {
        XCTAssertTrue(TargetRecovery.inferable(role: "AXTextArea", enabled: true, editable: true))
        XCTAssertFalse(TargetRecovery.inferable(role: "AXTextArea", enabled: true, editable: false))
        XCTAssertFalse(TargetRecovery.inferable(role: "AXGroup", enabled: true, editable: true))
        XCTAssertFalse(TargetRecovery.inferable(role: "AXTextArea", enabled: false, editable: true))
    }

    func testInferredFlagIsNotPartOfFieldIdentity() {
        let element = AXUIElementCreateApplication(11)
        let focused = InsertionTarget(pid: 11, bundleID: "dev.zcode.app", element: element, window: nil,
                                      selection: NSRange(location: 4, length: 0), editable: true, secure: false,
                                      axWritable: true, inferred: false)
        var inferred = focused
        inferred.inferred = true
        XCTAssertTrue(focused.sameField(inferred))
        XCTAssertTrue(focused.matches(inferred))
    }

    @MainActor
    func testStrictRecaptureRefusesWhenTheFieldChanged() async throws {
        let f = RecaptureFixture()
        f.strict = .manual(.focusChanged)
        let result = try await TextInjector.insert("text", method: .paste, restoreClipboard: true,
            target: .target(f.target()), client: f.client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(result, .requiresManualCopy(.focusChanged))
        XCTAssertEqual(f.strictCalls, 1)
        XCTAssertEqual(f.pastes, 0)
    }

    @MainActor
    func testStrictRecaptureRefusesWhenTheCaretMoved() async throws {
        let f = RecaptureFixture()
        var moved = f.target()
        moved = InsertionTarget(pid: moved.pid, bundleID: moved.bundleID, element: moved.element, window: moved.window,
                                selection: NSRange(location: 9, length: 0), editable: true, secure: false,
                                axWritable: true, inferred: true)
        f.strict = .target(moved)
        let result = try await TextInjector.insert("text", method: .paste, restoreClipboard: true,
            target: .target(f.target()), client: f.client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(result, .requiresManualCopy(.focusChanged))
        XCTAssertEqual(f.pastes, 0)
    }

    @MainActor
    func testInferredTargetDeliversAfterStrictRecaptureConfirms() async throws {
        let f = RecaptureFixture()
        f.strict = .target(f.target(inferred: true))
        let result = try await TextInjector.insert("text", method: .paste, restoreClipboard: true,
            target: .target(f.target(inferred: true)), client: f.client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(result, .attemptedUnverified)
        XCTAssertEqual(f.pastes, 1)
    }

    @MainActor
    func testWithoutExplicitRecaptureTheCaptureClosureStillValidates() async throws {
        let f = RecaptureFixture()
        var client = f.client
        client.recapture = nil
        let result = try await TextInjector.insert("text", method: .paste, restoreClipboard: true,
            target: .target(f.target()), client: client, pasteboard: f.board, clipboard: f.owner)
        XCTAssertEqual(result, .attemptedUnverified)
        XCTAssertEqual(f.strictCalls, 0)
        XCTAssertEqual(f.pastes, 1)
    }
}

@MainActor
private final class RecaptureFixture {
    let element = AXUIElementCreateApplication(11)
    let board = NSPasteboard.withUniqueName()
    let owner = ClipboardRestoration()
    var strict: InsertionDestination?
    var strictCalls = 0, pastes = 0
    init() { board.setString("original", forType: .string) }
    deinit { board.releaseGlobally() }

    func target(inferred: Bool = false) -> InsertionTarget {
        .init(pid: 11, bundleID: "test.editor", element: element, window: nil,
              selection: NSRange(location: 3, length: 0), editable: true, secure: false,
              axWritable: true, inferred: inferred)
    }

    var client: InsertionClient {
        .init(capture: { .target(self.target()) },
              recapture: {
            self.strictCalls += 1
            return self.strict ?? .target(self.target())
        }, replace: { _, _, _ in true }, verify: { _, _, _ in false },
              preparePaste: { _ in { self.pastes += 1 } }, postUnicode: { _, _ in })
    }
}
