import AppKit
import SwiftUI
import XCTest
@testable import Frazia

final class HUDPanelTests: XCTestCase {
    @MainActor
    func testGrowingAVisibleCapsuleKeepsTheWholeCardOnScreen() async throws {
        _ = NSApplication.shared
        let state = AppState(recorder: EpicRecorder(), systemIntegration: false)
        let screen = OverlayScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                   visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805))
        let hud = HUDPanel(state: state, screenProvider: { [screen] })
        defer { hud.panel.orderOut(nil); state.shutdown() }
        state.phase = .transcribing
        hud.beginSession(mode: .bottom)
        hud.show()
        hud.panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        state.hudResult = .needsAction(.init(reason: .notEditable, text: String(repeating: "Long dictation. ", count: 100)))
        hud.panel.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 400_000_000)
        // NSHostingView has already applied its fixed content size when the
        // geometry preference arrives. An equal size must still clamp position.
        hud.resize(to: hud.panel.frame.size)
        try await Task.sleep(nanoseconds: 250_000_000)
        let visible = screen.visibleFrame
        XCTAssertGreaterThan(hud.panel.frame.height, 120)
        XCTAssertTrue(visible.contains(hud.panel.frame), "Card frame: \(hud.panel.frame), screen: \(visible)")
        let host = try XCTUnwrap(hud.panel.contentView)
        XCTAssertEqual(host.frame.size, hud.panel.frame.size)
        XCTAssertFalse(host.needsPanelToBecomeKey)
        XCTAssertTrue(host.acceptsFirstMouse(for: nil))
        XCTAssertFalse(hud.panel.isKeyWindow)
    }

    @MainActor
    func testMaterialDoesNotInterceptMouseEvents() {
        let material = HUDMaterialView(frame: CGRect(x: 0, y: 0, width: 360, height: 200))
        XCTAssertNil(material.hitTest(CGPoint(x: 20, y: 20)))
        XCTAssertNil(material.hitTest(CGPoint(x: 250, y: 170)))
    }

    @MainActor
    func testCardButtonsHaveVisibleClickableFrames() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Requires a WindowServer session") }
        let state = AppState(recorder: EpicRecorder(), systemIntegration: false)
        state.hudResult = .needsAction(.init(reason: .notEditable, text: "One, two, three."))
        let hud = HUDPanel(state: state)
        defer { hud.panel.orderOut(nil); state.shutdown() }
        hud.beginSession(mode: .bottom)
        hud.show()
        try await Task.sleep(nanoseconds: 400_000_000)
        let host = try XCTUnwrap(hud.panel.contentView)
        let buttons = accessibilityButtons(in: host)
        XCTAssertEqual(buttons.count, 3)
        for button in buttons {
            let frame = hud.panel.convertFromScreen(button.accessibilityFrame())
            XCTAssertTrue(host.bounds.contains(frame), "Button is outside the content bounds: \(frame)")
            let hit = host.hitTest(CGPoint(x: frame.midX, y: frame.midY))
            XCTAssertNotNil(hit)
            XCTAssertFalse(hit is NSVisualEffectView, "The material background must not intercept button clicks")
        }
    }

    @MainActor
    private func accessibilityButtons(in element: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
        if element.accessibilityRole() == .button { return [element] }
        return (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
            .flatMap { accessibilityButtons(in: $0) }
    }
}
