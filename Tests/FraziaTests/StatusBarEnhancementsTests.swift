import AppKit
import XCTest
@testable import Frazia

final class StatusBarEnhancementsTests: XCTestCase {
    // MARK: - Live Status Icon (#211)

    func testIconTimerLifecycleStopsInIdleAndRespectsReduceMotion() {
        XCTAssertFalse(StatusBarVisualState.idle.requiresAnimationTimer)
        XCTAssertNil(StatusBarVisualState.idle.animationInterval)
        XCTAssertFalse(StatusBarVisualState.attention(hasSetupProblem: true).requiresAnimationTimer)
        XCTAssertNil(StatusBarVisualState.attention(hasSetupProblem: false).animationInterval)

        let recording = StatusBarVisualState.recording(level: 0.5, elapsedSeconds: 7)
        XCTAssertTrue(recording.requiresAnimationTimer)
        XCTAssertNotNil(recording.animationInterval)
        XCTAssertGreaterThanOrEqual(recording.animationInterval ?? 0, 1.0 / 16.0)

        let busy = StatusBarVisualState.busy(step: 1)
        XCTAssertTrue(busy.requiresAnimationTimer)
        XCTAssertNotNil(busy.animationInterval)
    }

    func testWaveformBarsClampInvalidAndExtremeLevels() {
        let quiet = StatusBarIconRenderer.waveformBars(level: 0, phaseStep: 0)
        XCTAssertEqual(quiet.count, StatusBarIconRenderer.barCount)
        XCTAssertTrue(quiet.allSatisfy { $0 >= 0.18 && $0 <= 1.0 })

        let nanBars = StatusBarIconRenderer.waveformBars(level: .nan, phaseStep: 3)
        XCTAssertEqual(nanBars.count, StatusBarIconRenderer.barCount)
        XCTAssertTrue(nanBars.allSatisfy { $0.isFinite && $0 >= 0.18 && $0 <= 1.0 })

        let loud = StatusBarIconRenderer.waveformBars(level: 5.0, phaseStep: 2)
        XCTAssertTrue(loud.allSatisfy { $0 <= 1.0 })
        XCTAssertGreaterThan(loud[2], quiet[2])

        XCTAssertEqual(StatusBarIconRenderer.formattedElapsed(0), "0:00")
        XCTAssertEqual(StatusBarIconRenderer.formattedElapsed(7), "0:07")
        XCTAssertEqual(StatusBarIconRenderer.formattedElapsed(65), "1:05")
        XCTAssertEqual(StatusBarIconRenderer.formattedElapsed(-3), "0:00")
    }

    @MainActor
    func testAppDelegateStatusBarVisualStatesAndTimerCleanup() {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false, sessionStore: temporaryStore())
        defer { state.shutdown() }
        let updates = UpdateController(state: state, eligibility: .enabled(feedOverride: nil), startSparkle: false)
        let delegate = AppDelegate(state: state, updates: updates)

        XCTAssertEqual(delegate.statusBarVisualState(), .idle)
        delegate.updateStatusItem(reduceMotion: false)
        XCTAssertFalse(delegate.isStatusIconTimerRunning)

        updates.handleBackgroundUpdateFound(version: "2.4")
        XCTAssertEqual(delegate.statusBarVisualState(), .attention(hasSetupProblem: false))
        delegate.updateStatusItem(reduceMotion: false)
        XCTAssertFalse(delegate.isStatusIconTimerRunning)
        updates.clearAvailableUpdate()

        state.phase = .recording
        state.recordingStartedAt = Date().addingTimeInterval(-12)
        state.level = 0.6
        if case .recording(let level, let elapsed) = delegate.statusBarVisualState() {
            XCTAssertEqual(level, 0.6, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(elapsed, 11)
        } else {
            XCTFail("Expected .recording visual state")
        }
        delegate.updateStatusItem(reduceMotion: false)
        XCTAssertTrue(delegate.isStatusIconTimerRunning)

        // Under Reduce Motion, busy state does not spin a timer.
        state.phase = .transcribing
        delegate.updateStatusItem(reduceMotion: true)
        XCTAssertFalse(delegate.isStatusIconTimerRunning)

        // Returning to idle stops any running timer immediately (zero idle CPU).
        state.phase = .transcribing
        delegate.updateStatusItem(reduceMotion: false)
        XCTAssertTrue(delegate.isStatusIconTimerRunning)
        state.phase = .idle
        delegate.updateStatusItem(reduceMotion: false)
        XCTAssertFalse(delegate.isStatusIconTimerRunning)
    }

    @MainActor
    func testIconRendererProducesImagesForAllStatesAndReduceMotion() {
        let states: [StatusBarVisualState] = [
            .idle,
            .attention(hasSetupProblem: true),
            .recording(level: 0.5, elapsedSeconds: 9),
            .busy(step: 2),
        ]
        for visual in states {
            for reduce in [false, true] {
                let result = StatusBarIconRenderer.makeImage(
                    for: visual,
                    accessibilityLabel: "Frazia",
                    reduceMotion: reduce,
                    phaseStep: 2
                )
                XCTAssertNotNil(result.image)
                if case .recording = visual {
                    XCTAssertEqual(result.title, " 0:09")
                } else {
                    XCTAssertEqual(result.title, "")
                }
            }
        }
    }

