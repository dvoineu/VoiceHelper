import XCTest
import AppKit
import ApplicationServices
@testable import Frazia

final class TargetRecoveryTests: XCTestCase {
    func testSecureInputOwnerIsClassifiedAgainstTheTarget() {
        XCTAssertEqual(TargetRecovery.secureInputOwner(enabled: false, ownerPID: 42, targetPID: 42), .off)
        XCTAssertEqual(TargetRecovery.secureInputOwner(enabled: true, ownerPID: 7, targetPID: 42), .otherApp)
        XCTAssertEqual(TargetRecovery.secureInputOwner(enabled: true, ownerPID: 42, targetPID: 42), .targetApp)
        XCTAssertEqual(TargetRecovery.secureInputOwner(enabled: true, ownerPID: nil, targetPID: 42), .unknown)
        XCTAssertEqual(TargetRecovery.secureInputOwner(enabled: true, ownerPID: 0, targetPID: 42), .unknown)
    }

    func testSecureInputHeldByAnotherAppDoesNotBlockInsertion() {
        // A password manager or a browser password field elsewhere turns on
        // the system-wide flag; Antigravity's own field is still deliverable.
        let policy = TargetRecovery.secureInputPolicy(.otherApp)
        XCTAssertFalse(policy.refuse)
        XCTAssertFalse(policy.requireCompleteTree)
    }

    func testSecureInputHeldByTargetDefersToItsAccessibilityTree() {
        // Antigravity keeps secure input on while its chat field is focused:
        // insertion proceeds unless the tree shows a focused password field.
        let policy = TargetRecovery.secureInputPolicy(.targetApp)
        XCTAssertFalse(policy.refuse)
        XCTAssertTrue(policy.requireCompleteTree)
    }

    func testCaretClickAvoidsTheOverlay() {
        let field = CGRect(x: 100, y: 800, width: 600, height: 40)
        XCTAssertEqual(TargetRecovery.clickPoint(in: field, avoiding: []), CGPoint(x: 400, y: 820))
        // The overlay capsule sits over the field's centre.
        let overlay = CGRect(x: 300, y: 790, width: 200, height: 60)
        let point = TargetRecovery.clickPoint(in: field, avoiding: [overlay])
        XCTAssertNotNil(point)
        XCTAssertTrue(field.contains(point!))
        XCTAssertFalse(overlay.contains(point!))
        XCTAssertNil(TargetRecovery.clickPoint(in: field, avoiding: [field.insetBy(dx: -10, dy: -10)]))
    }

    func testSecureInputWithUnknownOwnerStillRefuses() {
        XCTAssertTrue(TargetRecovery.secureInputPolicy(.unknown).refuse)
        XCTAssertFalse(TargetRecovery.secureInputPolicy(.off).refuse)
    }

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

    func testValidateFrontmostAppFallsBackToAppFrontmostWhenSystemQueryFails() {
        XCTAssertNil(TargetRecovery.validateFrontmostApp(targetPID: 42, systemFocusedPID: 42, appFrontmost: nil))
        XCTAssertEqual(TargetRecovery.validateFrontmostApp(targetPID: 42, systemFocusedPID: 99, appFrontmost: true), .focusChanged)
        XCTAssertNil(TargetRecovery.validateFrontmostApp(targetPID: 42, systemFocusedPID: nil, appFrontmost: true))
        XCTAssertEqual(TargetRecovery.validateFrontmostApp(targetPID: 42, systemFocusedPID: nil, appFrontmost: false), .focusChanged)
        XCTAssertEqual(TargetRecovery.validateFrontmostApp(targetPID: 42, systemFocusedPID: nil, appFrontmost: nil), .unknownTarget)
    }

    func testCanInferAllowsWebAreaWhenAppReportsNoFocusedElement() {
        // Strict recapture never infers.
        XCTAssertFalse(TargetRecovery.canInfer(recovery: false, hasFocusedElement: true, containerEditable: false, hasWebArea: true))
        XCTAssertFalse(TargetRecovery.canInfer(recovery: false, hasFocusedElement: false, containerEditable: false, hasWebArea: true))

        // Focused non-text container (ZCode AXWebArea): allowed only when container is not editable itself.
        XCTAssertTrue(TargetRecovery.canInfer(recovery: true, hasFocusedElement: true, containerEditable: false, hasWebArea: false))
        XCTAssertFalse(TargetRecovery.canInfer(recovery: true, hasFocusedElement: true, containerEditable: true, hasWebArea: true))

        // No focused element reported by app (Antigravity/Electron): allowed only when window contains AXWebArea.
        XCTAssertTrue(TargetRecovery.canInfer(recovery: true, hasFocusedElement: false, containerEditable: false, hasWebArea: true))
        XCTAssertFalse(TargetRecovery.canInfer(recovery: true, hasFocusedElement: false, containerEditable: false, hasWebArea: false))
    }

    func testAccessibilityActivationPollsUntilElectronTreeExpands() {
        // Electron on macOS 14+ delays ScreenReaderCompleteMode by 2.0s; at 250ms intervals
        // the tree populates on attempt 9 (2.25s).
        var activates = 0, waits = 0, polls = 0
        let count = TargetRecovery.collectWithAccessibilityActivation(
            enableAccessibility: true,
            collect: { () -> Int in
                polls += 1
                return waits >= 9 ? 1 : 0
            },
            isEmpty: { $0 == 0 },
            activate: { activates += 1 },
            wait: { waits += 1 }
        )
        XCTAssertEqual(count, 1)
        XCTAssertEqual(activates, 1)
        XCTAssertEqual(waits, 9)
        XCTAssertEqual(polls, 10)
    }

    func testAccessibilityActivationSkipsWhenAlreadyPopulatedOrInStrictMode() {
        var activates = 0, waits = 0
        let populated = TargetRecovery.collectWithAccessibilityActivation(
            enableAccessibility: true,
            collect: { 1 },
            isEmpty: { $0 == 0 },
            activate: { activates += 1 },
            wait: { waits += 1 }
        )
        XCTAssertEqual(populated, 1)
        XCTAssertEqual(activates, 0)
        XCTAssertEqual(waits, 0)

        let strictEmpty = TargetRecovery.collectWithAccessibilityActivation(
            enableAccessibility: false,
            collect: { 0 },
            isEmpty: { $0 == 0 },
            activate: { activates += 1 },
            wait: { waits += 1 }
        )
        XCTAssertEqual(strictEmpty, 0)
        XCTAssertEqual(activates, 0)
        XCTAssertEqual(waits, 0)
    }

    func testRevokedRecoveryDoesNotWalkTreeAgainAfterActivationWait() {
        var active = true
        var polls = 0
        _ = TargetRecovery.collectWithAccessibilityActivation(
            enableAccessibility: true, isActive: { active },
            collect: { polls += 1; return 0 }, isEmpty: { $0 == 0 },
            activate: {}, wait: { active = false }
        )
        XCTAssertEqual(polls, 1)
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
        }, replace: { _, _, _ in .accepted }, verify: { _, _, _ in false },
              preparePaste: { _ in { self.pastes += 1 } }, postUnicode: { _, _ in })
    }
}
