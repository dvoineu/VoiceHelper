import XCTest
@testable import Frazia

final class OverlayPlacementTests: XCTestCase {
    private let size = CGSize(width: 170, height: 32)
    // Primary 1440×900 with a 25 pt menu bar and a 70 pt Dock.
    private let primary = OverlayScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                        visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805))
    private let left = OverlayScreen(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                     visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1055))
    private let above = OverlayScreen(frame: CGRect(x: 0, y: 900, width: 1920, height: 1080),
                                      visibleFrame: CGRect(x: 0, y: 900, width: 1920, height: 1055))

    func testAXRectsFlipAroundThePrimaryScreen() {
        let rect = OverlayPlacement.appKitRect(fromAX: CGRect(x: 100, y: 200, width: 2, height: 18), primaryHeight: 900)
        XCTAssertEqual(rect, CGRect(x: 100, y: 682, width: 2, height: 18))
        // A screen above the primary has negative AX y.
        let high = OverlayPlacement.appKitRect(fromAX: CGRect(x: 50, y: -500, width: 2, height: 20), primaryHeight: 900)
        XCTAssertEqual(high.minY, 1380)
    }

    func testCaretWithRoomBelowSitsUnderTheLine() {
        let caret = CGRect(x: 400, y: 500, width: 2, height: 18)
        let corner = OverlayPlacement.topLeft(for: .caret(caret), size: size, screens: [primary], fallback: nil)
        XCTAssertEqual(corner.y, 500 - OverlayPlacement.lineGap)
        XCTAssertEqual(corner.x, 400 - OverlayPlacement.caretLead)
    }

    func testCaretWithoutRoomBelowFlipsAboveTheLine() {
        let caret = CGRect(x: 400, y: 80, width: 2, height: 18)
        let corner = OverlayPlacement.topLeft(for: .caret(caret), size: size, screens: [primary], fallback: nil)
        XCTAssertEqual(corner.y, caret.maxY + OverlayPlacement.lineGap + size.height)
    }

    func testCaretNearScreenEdgesIsClamped() {
        let leftEdge = OverlayPlacement.topLeft(for: .caret(CGRect(x: 2, y: 500, width: 2, height: 18)), size: size, screens: [primary], fallback: nil)
        XCTAssertEqual(leftEdge.x, OverlayPlacement.edgeInset)
        let rightEdge = OverlayPlacement.topLeft(for: .caret(CGRect(x: 1430, y: 500, width: 2, height: 18)), size: size, screens: [primary], fallback: nil)
        XCTAssertEqual(rightEdge.x, 1440 - OverlayPlacement.edgeInset - size.width)
    }

    func testSecondMonitorLeftAndAboveUseTheirOwnFrames() {
        let screens = [primary, left, above]
        let caretLeft = OverlayPlacement.anchor(caretAX: CGRect(x: -1000, y: 300, width: 2, height: 18), fieldAX: nil, screens: screens)
        guard case .caret(let leftRect) = caretLeft else { return XCTFail("caret on the left monitor rejected") }
        let cornerLeft = OverlayPlacement.topLeft(for: caretLeft, size: size, screens: screens, fallback: nil)
        XCTAssertTrue(left.visibleFrame.contains(CGPoint(x: cornerLeft.x, y: cornerLeft.y - 1)))
        XCTAssertEqual(cornerLeft.y, leftRect.minY - OverlayPlacement.lineGap)

        let caretAbove = OverlayPlacement.anchor(caretAX: CGRect(x: 600, y: -400, width: 2, height: 18), fieldAX: nil, screens: screens)
        guard case .caret = caretAbove else { return XCTFail("caret on the upper monitor rejected") }
        let cornerAbove = OverlayPlacement.topLeft(for: caretAbove, size: size, screens: screens, fallback: nil)
        XCTAssertTrue(above.visibleFrame.contains(CGPoint(x: cornerAbove.x, y: cornerAbove.y - 1)))
    }

    func testInvalidCaretFallsBackToFieldThenScreen() {
        let field = CGRect(x: 100, y: 100, width: 300, height: 24)
        for bad in [CGRect(x: 100, y: 100, width: 0, height: 0),
                    CGRect(x: 100, y: 100, width: 400, height: 18),
                    CGRect(x: 9000, y: 100, width: 2, height: 18),
                    CGRect(x: 100, y: 100, width: 2, height: 260)] {
            XCTAssertEqual(OverlayPlacement.anchor(caretAX: bad, fieldAX: field, screens: [primary]).name, "field", "\(bad)")
        }
        XCTAssertEqual(OverlayPlacement.anchor(caretAX: nil, fieldAX: .zero, screens: [primary]).name, "screen")
        XCTAssertEqual(OverlayPlacement.anchor(caretAX: nil, fieldAX: nil, screens: []).name, "screen")
    }

    func testScreenAnchorIsCenteredAboveTheDock() {
        let corner = OverlayPlacement.topLeft(for: .screen(near: nil), size: size, screens: [primary, left], fallback: left)
        XCTAssertEqual(corner.x, left.visibleFrame.midX - size.width / 2)
        XCTAssertEqual(corner.y, left.visibleFrame.minY + OverlayPlacement.dockClearance + size.height)
    }

    func testTallFieldUsesItsVisibleBottom() {
        let editor = CGRect(x: 200, y: 40, width: 800, height: 700)
        let corner = OverlayPlacement.topLeft(for: .field(editor), size: size, screens: [primary], fallback: nil)
        XCTAssertEqual(corner.y, primary.visibleFrame.minY + OverlayPlacement.lineGap + size.height)
        XCTAssertGreaterThanOrEqual(corner.x, editor.minX)
    }

    func testShowOverlayMigratesToOverlayMode() {
        XCTAssertEqual(OverlayMode.migrated(stored: nil, legacyShowOverlay: false), .hidden)
        XCTAssertEqual(OverlayMode.migrated(stored: nil, legacyShowOverlay: true), .nearText)
        XCTAssertEqual(OverlayMode.migrated(stored: nil, legacyShowOverlay: nil), .nearText)
        XCTAssertEqual(OverlayMode.migrated(stored: "bottom", legacyShowOverlay: false), .bottom)
        XCTAssertEqual(OverlayMode.migrated(stored: "garbage", legacyShowOverlay: false), .hidden)
    }

    func testGrowingCapsuleIntoCardMovesItAboveTheBottomEdge() {
        let corner = OverlayPlacement.topLeft(for: .screen(near: nil), size: size, screens: [primary], fallback: nil)
        let card = OverlayPlacement.frame(topLeft: corner, size: CGSize(width: 360, height: 240), in: primary.visibleFrame)
        XCTAssertTrue(primary.visibleFrame.contains(card))
        XCTAssertEqual(card.minY, primary.visibleFrame.minY + OverlayPlacement.edgeInset)
    }

    func testResizePreservesCornerWhenThereIsRoom() {
        let corner = CGPoint(x: 400, y: 600)
        let card = OverlayPlacement.frame(topLeft: corner, size: CGSize(width: 360, height: 240), in: primary.visibleFrame)
        XCTAssertEqual(CGPoint(x: card.minX, y: card.maxY), corner)
    }

    func testResizeClampsBothAxesOnEachMonitor() {
        for screen in [primary, left, above] {
            for corner in [CGPoint(x: screen.frame.maxX - 20, y: screen.frame.minY + 40),
                           CGPoint(x: screen.frame.minX - 50, y: screen.frame.maxY + 50)] {
                let card = OverlayPlacement.frame(topLeft: corner, size: CGSize(width: 360, height: 240), in: screen.visibleFrame)
                XCTAssertTrue(screen.visibleFrame.contains(card), "\(card), screen: \(screen)")
            }
        }
    }

    func testRepeatedGrowthAndShrinkKeepTheUpdatedCornerOnScreen() {
        var corner = CGPoint(x: primary.visibleFrame.maxX - 170, y: primary.visibleFrame.minY + 100)
        for size in [CGSize(width: 360, height: 240), self.size, CGSize(width: 360, height: 300), self.size] {
            let frame = OverlayPlacement.frame(topLeft: corner, size: size, in: primary.visibleFrame)
            XCTAssertTrue(primary.visibleFrame.contains(frame))
            corner = CGPoint(x: frame.minX, y: frame.maxY)
        }
    }

    func testSessionFrameKeepsBottomModeCenteredAndAvoidsRatchetOnCaretAnchor() {
        let bottomCapsule = OverlayPlacement.sessionFrame(
            anchor: .screen(near: nil),
            anchorTopLeft: nil,
            size: CGSize(width: 180, height: 32),
            in: primary
        )
        let bottomCard = OverlayPlacement.sessionFrame(
            anchor: .screen(near: nil),
            anchorTopLeft: CGPoint(x: bottomCapsule.minX, y: bottomCapsule.maxY),
            size: CGSize(width: 360, height: 240),
            in: primary
        )
        XCTAssertEqual(bottomCapsule.midX, primary.visibleFrame.midX, accuracy: 0.5)
        XCTAssertEqual(bottomCard.midX, primary.visibleFrame.midX, accuracy: 0.5)
        XCTAssertTrue(primary.visibleFrame.contains(bottomCard))

        // Caret near bottom-right: capsule fits below caret, card clamps up & left,
        // and shrinking to "Copied" returns to the original caret anchor.
        let caret = CGRect(x: 1260, y: 130, width: 2, height: 18)
        let anchorCorner = OverlayPlacement.topLeft(for: .caret(caret), size: size, screens: [primary], fallback: nil)
        let clampedCard = OverlayPlacement.sessionFrame(
            anchor: .caret(caret),
            anchorTopLeft: anchorCorner,
            size: CGSize(width: 360, height: 240),
            in: primary
        )
        XCTAssertTrue(primary.visibleFrame.contains(clampedCard))
        XCTAssertEqual(clampedCard.minY, primary.visibleFrame.minY + OverlayPlacement.edgeInset)
        XCTAssertEqual(clampedCard.maxX, primary.visibleFrame.maxX - OverlayPlacement.edgeInset)

        let shrunkPill = OverlayPlacement.sessionFrame(
            anchor: .caret(caret),
            anchorTopLeft: anchorCorner,
            size: CGSize(width: 110, height: 32),
            in: primary
        )
        XCTAssertEqual(CGPoint(x: shrunkPill.minX, y: shrunkPill.maxY), anchorCorner)
    }
}
