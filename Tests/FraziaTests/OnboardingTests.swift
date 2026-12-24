import XCTest
import AppKit
import ApplicationServices
@testable import Frazia

final class OnboardingTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "Frazia.OnboardingTests.\(UUID())"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    @MainActor
    func testOpeningLegacySettingsDoesNotCompleteSetupAndInterruptedStepsResume() {
        let d = defaults()
        d.set(true, forKey: "hasShownSettings")
        d.set("deepgram", forKey: "provider")
        d.set("small", forKey: "localModelID")
        let first = OnboardingState(defaults: d)
        XCTAssertTrue(first.needsPresentation)
        XCTAssertEqual(first.step, .access)
        first.go(to: .recognition)
        let restarted = OnboardingState(defaults: d)
        XCTAssertTrue(restarted.needsPresentation)
        XCTAssertEqual(restarted.step, .recognition)
        XCTAssertFalse(restarted.complete(trialSucceeded: true))
        restarted.go(to: .tryIt)
        XCTAssertFalse(restarted.complete(trialSucceeded: false))
        XCTAssertNil(d.string(forKey: "onboarding.outcome"))
        XCTAssertTrue(restarted.complete(trialSucceeded: true))
        XCTAssertEqual(OnboardingState(defaults: d).outcome, .completed)
        XCTAssertFalse(OnboardingState(defaults: d).needsPresentation)
        XCTAssertEqual(d.string(forKey: "provider"), "deepgram")
        XCTAssertEqual(d.string(forKey: "localModelID"), "small")
    }

    @MainActor
    func testLegacyStepNumbersMigrateToUnifiedAccessStep() {
        for (legacyRaw, expected) in [(0, OnboardingStep.access), (1, .access), (2, .recognition), (3, .tryIt)] {
            let d = defaults()
            d.set(legacyRaw, forKey: "onboarding.step")
            let restored = OnboardingState(defaults: d)
            XCTAssertEqual(restored.step, expected, "legacy rawValue \(legacyRaw)")
        }
    }

    @MainActor
    func testSkipIsExplicitAndDifferentFromSuccessAndCanBeReopened() {
        let d = defaults()
        let setup = OnboardingState(defaults: d)
        setup.go(to: .access)
        setup.skip()
        XCTAssertEqual(OnboardingState(defaults: d).outcome, .skipped)
        XCTAssertFalse(setup.needsPresentation)
        setup.restart()
        XCTAssertTrue(setup.needsPresentation)
        XCTAssertEqual(setup.step, .access)
        XCTAssertNil(OnboardingState(defaults: d).outcome)
    }

    @MainActor
    func testCorruptProgressRecoversWithoutClaimingSuccess() {
        let d = defaults()
        d.set(99, forKey: "onboarding.step")
        d.set("unknown", forKey: "onboarding.outcome")
        let setup = OnboardingState(defaults: d)
        XCTAssertTrue(setup.needsPresentation)
        XCTAssertEqual(setup.step, .access)
    }

    func testReadinessIsRecheckedEvenAfterReachingTheTrial() {
        let ready = OnboardingReadiness(microphone: true, accessibility: true, engine: true, shortcut: true)
        XCTAssertTrue(ready.canContinue(from: .access, trialSucceeded: false))
        XCTAssertFalse(OnboardingReadiness(microphone: true, accessibility: false, engine: true, shortcut: true).canContinue(from: .access, trialSucceeded: false))
        XCTAssertFalse(OnboardingReadiness(microphone: false, accessibility: true, engine: true, shortcut: true).canContinue(from: .access, trialSucceeded: false))
        XCTAssertTrue(ready.canContinue(from: .tryIt, trialSucceeded: true))
        XCTAssertFalse(ready.canContinue(from: .tryIt, trialSucceeded: false))
        for missing in 0..<4 {
            var flags = [true, true, true, true]
            flags[missing] = false
            let state = OnboardingReadiness(microphone: flags[0], accessibility: flags[1], engine: flags[2], shortcut: flags[3])
            XCTAssertFalse(state.canContinue(from: .tryIt, trialSucceeded: true))
        }
    }

    @MainActor
    private func target(pid: pid_t = ProcessInfo.processInfo.processIdentifier) -> InsertionDestination {
        .target(.init(pid: pid, bundleID: "test.frazia", element: AXUIElementCreateApplication(pid),
                      window: nil, selection: NSRange(location: 0, length: 0),
                      editable: true, secure: false, axWritable: true))
    }

    @MainActor
    func testTrialRequiresTheExactRecordingAndActualVerifiedTextInItsOwnField() {
        let trial = OnboardingTrial()
        let recording = UUID()
        var text = ""
        trial.readField = { .init(text: text, selection: NSRange(location: 0, length: 0)) }
        trial.begin(recording: recording)
        XCTAssertFalse(trial.permitsVerification(recording: UUID(), target: target()))
        XCTAssertFalse(trial.permitsVerification(recording: recording, target: target(pid: 42)))
        XCTAssertFalse(trial.permitsVerification(recording: recording, target: .manual(.permissionDenied)))
        trial.accept(text: "hello", outcome: .inserted, recording: recording, target: target())
        XCTAssertFalse(trial.succeeded, "An outcome alone is not proof that the field changed")
        text = "hello"
        for outcome in [InsertionOutcome.attemptedUnverified, .failed(.focusChanged), .requiresManualCopy(.permissionDenied),
                        .typingInterrupted(.init(sentUTF16: 1, totalUTF16: 5), .cancelled)] {
            trial.accept(text: "hello", outcome: outcome, recording: recording, target: target())
            XCTAssertFalse(trial.succeeded)
        }
        trial.accept(text: "hello", outcome: .inserted, recording: recording, target: target())
        XCTAssertTrue(trial.succeeded)
        trial.reset()
        XCTAssertFalse(trial.succeeded)
        XCTAssertFalse(trial.permitsVerification(recording: recording, target: target()))
        trial.begin(recording: UUID())
        XCTAssertFalse(trial.succeeded)
        trial.readField = { nil }
        XCTAssertFalse(trial.permitsVerification(recording: recording, target: target()))
    }

    @MainActor
    func testRealDictationPathVerifiesOnlyTheTrialAndDoesNotSendReturnOrChangeSettings() async {
        let trial = OnboardingTrial()
        var field = ""
        trial.readField = { .init(text: field, selection: NSRange(location: 0, length: 0)) }
        let destination = target()
        var requestedVerification = false
        var returns = 0
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "hello. Send it." },
            insertText: { text, _, _, _, verify in
                requestedVerification = verify
                field = text
                return .inserted
            }, captureInsertionTarget: { destination }, sessionStore: temporaryStore(),
            pressReturn: { _ in returns += 1; return true })
        state.onboardingTrial = trial
        XCTAssertFalse(state.verifyInsertedText)
        await runDictation(state)
        XCTAssertTrue(requestedVerification)
        XCTAssertTrue(trial.succeeded)
        XCTAssertEqual(field, "hello.")
        XCTAssertEqual(returns, 0)
        XCTAssertFalse(state.verifyInsertedText)
        XCTAssertEqual(state.insertionReliability, .balanced)
        state.shutdown()
    }

    @MainActor
    func testExternalDictationAndCancellationCannotCompleteTheTrial() async {
        let trial = OnboardingTrial()
        trial.readField = { .init(text: "", selection: NSRange(location: 0, length: 0)) }
        let destination = target(pid: 42)
        var requestedVerification = false
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "hello" },
            insertText: { _, _, _, _, verify in requestedVerification = verify; return .inserted },
            captureInsertionTarget: { destination }, sessionStore: temporaryStore())
        state.onboardingTrial = trial
        await runDictation(state)
        XCTAssertFalse(requestedVerification)
        XCTAssertFalse(trial.succeeded)
        state.startDictation(); await state.waitForStartup(); state.cancelDictation()
        await state.waitForCompletion()
        XCTAssertFalse(trial.succeeded)
        state.shutdown()
    }

    @MainActor
    func testTrialWaitsForSelectedModelAndKeepsItsOriginalRecordingIdentity() async {
        let trial = OnboardingTrial()
        var field = ""
        trial.readField = { .init(text: field, selection: NSRange(location: 0, length: 0)) }
        let destination = target()
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "hello" },
            insertText: { text, _, _, _, verify in
                XCTAssertTrue(verify)
                field = text
                return .inserted
            }, captureInsertionTarget: { destination }, sessionStore: temporaryStore())
        state.onboardingTrial = trial
        state.simulatedDownloadingModel = (id: state.localModelID, progress: 0.4)
        await runDictation(state)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(field.isEmpty)
        XCTAssertFalse(trial.succeeded)
        state.handleModelDownloadEnded(modelID: state.localModelID, completed: true)
        await state.waitForCompletion()
        XCTAssertEqual(field, "hello")
        XCTAssertTrue(trial.succeeded)
        state.shutdown()
    }

    @MainActor
    func testAccessibilitySetupErrorRespectsAvailabilityDefersOnOpenAndDeduplicates() throws {
        let d = defaults()
        let unavailable = AnalyticsClient(defaults: d, available: false, send: { _ in false })
        var tracker = OnboardingSetupErrorTracker()

        // An unavailable client never records events, including setup errors.
        tracker.noteAccessibilityResetRequested(analytics: unavailable)
        tracker.noteSkip(at: .access, accessibilityTrusted: false, analytics: unavailable)
        tracker.noteWindowClosed(accessibilityTrusted: false, analytics: unavailable)
        XCTAssertEqual(unavailable.pendingCount, 0)

        let client = AnalyticsClient(defaults: d, send: { _ in false })
        client.resume(installClass: .unknown)
        defer { client.shutdown() }

        // Closing on Accessibility before attempting an Accessibility action ("resume later") emits no error.
        var resumeLaterTracker = OnboardingSetupErrorTracker()
        resumeLaterTracker.noteWindowClosed(accessibilityTrusted: false, analytics: client)
        XCTAssertEqual(try queuedSetupErrors(in: d), [])

        // Merely opening Accessibility Settings and then granting permission emits no error.
        var grantedTracker = OnboardingSetupErrorTracker()
        grantedTracker.noteAccessibilitySettingsOpened()
        XCTAssertEqual(try queuedSetupErrors(in: d), [])
        grantedTracker.noteWindowClosed(accessibilityTrusted: true, analytics: client)
        XCTAssertEqual(try queuedSetupErrors(in: d), [])

        // Opening Accessibility Settings and closing while still untrusted records permission_not_granted once.
        var closedUntrustedTracker = OnboardingSetupErrorTracker()
        closedUntrustedTracker.noteAccessibilitySettingsOpened()
        closedUntrustedTracker.noteWindowClosed(accessibilityTrusted: false, analytics: client)
        closedUntrustedTracker.noteWindowClosed(accessibilityTrusted: false, analytics: client)
        XCTAssertEqual(
            try queuedSetupErrors(in: d),
            [["stage": "accessibility", "error_code": "permission_not_granted"]]
        )

        // Skipping on Accessibility followed by window close deduplicates permission_not_granted,
        // and repeated TCC reset clicks emit tcc_reset_requested at most once.
        var resetAndSkipTracker = OnboardingSetupErrorTracker()
        resetAndSkipTracker.noteAccessibilityResetRequested(analytics: client)
        resetAndSkipTracker.noteAccessibilityResetRequested(analytics: client)
        resetAndSkipTracker.noteSkip(at: .access, accessibilityTrusted: false, analytics: client)
        resetAndSkipTracker.noteWindowClosed(accessibilityTrusted: false, analytics: client)
        XCTAssertEqual(
            try queuedSetupErrors(in: d),
            [
                ["stage": "accessibility", "error_code": "permission_not_granted"],
                ["stage": "accessibility", "error_code": "tcc_reset_requested"],
                ["stage": "accessibility", "error_code": "permission_not_granted"],
            ]
        )
    }

    private func queuedSetupErrors(in defaults: UserDefaults) throws -> [[String: String]] {
        guard let data = defaults.data(forKey: "analytics.queue") else { return [] }
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        return events.filter { $0.name == "setup_error" }.map(\.properties)
    }
}
