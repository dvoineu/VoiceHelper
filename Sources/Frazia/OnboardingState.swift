import AppKit
import Combine

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case microphone, accessibility, recognition, tryIt
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .microphone: return String(localized: "Microphone")
        case .accessibility: return String(localized: "Accessibility")
        case .recognition: return String(localized: "Recognition")
        case .tryIt: return String(localized: "Try dictation")
        }
    }
}

/// Opening Settings is deliberately not evidence of a completed setup.
@MainActor
final class OnboardingState: ObservableObject {
    enum Outcome: String { case completed, skipped }
    private let defaults: UserDefaults
    private let onOutcome: (Outcome) -> Void
    @Published private(set) var step: OnboardingStep
    @Published private(set) var outcome: Outcome?
    var needsPresentation: Bool { outcome == nil }

    init(defaults: UserDefaults = .standard, onOutcome: @escaping (Outcome) -> Void = { _ in }) {
        self.defaults = defaults
        self.onOutcome = onOutcome
        step = OnboardingStep(rawValue: defaults.integer(forKey: "onboarding.step")) ?? .microphone
        outcome = defaults.string(forKey: "onboarding.outcome").flatMap(Outcome.init(rawValue:))
    }

    func go(to step: OnboardingStep) {
        self.step = step
        defaults.set(step.rawValue, forKey: "onboarding.step")
    }

    func restart() {
        outcome = nil
        defaults.removeObject(forKey: "onboarding.outcome")
        go(to: .microphone)
    }

    func skip() { save(.skipped) }

    @discardableResult
    func complete(trialSucceeded: Bool) -> Bool {
        guard step == .tryIt, trialSucceeded else { return false }
        save(.completed)
        return true
    }

    private func save(_ outcome: Outcome) {
        self.outcome = outcome
        defaults.set(outcome.rawValue, forKey: "onboarding.outcome")
        onOutcome(outcome)
    }
}

/// Only the focused, app-owned trial field may grant verification without
/// enabling document reading for other apps. Nothing here is persisted.
@MainActor
final class OnboardingTrial: ObservableObject {
    struct FieldSnapshot {
        let text: String
        let selection: NSRange
    }
    var readField: () -> FieldSnapshot? = { nil }
    var focusField: () -> Void = {}
    @Published private(set) var succeeded = false
    private var recordingID: UUID?
    var hasRecording: Bool { recordingID != nil }
    func contains(recording: UUID) -> Bool { recordingID == recording }
    private var before: FieldSnapshot?

    func reset() {
        recordingID = nil
        before = nil
        succeeded = false
    }

    func begin(recording: UUID) {
        before = readField()
        recordingID = before == nil ? nil : recording
        succeeded = false
    }

    func permitsVerification(recording: UUID, target: InsertionDestination) -> Bool {
        guard recordingID == recording, before != nil, readField() != nil,
              case .target(let destination) = target else { return false }
        return destination.pid == ProcessInfo.processInfo.processIdentifier
    }

    func accept(text: String, outcome: InsertionOutcome, recording: UUID, target: InsertionDestination) {
        guard outcome == .inserted, permitsVerification(recording: recording, target: target),
              let before, let after = readField(), !text.isEmpty else { return }
        let original = before.text as NSString
        guard before.selection.location <= original.length,
              before.selection.length <= original.length - before.selection.location else { return }
        succeeded = after.text == original.replacingCharacters(in: before.selection, with: text)
    }
}

struct OnboardingReadiness {
    var microphone: Bool
    var accessibility: Bool
    var engine: Bool
    var shortcut: Bool
    var readyForTrial: Bool { microphone && accessibility && engine && shortcut }

    func canContinue(from step: OnboardingStep, trialSucceeded: Bool) -> Bool {
        switch step {
        case .microphone: return microphone
        case .accessibility: return accessibility
        case .recognition: return engine
        case .tryIt: return readyForTrial && trialSucceeded
        }
    }
}

/// Deduplicates `setup_error` telemetry per open setup window and defers
/// Accessibility denial reporting until the user skips or closes without trust.
@MainActor
struct OnboardingSetupErrorTracker {
    private var reported: Set<String> = []
    private(set) var attemptedAccessibilityAction = false

    mutating func report(stage: AnalyticsClient.SetupErrorStage,
                         code: AnalyticsClient.SetupErrorCode,
                         analytics: AnalyticsClient?) {
        guard let analytics, analytics.isEnabled else { return }
        let key = "\(stage.rawValue):\(code.rawValue)"
        guard reported.insert(key).inserted else { return }
        analytics.recordSetupError(stage: stage, code: code)
    }

    mutating func noteAccessibilitySettingsOpened() {
        attemptedAccessibilityAction = true
    }

    mutating func noteAccessibilityResetRequested(analytics: AnalyticsClient?) {
        attemptedAccessibilityAction = true
        report(stage: .accessibility, code: .tccResetRequested, analytics: analytics)
    }

    mutating func noteSkip(at step: OnboardingStep,
                           accessibilityTrusted: Bool,
                           analytics: AnalyticsClient?) {
        guard !accessibilityTrusted, step == .accessibility || attemptedAccessibilityAction else { return }
        report(stage: .accessibility, code: .permissionNotGranted, analytics: analytics)
    }

    mutating func noteWindowClosed(accessibilityTrusted: Bool,
                                   analytics: AnalyticsClient?) {
        guard attemptedAccessibilityAction, !accessibilityTrusted else { return }
        report(stage: .accessibility, code: .permissionNotGranted, analytics: analytics)
    }
}
