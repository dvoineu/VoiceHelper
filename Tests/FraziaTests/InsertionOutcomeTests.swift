import XCTest
@testable import Frazia

final class InsertionOutcomeTests: XCTestCase {
    func testSuccessfulAndUnconfirmedPastesAreNotFailures() {
        XCTAssertFalse(InsertionOutcome.inserted.isFailure)
        XCTAssertFalse(InsertionOutcome.attemptedUnverified.isFailure)
    }

    func testManualCopyAndFailureOutcomesAreFailures() {
        XCTAssertTrue(InsertionOutcome.requiresManualCopy(.focusChanged).isFailure)
        XCTAssertTrue(InsertionOutcome.failed(.permissionDenied).isFailure)
        let progress = TypingProgress(sentUTF16: 3, totalUTF16: 10)
        XCTAssertTrue(InsertionOutcome.typingInterrupted(progress, .focusChanged).isFailure)
    }

    func testShortMessageIsTheReasonWithoutRecoveryInstructions() {
        XCTAssertEqual(InsertionOutcome.inserted.shortMessage, "Text inserted")
        XCTAssertEqual(InsertionOutcome.attemptedUnverified.shortMessage, "Insertion not confirmed")
        XCTAssertEqual(InsertionOutcome.requiresManualCopy(.notEditable).shortMessage, InsertionReason.notEditable.shortMessage)
        XCTAssertEqual(InsertionOutcome.failed(.secureField).shortMessage, InsertionReason.secureField.shortMessage)
        let progress = TypingProgress(sentUTF16: 3, totalUTF16: 10)
        XCTAssertEqual(InsertionOutcome.typingInterrupted(progress, .cancelled).shortMessage, InsertionReason.cancelled.shortMessage)
    }

    func testEveryReasonHasAShortSingleLineMessage() {
        let reasons: [InsertionReason] = [.focusChanged, .permissionDenied, .secureField, .notEditable, .unknownTarget,
                                          .eventCreation, .clipboardRead, .clipboardWrite, .previousPastePending, .cancelled]
        for reason in reasons {
            XCTAssertFalse(reason.shortMessage.isEmpty, reason.rawValue)
            XCTAssertFalse(reason.shortMessage.contains("\n"), reason.rawValue)
            XCTAssertLessThanOrEqual(reason.shortMessage.count, 48, "Too long for the overlay: \(reason.rawValue)")
            XCTAssertNotEqual(reason.shortMessage, reason.message, "\(reason.rawValue) must be shorter than the recovery text")
        }
    }
}
