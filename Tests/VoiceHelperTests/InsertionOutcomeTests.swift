import XCTest
@testable import VoiceHelper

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
}
