import AppKit
import AVFoundation
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var state: AppState
    @ObservedObject var onboarding: OnboardingState
    @ObservedObject private var models = ModelStore.shared
    @ObservedObject private var permissionGuide = PermissionGuideCoordinator.shared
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
                if onboarding.step != .access {
                    Button(String(localized: "Back")) {
                        move(to: OnboardingStep(rawValue: onboarding.step.rawValue - 1) ?? .access)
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
                refreshPermissions(includeEnvironment: ticks % 10 == 0)
                ticks += 1
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        .onChange(of: permissionGuide.phase) { _ in
            refreshPermissions()
        }
        .onDisappear {
            permissionGuide.cancel(ifSourcePrefix: "onboarding.")
            let trusted = accessibility || Permissions.accessibilityTrusted
            setupErrors.noteWindowClosed(accessibilityTrusted: trusted, analytics: activeAnalytics)
            state.stopMicrophoneTest()
            if state.onboardingTrial === trial { state.onboardingTrial = nil }
        }
    }

    @ViewBuilder private var content: some View {
        switch onboarding.step {
        case .access:
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Tone.accent.color.opacity(0.14))
                            Image(systemName: "gearshape.2.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(Tone.accent.color)
                        }
                        .frame(width: 52, height: 52)
                        .accessibilityHidden(true)

                        Text(String(localized: "Allow access for Frazia"))
                            .font(.title2.bold())
                        Text(String(localized: "Allow both so Frazia can hear your voice and insert text into any app."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 4)

                    VStack(spacing: 12) {
                        PermissionGuideCard(
                            target: .microphone,
                            sourceID: "onboarding.microphone",
                            granted: microphone,
                            coordinator: permissionGuide,
                            onAllow: requestMicrophoneAccess
                        )
                        PermissionGuideCard(
                            target: .accessibility,
                            sourceID: "onboarding.accessibility",
                            granted: accessibility,
                            coordinator: permissionGuide,
                            onAllow: requestAccessibilityAccess
                        )
                    }

                    AccessibilityEnvironmentNotices(
                        installLocation: installLocation,
                        signatureKind: signatureKind,
                        duplicateURLs: duplicateURLs,
                        isDevelopmentBuild: isDevelopmentBuild
                    )

                    if microphone {
                        OnboardingMicrophoneCheckCard(state: state, devices: state.audioDevices)
                    }

                    if !accessibility {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .center, spacing: 10) {
                                SettingCaption(String(localized: "Already switched on in System Settings after an update? Reset the outdated entry and turn Frazia on again."))
                                Spacer(minLength: 8)
                                Button(String(localized: "Reset & Request Again…")) {
                                    setupErrors.noteAccessibilityResetRequested(analytics: activeAnalytics)
                                    isResettingAccessibility = true
                                    Task {
                                        let ok = await Permissions.resetAccessibilityForGuidedSetupAsync()
                                        resetOutcome = ok ? .resetAndPrompted : .resetFailed
                                        isResettingAccessibility = false
                                        refreshPermissions(includeEnvironment: true)
                                        if ok {
                                            startAccessibilityGuide()
                                        }
                                    }
                                }
                                .controlSize(.small)
                                .disabled(isResettingAccessibility || permissionGuide.isActive)
                            }
                            if let resetOutcome {
                                AccessibilityResetOutcomeNotice(outcome: resetOutcome)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    SettingCaption(String(localized: "You can close this window and resume later. Skip setup leaves dictation unconfigured."))
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .frame(maxWidth: 540)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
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

    private func requestMicrophoneAccess() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            Task {
                _ = await Permissions.requestMicrophone()
                refreshPermissions()
                if !microphone {
                    reportSetupError(stage: .microphone, code: .permissionNotGranted)
                    permissionGuide.start(
                        target: .microphone,
                        sourceID: "onboarding.microphone",
                        allowAppDrop: false,
                        onGranted: { refreshPermissions() }
                    )
                }
            }
        } else if !microphone {
            reportSetupError(stage: .microphone, code: .permissionNotGranted)
            permissionGuide.start(
                target: .microphone,
                sourceID: "onboarding.microphone",
                allowAppDrop: false,
                onGranted: { refreshPermissions() }
            )
        }
    }

    private func requestAccessibilityAccess() {
        setupErrors.noteAccessibilitySettingsOpened()
        startAccessibilityGuide()
    }

    private func startAccessibilityGuide() {
        let allowDrop = !installLocation.needsMoveToApplications(isDevelopmentBuild: isDevelopmentBuild)
        permissionGuide.start(
            target: .accessibility,
            sourceID: "onboarding.accessibility",
            allowAppDrop: allowDrop,
            onResetRequested: {
                setupErrors.noteAccessibilityResetRequested(analytics: activeAnalytics)
            },
            onGranted: {
                resetOutcome = nil
                refreshPermissions(includeEnvironment: true)
            }
        )
    }

    private func move(to step: OnboardingStep) {
        permissionGuide.cancel(ifSourcePrefix: "onboarding.")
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
                                 action: (String(localized: "Access"), { repair(.access) }))
                } else if !readiness.accessibility {
                    InlineNotice(tone: .attention, text: String(localized: "Accessibility access is needed."),
                                 action: (String(localized: "Access"), { repair(.access) }))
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

private struct OnboardingMicrophoneCheckCard: View {
    @ObservedObject var state: AppState
    @ObservedObject var devices: AudioDeviceManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(String(localized: "Check Microphone"))
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Picker(String(localized: "Microphone"), selection: $devices.selectedUID) {
                    Text(AppDelegate.autoMicrophoneTitle(devices)).tag("")
                    ForEach(devices.snapshot.orderedForPicker) { input in
                        Text(input.displayName).tag(input.uid)
                    }
                    if !devices.selectedUID.isEmpty,
                       !devices.snapshot.inputs.contains(where: { $0.uid == devices.selectedUID }) {
                        Text(String(localized: "Unavailable microphone")).tag(devices.selectedUID)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                .disabled(state.phase != .idle)
            }

            HStack(spacing: 10) {
                LevelMeter(level: state.microphoneTestLevel)
                StatusBadge(state.microphoneVerdict.title, tone: state.microphoneVerdict.tone)
            }

            if let input = devices.currentInput {
                if devices.autoSubstituted {
                    SettingCaption(String(localized: "The system input is a virtual device, so Auto uses this microphone instead."))
                } else if input.isVirtual {
                    InlineNotice(
                        tone: .attention,
                        text: String(localized: "Virtual devices often record silence. Choose a physical microphone if recognition comes back empty.")
                    )
                }
            } else {
                InlineNotice(
                    tone: .attention,
                    text: String(localized: "The selected microphone is unavailable. Choose an available microphone.")
                )
            }

            if let error = devices.error {
                InlineNotice(tone: .failure, text: error)
            }

            SettingCaption(String(localized: "Speak in your normal voice: the bar should reach the green zone. Audio is not saved."))

            if !state.microphoneTestMessage.isEmpty {
                SettingCaption(state.microphoneTestMessage)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .onAppear {
            if state.phase == .idle { state.startMicrophoneMonitor() }
        }
        .onDisappear {
            state.stopMicrophoneTest()
        }
        .onChange(of: state.phase) { phase in
            if phase == .idle {
                state.startMicrophoneMonitor()
            } else {
                state.stopMicrophoneTest()
            }
        }
        .onChange(of: devices.selectedUID) { _ in
            if state.phase == .idle {
                state.stopMicrophoneTest()
                state.startMicrophoneMonitor()
            }
        }
    }
}
