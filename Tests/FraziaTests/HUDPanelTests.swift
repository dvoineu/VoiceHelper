import AppKit
import Carbon
import SwiftUI
import XCTest
@testable import Frazia

final class HUDPanelTests: XCTestCase {
    @MainActor
    func testGrowingAVisibleCapsuleAutomaticallyKeepsCardCenteredAndOnScreen() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Requires a WindowServer session") }
        let state = AppState(recorder: EpicRecorder(), systemIntegration: false)
        let screen = OverlayScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                   visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805))
        let hud = HUDPanel(state: state, screenProvider: { [screen] })
        defer { hud.panel.orderOut(nil); state.shutdown() }

        state.phase = .transcribing
        hud.beginSession(mode: .bottom)
        hud.show()
        try await settleHUD()

        let capsuleFrame = hud.panel.frame
        XCTAssertTrue(screen.visibleFrame.contains(capsuleFrame), "Capsule frame: \(capsuleFrame)")
        XCTAssertEqual(capsuleFrame.midX, screen.visibleFrame.midX, accuracy: 1)

        // Mutate state only — no manual hud.resize(...) call.
        state.hudResult = .needsAction(.init(reason: .notEditable, text: String(repeating: "Long dictation. ", count: 100)))
        try await settleHUD()

        let visible = screen.visibleFrame
        XCTAssertGreaterThan(hud.panel.frame.height, 120)
        XCTAssertTrue(visible.contains(hud.panel.frame), "Card frame: \(hud.panel.frame), screen: \(visible)")
        XCTAssertEqual(hud.panel.frame.midX, visible.midX, accuracy: 1, "Bottom mode card must stay horizontally centered")

        let host = try XCTUnwrap(hud.panel.contentView)
        XCTAssertEqual(host.frame.size, hud.panel.frame.size)
        XCTAssertFalse(host.needsPanelToBecomeKey)
        XCTAssertTrue(host.acceptsFirstMouse(for: nil))
        XCTAssertFalse(hud.panel.isKeyWindow)

        // Shrinking back to "Copied" returns cleanly to dockClearance above the Dock.
        state.hudResult = .copied(noField: false)
        try await settleHUD()
        XCTAssertTrue(visible.contains(hud.panel.frame))
        XCTAssertEqual(hud.panel.frame.minY, visible.minY + OverlayPlacement.dockClearance, accuracy: 1)
    }

    @MainActor
    func testNearTextCornersMultiMonitorSeamHideResetAndMonitorSwitchAlwaysStayInsideVisibleFrame() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Requires a WindowServer session") }
        let state = AppState(recorder: EpicRecorder(), systemIntegration: false)
        // Mirrors a real 3-display layout: built-in screen at (0, 0), wide upper-left
        // external monitor with dead space directly underneath (x < 0, y < 1117), and
        // upper-right external monitor.
        let primary = OverlayScreen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                    visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1084))
        let upperLeft = OverlayScreen(frame: CGRect(x: -2478, y: 1117, width: 2560, height: 1440),
                                      visibleFrame: CGRect(x: -2478, y: 1117, width: 2560, height: 1410))
        let upperRight = OverlayScreen(frame: CGRect(x: 82, y: 1117, width: 1920, height: 1080),
                                       visibleFrame: CGRect(x: 82, y: 1117, width: 1920, height: 1050))
        var activeScreens = [primary, upperLeft, upperRight]
        let hud = HUDPanel(state: state, screenProvider: { activeScreens })
        defer { hud.panel.orderOut(nil); state.shutdown() }

        let upperLeftCorners = [
            CGRect(x: -2470, y: 1125, width: 2, height: 20), // bottom-left over dead space
            CGRect(x: 70, y: 1125, width: 2, height: 20),    // bottom-right near monitor seam
            CGRect(x: -2470, y: 2515, width: 2, height: 20), // top-left near menu bar
            CGRect(x: 70, y: 2515, width: 2, height: 20),    // top-right near menu bar
        ]

        for caret in upperLeftCorners {
            state.hudResult = .none
            state.phase = .recording
            hud.beginSession(mode: .nearText)
            hud.setAnchor(.caret(caret))
            hud.show()
            try await settleHUD()
            XCTAssertTrue(upperLeft.visibleFrame.contains(hud.panel.frame), "Capsule escaped upperLeft for caret \(caret): \(hud.panel.frame)")

            state.phase = .idle
            state.hudResult = .needsAction(.init(reason: .permissionDenied, text: "Проверка выхода за нижнюю границу внешнего монитора."))
            try await settleHUD()
            XCTAssertTrue(upperLeft.visibleFrame.contains(hud.panel.frame), "Card escaped upperLeft for caret \(caret): \(hud.panel.frame)")
            for screenButtonFrame in hud.interactiveFramesOnScreen {
                XCTAssertTrue(
                    upperLeft.visibleFrame.insetBy(dx: -1, dy: -1).contains(screenButtonFrame),
                    "Button \(screenButtonFrame) escaped upperLeft visibleFrame \(upperLeft.visibleFrame)"
                )
            }
            hud.hide()
        }

        // Switch active monitor to primary only; next show WITHOUT beginSession must NOT leak upperLeft.
        activeScreens = [primary]
        state.hudResult = .needsAction(.init(reason: .unknownTarget, text: "Shown without beginSession after monitor change."))
        hud.show()
        try await settleHUD()
        XCTAssertTrue(primary.visibleFrame.contains(hud.panel.frame), "Leaked stale screen: \(hud.panel.frame)")
    }

    @MainActor
    func testWindowSetFrameAndConstrainFrameRectEnforceVisibleBounds() {
        let window = HUDWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)
        window.constrainedVisibleFrame = visible

        let offBottomRight = NSRect(x: 1300, y: -40, width: 360, height: 240)
        let clamped = window.constrainFrameRect(offBottomRight, to: nil)
        XCTAssertTrue(visible.contains(clamped), "Clamped: \(clamped)")
        XCTAssertEqual(clamped.maxX, visible.maxX - OverlayPlacement.edgeInset)
        XCTAssertEqual(clamped.minY, visible.minY + OverlayPlacement.edgeInset)

        // Direct setFrame (used by borderless panels and NSHostingView) must also clamp.
        window.setFrame(NSRect(x: -200, y: -200, width: 360, height: 240), display: false)
        XCTAssertTrue(visible.contains(window.frame), "Window frame after setFrame: \(window.frame)")
        XCTAssertEqual(window.frame.minX, visible.minX + OverlayPlacement.edgeInset)
        XCTAssertEqual(window.frame.minY, visible.minY + OverlayPlacement.edgeInset)
    }

    @MainActor
    func testMaterialDoesNotInterceptMouseEvents() {
        let material = HUDMaterialView(frame: CGRect(x: 0, y: 0, width: 360, height: 200))
        XCTAssertNil(material.hitTest(CGPoint(x: 20, y: 20)))
        XCTAssertNil(material.hitTest(CGPoint(x: 250, y: 170)))
    }

    @MainActor
    func testCardButtonsFitOnScreenAndRemainClickableAcrossReasonsProblemsAndCompactScreens() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Requires a WindowServer session") }
        let realVisible = NSScreen.screens[0].visibleFrame
        let primaryScreen = OverlayScreen(frame: NSScreen.screens[0].frame, visibleFrame: realVisible)
        let compactVisible = CGRect(
            x: realVisible.minX,
            y: realVisible.minY,
            width: min(realVisible.width, 420),
            height: min(realVisible.height, 260)
        )
        let compactScreen = OverlayScreen(frame: compactVisible, visibleFrame: compactVisible)

        let results: [(AppState.HUDResult, Int)] = [
            (.needsAction(.init(reason: .permissionDenied, text: String(repeating: "Проверка длинного текста диктовки. ", count: 30))), 3),
            (.needsAction(.init(reason: .notEditable, text: "One, two, three.")), 3),
            (.needsAction(.init(reason: .focusChanged, text: "Partial insertion recovery text.", partial: true)), 2),
            (.problem(.init(kind: .modelMissing(model: "whisper-large-v3-turbo-q5_0"))), 3),
            (.problem(.init(kind: .noSpeech(microphone: "Built-in Microphone", quiet: true))), 3),
        ]

        for targetScreen in [primaryScreen, compactScreen] {
            let state = AppState(recorder: EpicRecorder(), systemIntegration: false)
            state.pasteLastHotkey = Hotkey(
                keyCode: UInt32(kVK_ANSI_V),
                modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
            )
            let hud = HUDPanel(state: state, screenProvider: { [targetScreen] })
            defer { hud.panel.orderOut(nil); state.shutdown() }

            hud.beginSession(mode: .bottom)
            hud.show()
            let activeVisible = targetScreen.visibleFrame

            for (result, expectedButtons) in results {
                state.hudResult = result
                try await settleHUD()

                XCTAssertTrue(
                    activeVisible.contains(hud.panel.frame),
                    "Window \(hud.panel.frame) escaped visibleFrame \(activeVisible) for \(result)"
                )
                let host = try XCTUnwrap(hud.panel.contentView)
                XCTAssertEqual(host.frame.size, hud.panel.frame.size)

                let localFrames = hud.interactiveFramesInHost
                let screenFrames = hud.interactiveFramesOnScreen
                XCTAssertEqual(localFrames.count, expectedButtons, "Unexpected button count for \(result): \(localFrames)")

                for (index, localFrame) in localFrames.enumerated() {
                    XCTAssertGreaterThan(localFrame.width, 16)
                    XCTAssertGreaterThan(localFrame.height, 14)
                    XCTAssertTrue(
                        host.bounds.insetBy(dx: -1, dy: -1).contains(localFrame),
                        "Button[\(index)] \(localFrame) escaped card bounds \(host.bounds) for \(result)"
                    )
                    let screenButtonFrame = screenFrames[index]
                    XCTAssertTrue(
                        activeVisible.insetBy(dx: -1, dy: -1).contains(screenButtonFrame),
                        "Button[\(index)] \(screenButtonFrame) escaped screen visibleFrame \(activeVisible) for \(result)"
                    )
                    for otherIndex in (index + 1)..<localFrames.count {
                        let intersection = localFrame.insetBy(dx: 1, dy: 1).intersection(localFrames[otherIndex].insetBy(dx: 1, dy: 1))
                        XCTAssertTrue(
                            intersection.isNull || intersection.isEmpty,
                            "Buttons \(localFrame) and \(localFrames[otherIndex]) overlap for \(result)"
                        )
                    }
                    let hitPoint = host.convert(CGPoint(x: localFrame.midX, y: localFrame.midY), to: host.superview)
                    let hit = host.hitTest(hitPoint)
                    XCTAssertNotNil(hit, "Button[\(index)] center was not hit-testable at \(hitPoint) for \(result)")
                    XCTAssertFalse(hit is NSVisualEffectView, "The material background must not intercept button clicks")
                }
            }
        }
    }

    @MainActor
    private func settleHUD() async throws {
        for _ in 0..<5 {
            try await Task.sleep(nanoseconds: 40_000_000)
        }
    }
}