    // MARK: - Status Bar Gestures (#212)

    func testLanguageScrollerIgnoresMomentumAndDebouncesTrackpadSwipes() {
        var scroller = StatusBarLanguageScroller(cooldown: 0.35, preciseThreshold: 12)
        let recent = ["ru", "en", "de"]
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Small precise scroll below threshold does nothing.
        XCTAssertNil(scroller.handleScroll(
            deltaY: -5, hasPreciseDeltas: true, isMomentum: false, phaseEnded: false,
            now: t0, currentCode: "auto", recentCodes: recent
        ))

        // Crossing threshold steps once from auto -> ru.
        let first = scroller.handleScroll(
            deltaY: -8, hasPreciseDeltas: true, isMomentum: false, phaseEnded: false,
            now: t0.addingTimeInterval(0.02), currentCode: "auto", recentCodes: recent
        )
        XCTAssertEqual(first, "ru")

        // Immediate follow-up deltas within cooldown never skip extra languages.
        XCTAssertNil(scroller.handleScroll(
            deltaY: -30, hasPreciseDeltas: true, isMomentum: false, phaseEnded: false,
            now: t0.addingTimeInterval(0.10), currentCode: "ru", recentCodes: recent
        ))

        // Trackpad momentum coasting is always ignored even after cooldown.
        XCTAssertNil(scroller.handleScroll(
            deltaY: -40, hasPreciseDeltas: true, isMomentum: true, phaseEnded: false,
            now: t0.addingTimeInterval(0.50), currentCode: "ru", recentCodes: recent
        ))

        // Discrete mouse wheel step after cooldown advances one step: ru -> en.
        let second = scroller.handleScroll(
            deltaY: -1, hasPreciseDeltas: false, isMomentum: false, phaseEnded: false,
            now: t0.addingTimeInterval(0.55), currentCode: "ru", recentCodes: recent
        )
        XCTAssertEqual(second, "en")

        // Reverse scroll goes back: en -> ru.
        let back = scroller.handleScroll(
            deltaY: 1, hasPreciseDeltas: false, isMomentum: false, phaseEnded: false,
            now: t0.addingTimeInterval(1.0), currentCode: "en", recentCodes: recent
        )
        XCTAssertEqual(back, "ru")
    }

    func testLanguageCycleOrderAlwaysStartsWithAutoAndDeduplicates() {
        let order = StatusBarLanguageScroller.cycleOrder(recentCodes: ["auto", "fr", "fr", "unknown", "en"], currentCode: "es")
        XCTAssertEqual(order, ["auto", "fr", "en", "es"])
    }

    // MARK: - Privacy-First Microphone Meter in NSMenu (#213)

    @MainActor
    func testMenuMicMonitorOnlyRunsWhileHighlightedOrSubmenuOpenAndNeverWhenDenied() {
        var allowed = true
        var startCount = 0
        var stopCount = 0
        let coordinator = MenuMicrophoneMonitorCoordinator(
            canMonitor: { allowed },
            startMonitor: { startCount += 1 },
            stopMonitor: { stopCount += 1 }
        )

        // Never starts passively.
        XCTAssertFalse(coordinator.isMonitoringForMenu)
        XCTAssertEqual(startCount, 0)

        // Highlighting the row starts monitoring once.
        coordinator.setRowHighlighted(true)
        XCTAssertTrue(coordinator.isMonitoringForMenu)
        XCTAssertEqual(startCount, 1)

        // Opening submenu while already highlighted does not double-start.
        coordinator.setSubmenuOpen(true)
        XCTAssertEqual(startCount, 1)

        // Moving highlight off the row while submenu stays open keeps monitoring.
        coordinator.setRowHighlighted(false)
        XCTAssertTrue(coordinator.isMonitoringForMenu)
        XCTAssertEqual(stopCount, 0)

        // Closing the menu immediately stops monitoring.
        coordinator.menuDidClose()
        XCTAssertFalse(coordinator.isMonitoringForMenu)
        XCTAssertEqual(stopCount, 1)

        // When permission is denied or recording is active, never starts.
        allowed = false
        coordinator.setRowHighlighted(true)
        coordinator.setSubmenuOpen(true)
        XCTAssertFalse(coordinator.isMonitoringForMenu)
        XCTAssertEqual(startCount, 1)
    }

    @MainActor
    func testMicrophoneMenuRowAccessibilityReflectsDeniedAndSignalStates() {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false, sessionStore: temporaryStore())
        defer { state.shutdown() }

        let deniedView = MicrophoneMenuRowView(
            title: "Microphone: MacBook Pro",
            isAccessDenied: true,
            isEnabled: true,
            state: state
        )
        XCTAssertEqual(deniedView.accessibilityRole(), .menuItem)
        XCTAssertTrue(deniedView.accessibilityLabel()?.contains("No access") == true)

        let normalView = MicrophoneMenuRowView(
            title: "Microphone: MacBook Pro",
            isAccessDenied: false,
            isEnabled: true,
            state: state
        )
        XCTAssertTrue(normalView.accessibilityLabel()?.contains("Microphone: MacBook Pro") == true)
    }
}
