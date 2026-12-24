import XCTest
import AppKit
import ApplicationServices
@testable import Frazia

final class ClipboardTrustTests: XCTestCase {
    func testTrustNeedsThreeConfirmedAndNoUnconfirmedPastes() {
        var trust = PasteTrust()
        XCTAssertFalse(trust.isTrusted("com.apple.Notes"))
        for _ in 0..<2 { trust.record("com.apple.Notes", confirmed: true) }
        XCTAssertFalse(trust.isTrusted("com.apple.Notes"))
        trust.record("com.apple.Notes", confirmed: true)
        XCTAssertTrue(trust.isTrusted("com.apple.Notes"))
        trust.record("com.apple.Notes", confirmed: false)
        XCTAssertFalse(trust.isTrusted("com.apple.Notes"))
        trust.record(nil, confirmed: true)
        XCTAssertFalse(trust.isTrusted(nil))
    }

    @MainActor
    private func paste(_ text: String, trusted: Bool, board: NSPasteboard, owner: ClipboardRestoration) async throws -> InsertionOutcome {
        let element = AXUIElementCreateApplication(21)
        let target = InsertionTarget(pid: 21, bundleID: "test.trusted", element: element, window: nil,
            selection: NSRange(location: 0, length: 0), editable: true, secure: false, axWritable: false)
        let client = InsertionClient(capture: { .target(target) }, replace: { _, _, _ in .uncertain },
            verify: { _, _, _ in false }, preparePaste: { _ in {} }, postUnicode: { _, _ in })
        let ledger = PasteTrustLedger(defaults: nil)
        if trusted { for _ in 0..<3 { ledger.record("test.trusted", confirmed: true) } }
        return try await TextInjector.insert(text, method: .paste, restoreClipboard: true, target: .target(target),
            client: client, pasteboard: board, clipboard: owner, trust: ledger, trustedRestoreDelay: 0.05)
    }

    @MainActor
    func testTrustedAppGetsItsClipboardBackAfterTheDelay() async throws {
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        board.clearContents(); board.setString("mine", forType: .string)
        let owner = ClipboardRestoration()
        let outcome = try await paste("dictated", trusted: true, board: board, owner: owner)
        XCTAssertEqual(outcome, .attemptedUnverified)
        XCTAssertEqual(board.string(forType: .string), "dictated")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(board.string(forType: .string), "mine")
        XCTAssertFalse(owner.hasPending)
    }

    @MainActor
    func testUserCopyBeforeTheDelayIsNeverOverwritten() async throws {
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        board.clearContents(); board.setString("mine", forType: .string)
        let owner = ClipboardRestoration()
        _ = try await paste("dictated", trusted: true, board: board, owner: owner)
        board.clearContents(); board.setString("copied by user", forType: .string)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(board.string(forType: .string), "copied by user")
        XCTAssertFalse(owner.hasPending)
    }

    @MainActor
    func testUntrustedAppKeepsTheClipboardPending() async throws {
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        board.clearContents(); board.setString("mine", forType: .string)
        let owner = ClipboardRestoration()
        _ = try await paste("dictated", trusted: false, board: board, owner: owner)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(board.string(forType: .string), "dictated")
        XCTAssertTrue(owner.hasPending)
    }
}
