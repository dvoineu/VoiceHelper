import AppKit
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var state: AppState
    @ObservedObject var onboarding: OnboardingState
    @ObservedObject private var models = ModelStore.shared
    @StateObject private var trial = OnboardingTrial()
    @State private var microphone = Permissions.microphoneAuthorized
    @State private var accessibility = Permissions.accessibilityTrusted
    @State private var installLocation = Permissions.installLocation()
    @State private var signatureKind = Permissions.currentSignatureKind()
    @State private var duplicateURLs = Permissions.duplicateApplicationURLs()
    @State private var resetOutcome: Permissions.AccessibilityResetOutcome?
    @State private var isResettingAccessibility = false
    @State private var setupErrors = OnboardingSetupErrorTracker()
    private let isDevelopmentBuild = AppIdentity.isDevelopment()
    let close: () -> Void

    private var readiness: OnboardingReadiness {
        let engine: Bool
        switch state.provider {
        case .local:
            engine = models.isDownloaded(state.localModelID)
                || models.rows.contains { $0.id == state.localModelID && $0.isDownloading }
                || models.presetDownload != nil
        case .openai, .deepgram:
            let key = state.provider == .openai ? state.openAIKey : state.deepgramKey
            let model = state.provider == .openai ? state.openAIModel : state.deepgramModel
            let keyError = state.provider == .openai ? state.openAIKeyError : state.deepgramKeyError
            if case .ok = state.keyCheck {
                engine = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && keyError == nil
                    && (state.provider != .openai || ProviderProbe.isProbeableBaseURL(state.openAIBaseURL))
            } else { engine = false }
        }
        return .init(microphone: microphone, accessibility: accessibility, engine: engine,
                     shortcut: state.toggleHotkey != nil && state.conflict(for: .toggle) == nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                Text(String(localized: "Welcome to Frazia"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 12) {
                    ForEach(OnboardingStep.allCases) { step in
                        Button {
                            move(to: step)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: stepSymbol(step))
                                Text(step.title)
                            }
                            .font(.callout)
                            .foregroundStyle(stepColor(step))
                        }
                        .buttonStyle(.plain)
                        .disabled(step.rawValue > onboarding.step.rawValue || state.phase != .idle)
                        .accessibilityAddTraits(step == onboarding.step ? .isSelected : [])
                        if step != .tryIt { Spacer(minLength: 0) }
                    }
                }
            }
            .padding(24)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button(String(localized: "Skip setup")) {
                    let trusted = accessibility || Permissions.accessibilityTrusted
                    setupErrors.noteSkip(at: onboarding.step, accessibilityTrusted: trusted, analytics: activeAnalytics)
                    onboarding.skip()
                    close()
                }
                    .help(String(localized: "Dictation may need more setup. You can return from Settings → General."))
                    .disabled(state.phase != .idle)
                Spacer()
                if onboarding.step != .microphone {
                    Button(String(localized: "Back")) {
                        move(to: OnboardingStep(rawValue: onboarding.step.rawValue - 1) ?? .microphone)
                    }
                    .disabled(state.phase != .idle)
                }
                Button(onboarding.step == .tryIt ? String(localized: "Done") : String(localized: "Continue")) {
                    if onboarding.step == .tryIt {
                        if onboarding.complete(trialSucceeded: trial.succeeded) { close() }
                    } else if let next = OnboardingStep(rawValue: onboarding.step.rawValue + 1) {
                        move(to: next)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.phase != .idle || !readiness.canContinue(from: onboarding.step, trialSucceeded: trial.succeeded))
            }
            .padding(20)
        }
        .frame(minWidth: 720, minHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            var ticks = 0
            while !Task.isCancelled {
                refreshPermissions(includeEnvironment: ticks % 5 == 0)
                ticks += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        .onDisappear {
            let trusted = accessibility || Permissions.accessibilityTrusted
            setupErrors.noteWindowClosed(accessibilityTrusted: trusted, analytics: activeAnalytics)
            state.stopMicrophoneTest()
            if state.onboardingTrial === trial { state.onboardingTrial = nil }
        }
    }

    @ViewBuilder private var content: some View {
        switch onboarding.step {
        case .microphone:
            VStack(alignment: .leading, spacing: 12) {
                Text(String(localized: "Frazia types what you say")).font(.title2.bold())
                SettingCaption(String(localized: "First, allow microphone access and check that your voice reaches the green zone."))
                if microphone {
                    StatusBadge(String(localized: "Allowed"), tone: .success)
                    Form { MicrophoneSection(state: state, devices: state.audioDevices) }
                        .formStyle(.grouped)
                } else {
                    Button(String(localized: "Allow Microphone…")) {
                        Task {
                            _ = await Permissions.requestMicrophone()
                            refreshPermissions()
                            if !microphone {
                                reportSetupError(stage: .microphone, code: .permissionNotGranted)
                                Permissions.openSystemSettings(.microphone)
                            }
                        }
                    }
                    SettingCaption(String(localized: "If access is denied or restricted, allow Frazia in System Settings → Privacy & Security → Microphone."))
                    Spacer()
                }
                if !state.microphoneTestMessage.isEmpty {
                    SettingCaption(state.microphoneTestMessage)
                }
                SettingCaption(String(localized: "You can close this window and resume later. Skip setup leaves dictation unconfigured."))
            }.padding(24)
        case .accessibility:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "accessibility").font(.system(size: 40)).foregroundStyle(Tone.accent.color)
                    Text(String(localized: "Insert text where you are typing")).font(.title2.bold())
                    Text(String(localized: "Allow Accessibility access so Frazia can insert dictation into the focused text field."))
                    SettingCaption(String(localized: "Enable Frazia in System Settings → Privacy & Security → Accessibility. This window checks access automatically."))
                    AccessibilityEnvironmentNotices(
                        installLocation: installLocation,
                        signatureKind: signatureKind,
                        duplicateURLs: duplicateURLs,
                        isDevelopmentBuild: isDevelopmentBuild
                    )
                    if accessibility {
                        StatusBadge(String(localized: "Allowed"), tone: .success)
                    } else {
                        HStack(spacing: 10) {
                            Button(String(localized: "Open Accessibility Settings…")) {
                                setupErrors.noteAccessibilitySettingsOpened()
                                Permissions.promptForAccessibility()
                                Permissions.openSystemSettings(.accessibility)
                            }
                            .buttonStyle(.borderedProminent)
                            Button(String(localized: "Reset & Request Again…")) {
                                setupErrors.noteAccessibilityResetRequested(analytics: activeAnalytics)
                                isResettingAccessibility = true
                                Task {
                                    let outcome = await Permissions.resetAndPromptForAccessibilityAsync()
                                    resetOutcome = outcome
                                    isResettingAccessibility = false
                                    refreshPermissions(includeEnvironment: true)
                                }
                            }
                            .disabled(isResettingAccessibility)
                        }
                        SettingCaption(String(localized: "Already switched on in System Settings after an update? Reset the outdated entry and turn Frazia on again."))
                        if let resetOutcome {
                            AccessibilityResetOutcomeNotice(outcome: resetOutcome)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: accessibility) { granted in
                if granted { resetOutcome = nil }
            }
        case .recognition:
            RecognitionTab(state: state, isOnboarding: true)
                .onAppear {
                    prepareModel()
                    if state.provider != .local { state.scheduleKeyCheck() }
                }
                .onChange(of: state.provider) { provider in
                    if provider != .local { state.scheduleKeyCheck() }
                }
                .onChange(of: state.keyCheck) { result in
                    switch result {
                    case .rejected: reportSetupError(stage: .provider, code: .rejected)
                    case .offline: reportSetupError(stage: .provider, code: .offline)
                    default: break
                    }
                }
                .onChange(of: models.rows.first(where: { $0.id == state.localModelID })?.error != nil) { failed in
                    if failed && state.provider == .local { reportSetupError(stage: .model, code: .downloadFailed) }
                }
        case .tryIt:
            OnboardingTryView(state: state, trial: trial, readiness: readiness, repair: move)
                .onAppear { state.onboardingTrial = trial }
                .onDisappear {
                    if state.onboardingTrial === trial { state.onboardingTrial = nil }
                    trial.reset()
                }
        }
    }

    private func refreshPermissions(includeEnvironment: Bool = false) {
        microphone = Permissions.microphoneAuthorized
        accessibility = Permissions.accessibilityTrusted
        if includeEnvironment {
            installLocation = Permissions.installLocation()
            duplicateURLs = Permissions.duplicateApplicationURLs()
        }
    }

    private var activeAnalytics: AnalyticsClient? {
        state === AppState.shared ? AnalyticsClient.shared : nil
    }

    private func reportSetupError(stage: AnalyticsClient.SetupErrorStage, code: AnalyticsClient.SetupErrorCode) {
        setupErrors.report(stage: stage, code: code, analytics: activeAnalytics)
    }

    private func stepSymbol(_ step: OnboardingStep) -> String {
        guard step.rawValue < onboarding.step.rawValue else { return "\(step.rawValue + 1).circle.fill" }
        return readiness.canContinue(from: step, trialSucceeded: trial.succeeded)
            ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
    }

    private func stepColor(_ step: OnboardingStep) -> Color {
        if step == onboarding.step { return Tone.accent.color }
        guard step.rawValue < onboarding.step.rawValue else { return .secondary }
        return readiness.canContinue(from: step, trialSucceeded: trial.succeeded) ? Tone.success.color : Tone.attention.color
    }

    private func move(to step: OnboardingStep) {
        state.stopMicrophoneTest()
        onboarding.go(to: step)
    }

    private func prepareModel() {
        // Respect an existing selection, including the old Base default if downloaded.
        guard state.provider == .local, UserDefaults.standard.object(forKey: "localModelID") == nil,
              !models.isDownloaded(state.localModelID) else { return }
        state.localModelID = ModelRecommendation.current(language: state.languageCode).modelID
    }
}

