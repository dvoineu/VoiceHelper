import AppKit
import XCTest
@testable import Frazia

final class PermissionGuideTests: XCTestCase {
    private let primary = OverlayScreen(
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805)
    )
    private let rightScreen = OverlayScreen(
        frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055)
    )

    func testPickSystemSettingsWindowSkipsAuxiliaryWindowsAndConvertsCoordinates() {
        let entries: [PermissionGuideWindowEntry] = [
            // Status-bar or tiny helper window from System Settings should be ignored.
            PermissionGuideWindowEntry(
                windowNumber: 1,
                ownerPID: 500,
                layer: 25,
                alpha: 1,
                cgBounds: CGRect(x: 10, y: 10, width: 720, height: 640),
                ownerBundleID: "com.apple.systempreferences"
            ),
            PermissionGuideWindowEntry(
                windowNumber: 2,
                ownerPID: 500,
                layer: 0,
                alpha: 1,
                cgBounds: CGRect(x: 10, y: 10, width: 200, height: 32),
                ownerBundleID: "com.apple.systempreferences"
            ),
            // Real System Settings main window (Quartz top-left y=80, height=700 -> AppKit minY = 900 - 80 - 700 = 120).
            PermissionGuideWindowEntry(
                windowNumber: 3,
                ownerPID: 500,
                layer: 0,
                alpha: 1,
                cgBounds: CGRect(x: 40, y: 80, width: 715, height: 700),
                ownerBundleID: "com.apple.systempreferences"
            ),
        ]

        let snapshot = PermissionGuidePlacement.pickSystemSettingsWindow(
            from: entries,
            targetPID: 500,
            allowedOwnerPIDs: [100],
            allowedBundleIDs: ["com.apple.SecurityAgent"],
            primaryScreenHeight: 900
        )

        XCTAssertEqual(snapshot?.windowNumber, 3)
        XCTAssertEqual(snapshot?.frame, CGRect(x: 40, y: 120, width: 715, height: 700))
        XCTAssertEqual(snapshot?.isOccludedByUnrelatedWindow, false)
    }

    func testPickSystemSettingsWindowDetectsUnrelatedOcclusionButIgnoresAuthAgents() {
        let settingsEntry = PermissionGuideWindowEntry(
            windowNumber: 10,
            ownerPID: 500,
            layer: 0,
            alpha: 1,
            cgBounds: CGRect(x: 40, y: 80, width: 715, height: 700),
            ownerBundleID: "com.apple.systempreferences"
        )
        let authSheet = PermissionGuideWindowEntry(
            windowNumber: 11,
            ownerPID: 600,
            layer: 0,
            alpha: 1,
            cgBounds: CGRect(x: 100, y: 100, width: 700, height: 700),
            ownerBundleID: "com.apple.SecurityAgent"
        )
        let browserWindow = PermissionGuideWindowEntry(
            windowNumber: 12,
            ownerPID: 700,
            layer: 0,
            alpha: 1,
            cgBounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            ownerBundleID: "com.apple.Safari"
        )

        let withAuth = PermissionGuidePlacement.pickSystemSettingsWindow(
            from: [authSheet, settingsEntry],
            targetPID: 500,
            allowedOwnerPIDs: [100],
            allowedBundleIDs: ["com.apple.SecurityAgent"],
            primaryScreenHeight: 900
        )
        XCTAssertEqual(withAuth?.isOccludedByUnrelatedWindow, false)

        let withBrowser = PermissionGuidePlacement.pickSystemSettingsWindow(
            from: [browserWindow, settingsEntry],
            targetPID: 500,
            allowedOwnerPIDs: [100],
            allowedBundleIDs: ["com.apple.SecurityAgent"],
            primaryScreenHeight: 900
        )
        XCTAssertEqual(withBrowser?.isOccludedByUnrelatedWindow, true)
    }

    func testDockFramePinsToBottomRightOfSettingsAndClampsToVisibleFrame() {
        let settings = CGRect(x: 40, y: 120, width: 715, height: 700)
        let dock = PermissionGuidePlacement.dockFrame(
            for: settings,
            height: PermissionGuidePlacement.dockHeightDrag,
            screens: [primary, rightScreen]
        )

        XCTAssertEqual(dock.maxX, settings.maxX - PermissionGuidePlacement.dockInset, accuracy: 0.5)
        XCTAssertEqual(dock.minY, settings.minY + PermissionGuidePlacement.dockInset, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(dock.width, PermissionGuidePlacement.minDockWidth)
        XCTAssertLessThanOrEqual(dock.width, PermissionGuidePlacement.maxDockWidth)
        XCTAssertTrue(primary.visibleFrame.contains(dock))

        // Settings partially dipping behind the Dock still clamps the floating panel inside visibleFrame.
        let lowSettings = CGRect(x: 40, y: 20, width: 715, height: 700)
        let clampedDock = PermissionGuidePlacement.dockFrame(
            for: lowSettings,
            height: PermissionGuidePlacement.dockHeightDrag,
            screens: [primary]
        )
        XCTAssertTrue(primary.visibleFrame.contains(clampedDock))
    }

    func testCompanionWindowLeavesNonOverlappingWindowUntouchedAndSlidesOverlappingWindowAside() {
        let settingsLeft = CGRect(x: 20, y: 120, width: 680, height: 700)
        let alreadyRight = CGRect(x: 720, y: 200, width: 700, height: 540)
        XCTAssertNil(
            PermissionGuidePlacement.companionWindowFrame(
                sourceFrame: alreadyRight,
                avoiding: settingsLeft,
                screens: [primary]
            )
        )

        // Overlapping window on a wide display slides cleanly to the right of System Settings.
        let overlapping = CGRect(x: 200, y: 180, width: 700, height: 540)
        let wide = OverlayScreen(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 60, width: 1920, height: 995)
        )
        let movedRight = PermissionGuidePlacement.companionWindowFrame(
            sourceFrame: overlapping,
            avoiding: settingsLeft,
            screens: [wide]
        )
        XCTAssertNotNil(movedRight)
        if let movedRight {
            XCTAssertGreaterThanOrEqual(movedRight.minX, settingsLeft.maxX)
            XCTAssertTrue(wide.visibleFrame.contains(movedRight))
        }

        // When System Settings sits on the right side of the display, slide Frazia to the left.
        let settingsRight = CGRect(x: 1180, y: 120, width: 700, height: 700)
        let overlappingRight = CGRect(x: 1000, y: 200, width: 700, height: 540)
        let movedLeft = PermissionGuidePlacement.companionWindowFrame(
            sourceFrame: overlappingRight,
            avoiding: settingsRight,
            screens: [wide]
        )
        XCTAssertNotNil(movedLeft)
        if let movedLeft {
            XCTAssertLessThanOrEqual(movedLeft.maxX, settingsRight.minX)
            XCTAssertTrue(wide.visibleFrame.contains(movedLeft))
        }
    }

    func testInterpolatedRectUsesSmoothEaseOutBounds() {
        let start = CGRect(x: 800, y: 400, width: 500, height: 80)
        let end = CGRect(x: 200, y: 120, width: 460, height: 114)
        XCTAssertEqual(PermissionGuidePlacement.interpolatedRect(from: start, to: end, progress: 0), start)
        XCTAssertEqual(PermissionGuidePlacement.interpolatedRect(from: start, to: end, progress: 1), end)
        let mid = PermissionGuidePlacement.interpolatedRect(from: start, to: end, progress: 0.5)
        // Ease-out progresses more than 50% by t=0.5 (1 - 0.5^3 = 0.875).
        XCTAssertLessThan(mid.minX, 500)
        XCTAssertLessThan(mid.minY, 260)
    }

    @MainActor
    func testCoordinatorAttachesReturnsOnBackAndCompletesOnGrant() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Requires a WindowServer session") }

        final class MockTracker: SystemSettingsTracking {
            var snapshot: SystemSettingsWindowSnapshot?
            var allowedFrontmost = true
            var authActive = false
            func currentSnapshot() -> SystemSettingsWindowSnapshot? { snapshot }
            func isAllowedAppFrontmost() -> Bool { allowedFrontmost }
            func isSystemAuthActive() -> Bool { authActive }
        }

        let tracker = MockTracker()
        tracker.snapshot = SystemSettingsWindowSnapshot(
            windowNumber: 42,
            frame: CGRect(x: 40, y: 120, width: 700, height: 680),
            isOccludedByUnrelatedWindow: false
        )

        var openedPanes: [Permissions.Pane] = []
        var granted = false
        var onGrantedCount = 0

        let coordinator = PermissionGuideCoordinator(
            tracker: tracker,
            openSettings: { openedPanes.append($0) },
            checkGranted: { _ in granted },
            resetAccessibility: { true },
            reduceMotionProvider: { true },
            screenProvider: { [self.primary] },
            bundleURLProvider: { URL(fileURLWithPath: "/Applications/Frazia.app") }
        )

        // Create a real off-screen anchor window so source geometry resolves deterministically.
        let hostWindow = NSWindow(
            contentRect: CGRect(x: 780, y: 200, width: 600, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        let anchorView = NSView(frame: CGRect(x: 40, y: 240, width: 500, height: 80))
        hostWindow.contentView?.addSubview(anchorView)
        hostWindow.orderBack(nil)
        defer { hostWindow.orderOut(nil); hostWindow.close() }

        coordinator.registerAnchor(anchorView, for: "onboarding.accessibility")

        // 1. Start and attach, then return via `<` button.
        coordinator.start(
            target: .accessibility,
            sourceID: "onboarding.accessibility",
            allowAppDrop: true,
            onGranted: { onGrantedCount += 1 }
        )

        await waitUntil(timeoutSeconds: 2.0) { coordinator.phase == .attached(.accessibility) }
        XCTAssertEqual(openedPanes, [.accessibility])
        XCTAssertTrue(coordinator.isDetached(sourceID: "onboarding.accessibility"))
        XCTAssertTrue(coordinator.isAnotherCardActive(excluding: "onboarding.microphone"))

        // Regression: clicking or interacting with the pill must never let NSHostingView
        // Auto Layout resize or shift the floating panel away from the dock frame.
        let expectedDock = PermissionGuidePlacement.dockFrame(
            for: tracker.snapshot!.frame,
            height: PermissionGuidePlacement.dockHeightDrag,
            screens: [primary]
        )
        coordinator.handlePillTappedWithoutDrag()
        coordinator.handleDragBegan()
        try? await Task.sleep(nanoseconds: 80_000_000)
        if let liveFrame = coordinator.activePanelFrame {
            XCTAssertEqual(liveFrame.height, expectedDock.height, accuracy: 1.0)
            XCTAssertEqual(liveFrame.minY, expectedDock.minY, accuracy: 1.0)
            XCTAssertEqual(liveFrame.width, expectedDock.width, accuracy: 1.0)
        } else {
            XCTFail("Expected active panel frame while attached")
        }
        coordinator.handleDragEnded([])

        coordinator.returnToSource()
        await waitUntil(timeoutSeconds: 2.0) { coordinator.phase == .idle }
        XCTAssertFalse(coordinator.isDetached(sourceID: "onboarding.accessibility"))
        XCTAssertEqual(onGrantedCount, 0)

        // 2. Start again and simulate permission being granted in System Settings.
        coordinator.start(
            target: .accessibility,
            sourceID: "onboarding.accessibility",
            allowAppDrop: true,
            onGranted: { onGrantedCount += 1 }
        )
        await waitUntil(timeoutSeconds: 2.0) { coordinator.phase == .attached(.accessibility) }
        granted = true
        await waitUntil(timeoutSeconds: 2.5) { coordinator.phase == .idle }
        XCTAssertEqual(onGrantedCount, 1)

        // 3. Prefix cancellation isolates onboarding vs settings cleanly.
        granted = false
        coordinator.registerAnchor(anchorView, for: "settings.accessibility")
        coordinator.start(target: .accessibility, sourceID: "settings.accessibility", allowAppDrop: true)
        await waitUntil(timeoutSeconds: 2.0) { coordinator.phase == .attached(.accessibility) }
        coordinator.cancel(ifSourcePrefix: "onboarding.")
        XCTAssertTrue(coordinator.isActive)
        coordinator.cancel(ifSourcePrefix: "settings.")
        XCTAssertFalse(coordinator.isActive)
    }

    @MainActor
    private func waitUntil(timeoutSeconds: TimeInterval, condition: @escaping @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
        while ContinuousClock.now < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }
}