private struct OnboardingTryView: View {
    @ObservedObject var state: AppState
    @ObservedObject var trial: OnboardingTrial
    let readiness: OnboardingReadiness
    let repair: (OnboardingStep) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(String(localized: "Try dictation")).font(.title2.bold())
                HotkeyRow(title: String(localized: "Start or stop"), subtitle: state.hotkeyMode.summary,
                          action: .toggle, hotkey: $state.toggleHotkey,
                          conflict: state.conflict(for: .toggle), allowClear: false)
                SettingCaption(String(localized: "Click the field below. Tap your dictation shortcut to start, speak a phrase, then tap it again to insert."))
                if state.hotkeyMode == .pressAndHold {
                    SettingCaption(String(localized: "You can also hold the shortcut while speaking and release it to insert."))
                }
                OnboardingTrialEditor(trial: trial)
                    .frame(height: 105)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.35)))
                HStack {
                    Button(state.phase == .recording ? String(localized: "Stop Dictation") : String(localized: "Start Dictation")) {
                        trial.focusField()
                        state.toggleDictation()
                    }
                    .disabled((state.phase != .idle && state.phase != .recording) || (state.phase == .idle && !readiness.readyForTrial))
                    if state.phase != .idle {
                        Button(String(localized: "Cancel Dictation")) { state.cancelDictation() }
                    }
                    Spacer()
                    if let shortcut = state.pasteLastHotkey { KeyCap(shortcut.keyCapDisplay) }
                    KeyCap("esc")
                }
                if !readiness.microphone {
                    InlineNotice(tone: .attention, text: String(localized: "Microphone access is needed."),
                                 action: (String(localized: "Microphone"), { repair(.microphone) }))
                } else if !readiness.accessibility {
                    InlineNotice(tone: .attention, text: String(localized: "Accessibility access is needed."),
                                 action: (String(localized: "Accessibility"), { repair(.accessibility) }))
                } else if !readiness.engine {
                    InlineNotice(tone: .attention, text: String(localized: "Choose a downloaded model or check your API key before trying dictation."),
                                 action: (String(localized: "Recognition"), { repair(.recognition) }))
                }
                if trial.succeeded {
                    InlineNotice(tone: .success, text: String(localized: "Your trial phrase was inserted. You are ready to dictate in other apps."))
                } else if state.hudResult != .none {
                    InlineNotice(tone: state.hudIsError ? .attention : .neutral, text: state.hudMessage)
                }
                SettingCaption(String(localized: "The trial checks only this field. Your insertion and storage settings stay unchanged. No Return key is sent after the trial."))
            }.padding(24)
        }
        .onChange(of: state.provider) { _ in trial.reset() }
        .onChange(of: state.localModelID) { _ in trial.reset() }
        .onChange(of: state.languageCode) { _ in trial.reset() }
        .onChange(of: state.openAIBaseURL) { _ in trial.reset() }
        .onChange(of: state.openAIModel) { _ in trial.reset() }
        .onChange(of: state.deepgramModel) { _ in trial.reset() }
        .onChange(of: state.openAIKey) { _ in trial.reset() }
        .onChange(of: state.deepgramKey) { _ in trial.reset() }
        .onChange(of: state.insertMethod) { _ in trial.reset() }
    }
}

/// A native multiline field exposes the same AX selection and insertion path as
/// other macOS editors. SwiftUI never replaces its text after an insertion.
private struct OnboardingTrialEditor: NSViewRepresentable {
    let trial: OnboardingTrial

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.isRichText = false
        editor.font = .systemFont(ofSize: 15)
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.setAccessibilityIdentifier("onboarding-trial")
        editor.setAccessibilityLabel(String(localized: "Trial dictation field"))
        trial.readField = { [weak editor] in
            guard let editor, let window = editor.window, window.isKeyWindow,
                  window.firstResponder === editor else { return nil }
            return .init(text: editor.string, selection: editor.selectedRange())
        }
        trial.focusField = { [weak editor] in
            guard let editor else { return }
            editor.window?.makeFirstResponder(editor)
        }
        DispatchQueue.main.async { trial.focusField() }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
