import AppKit
import AVFoundation
import Combine
import ServiceManagement
import SwiftUI

/// System Settings–style window: sidebar sections, a permissions banner on
/// top of every section, one-line explanations under each setting.
struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var updates: UpdateController
    @StateObject private var permissions = PermissionMonitor()

    @MainActor
    init(state: AppState, updates: UpdateController? = nil) {
        self.state = state
        self.updates = updates ?? UpdateController(state: state, startSparkle: false)
    }

    var body: some View {
        NavigationSplitView {
            List(AppState.SettingsTab.visible, selection: Binding(get: { state.settingsTab }, set: { if let value = $0 { state.settingsTab = value } })) { section in
                Label { Text(section.title) } icon: { SectionIcon(section: section) }
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
            .background {
                ForEach(Array(AppState.SettingsTab.visible.enumerated()), id: \.element.id) { index, section in
                    if index < 8 {
                        Button("") { state.settingsTab = section }
                            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
                }
            }
        } detail: {
            detail
                .safeAreaInset(edge: .top, spacing: 0) {
                    if state.settingsTab != .general {
                        PermissionBanner(state: state, permissions: permissions)
                    }
                }
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(state.settingsTab.title)
        }
        .frame(minWidth: 720, minHeight: 540)
    }

    @ViewBuilder private var detail: some View {
        switch state.settingsTab {
        case .general: GeneralTab(state: state, updates: updates, permissions: permissions)
        case .microphone: MicrophoneTab(state: state)
        case .recognition: RecognitionTab(state: state)
        case .insertion: InsertionTab(state: state)
        case .apps: EmptyView()
        case .dictionary: EmptyView()
        case .history: DictationsTab(state: state, library: state.dictations)
        case .shortcuts: ShortcutsTab(state: state)
        }
    }
}

extension AppState.SettingsTab {
    /// Sections whose feature is not shipped yet stay hidden, so the sidebar never shows an empty page.
    static var visible: [Self] {
        allCases.filter { tab in
            switch tab {
            case .apps: return FeatureFlags.appProfiles
            case .dictionary: return FeatureFlags.dictionary
            default: return true
            }
        }
    }
    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .microphone: return String(localized: "Microphone")
        case .recognition: return String(localized: "Recognition")
        case .insertion: return String(localized: "Insertion")
        case .apps: return String(localized: "Apps")
        case .dictionary: return String(localized: "Dictionary")
        case .history: return String(localized: "Dictations")
        case .shortcuts: return String(localized: "Shortcuts")
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .microphone: return "mic.fill"
        case .recognition: return "waveform"
        case .insertion: return "text.cursor"
        case .apps: return "square.grid.2x2.fill"
        case .dictionary: return "character.book.closed.fill"
        case .history: return "clock.fill"
        case .shortcuts: return "keyboard.fill"
        }
    }
    var color: Color {
        switch self {
        case .general: return .gray
        case .microphone: return Tone.recording.color
        case .recognition: return .purple
        case .insertion: return .blue
        case .apps: return .teal
        case .dictionary: return Tone.success.color
        case .history: return Tone.attention.color
        case .shortcuts: return .pink
        }
    }
}

private struct SectionIcon: View {
    let section: AppState.SettingsTab
    var body: some View {
        Image(systemName: section.symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 20, height: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(section.color.gradient))
            .accessibilityHidden(true)
    }
}

/// Polls Microphone and Accessibility once a second while Settings is open,
/// so granting access needs no restart. Shared by the banner and General.
private final class PermissionMonitor: ObservableObject {
    @Published private(set) var micGranted = Permissions.microphoneAuthorized
    @Published private(set) var axGranted = Permissions.accessibilityTrusted
    @Published private(set) var installLocation = Permissions.installLocation()
    @Published private(set) var signatureKind = Permissions.currentSignatureKind()
    @Published private(set) var duplicateURLs = Permissions.duplicateApplicationURLs()
    let isDevelopmentBuild = AppIdentity.isDevelopment()
    private var timer: AnyCancellable?
    private var ticks = 0

    init() {
        timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }

    func refresh(includeEnvironment: Bool = false) {
        let mic = Permissions.microphoneAuthorized, ax = Permissions.accessibilityTrusted
        if mic != micGranted { micGranted = mic }
        if ax != axGranted { axGranted = ax }
        ticks += 1
        if includeEnvironment || ticks % 5 == 0 {
            let location = Permissions.installLocation()
            if location != installLocation { installLocation = location }
            let duplicates = Permissions.duplicateApplicationURLs()
            if duplicates != duplicateURLs { duplicateURLs = duplicates }
        }
    }
}

/// Shown above non-General sections while Microphone or Accessibility is missing.
private struct PermissionBanner: View {
    @ObservedObject var state: AppState
    @ObservedObject var permissions: PermissionMonitor
    @ObservedObject private var permissionGuide = PermissionGuideCoordinator.shared
    private var micGranted: Bool { permissions.micGranted }
    private var axGranted: Bool { permissions.axGranted }
    private let sourceID = "settings.banner"

    var body: some View {
        Group {
            if !micGranted || !axGranted {
                Group {
                    if permissionGuide.isDetached(sourceID: sourceID) {
                        HStack {
                            Spacer(minLength: 0)
                            Text(String(localized: "Complete in System Settings"))
                                .font(.caption.weight(.semibold))
                                .tracking(0.8)
                                .textCase(.uppercase)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                                .padding(4)
                        )
                    } else {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.attention.color)
                            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(buttonTitle) { allow() }
                                .disabled(permissionGuide.isAnotherCardActive(excluding: sourceID))
                        }
                        .padding(10)
                        .background(Tone.attention.fill)
                    }
                }
                .background(PermissionCardAnchor(id: sourceID, coordinator: permissionGuide))
                .onChange(of: permissionGuide.phase) { _ in refresh() }
            }
        }
    }

    private var message: String {
        switch (micGranted, axGranted) {
        case (false, false): return String(localized: "Microphone and Accessibility access are needed.")
        case (false, true): return String(localized: "Without Microphone access, recording cannot start.")
        default: return String(localized: "Without Accessibility access, text cannot be inserted into other apps.")
        }
    }

    private var buttonTitle: String {
        (!micGranted && !axGranted) ? String(localized: "Open General") : String(localized: "Allow…")
    }

    private func refresh() { permissions.refresh() }

    private func allow() {
        if !micGranted && !axGranted {
            state.settingsTab = .general
        } else if !micGranted {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Task {
                    _ = await Permissions.requestMicrophone()
                    refresh()
                    if !Permissions.microphoneAuthorized {
                        permissionGuide.start(
                            target: .microphone,
                            sourceID: sourceID,
                            allowAppDrop: false,
                            onGranted: { refresh() }
                        )
                    }
                }
            } else {
                permissionGuide.start(
                    target: .microphone,
                    sourceID: sourceID,
                    allowAppDrop: false,
                    onGranted: { refresh() }
                )
            }
        } else {
            let allowDrop = !permissions.installLocation.needsMoveToApplications(isDevelopmentBuild: permissions.isDevelopmentBuild)
            permissionGuide.start(
                target: .accessibility,
                sourceID: sourceID,
                allowAppDrop: allowDrop,
                onGranted: { refresh() }
            )
        }
    }
}

// MARK: - General

private struct GeneralTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var updates: UpdateController
    @ObservedObject var permissions: PermissionMonitor
    @State private var loginStatus = SMAppService.mainApp.status

    var body: some View {
        Form {
            PermissionStatusSection(permissions: permissions)
            Section(String(localized: "Startup")) {
                Toggle(String(localized: "Open at login"), isOn: $state.launchAtLogin)
                    .onChange(of: state.launchAtLogin) { _ in loginStatus = SMAppService.mainApp.status }
                loginStatusView
                Toggle(String(localized: "Play sound when recording starts and stops"), isOn: $state.playSounds)
            }
            Section(String(localized: "Menu Bar")) {
                Toggle(String(localized: "Use classic menu"), isOn: $state.useClassicMenu)
                SettingCaption(String(localized: "Show the system drop-down menu on left click instead of the Control Panel. Right-click always opens the classic menu."))
                Toggle(String(localized: "Menu bar icon gestures"), isOn: $state.menuBarGesturesEnabled)
                SettingCaption(String(localized: "Option-click toggles dictation; scrolling over the icon switches dictation language."))
                Toggle(String(localized: "Hide dictation text in menu panel"), isOn: $state.hideDictationTextInPanel)
                SettingCaption(String(localized: "Shows only app names and times in the menu panel until you open Dictations."))
            }
            Section(String(localized: "Analytics")) {
                SettingCaption(AnalyticsClient.shared.isAvailable
                    ? String(localized: "Frazia automatically sends limited usage statistics to PostHog. Audio and dictation text are not included.")
                    : String(localized: "Usage analytics are disabled in this build."))
                Button(String(localized: "Connect website visit…")) {
                    (NSApp.delegate as? AppDelegate)?.beginAnalyticsLink()
                }
                .disabled(!AnalyticsClient.shared.isAvailable || state !== AppState.shared)
                SettingCaption(String(localized: "Opens your browser to connect this installation with your website visit."))
            }
            Section(String(localized: "Updates")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Frazia \(versionString)")
                        if updates.isInstallDeferredForDictation {
                            SettingCaption(String(localized: "Update will finish installing after dictation ends"))
                        } else if let version = updates.availableUpdateVersion {
                            SettingCaption(String(localized: "Update \(version) is available"))
                        } else if let reason = updates.eligibility.disabledReason {
                            SettingCaption(reason)
                        }
                    }
                    Spacer()
                    Button(String(localized: "Check for Updates…")) {
                        updates.checkForUpdates()
                    }
                    .disabled(!updates.eligibility.isEnabled || !updates.canCheckForUpdates || state.phase != .idle)
                }
                Toggle(String(localized: "Check for updates automatically"), isOn: $updates.automaticallyChecksForUpdates)
                    .disabled(!updates.eligibility.isEnabled)
                Picker(String(localized: "Update channel"), selection: $updates.channel) {
                    ForEach(UpdateChannel.allCases) { channel in
                        Text(channel.title).tag(channel)
                    }
                }
                .disabled(!updates.eligibility.isEnabled)
                if let error = updates.lastUpdateError {
                    InlineNotice(tone: .attention, text: error)
                }
                SettingCaption(String(localized: "Frazia checks dvoineu.github.io over HTTPS for signed release metadata. Audio, dictation text, and device details are not sent."))
            }
            Section(String(localized: "About")) {
                Button(String(localized: "Repeat Initial Setup…")) {
                    (NSApp.delegate as? AppDelegate)?.showOnboardingWindow(restart: true)
                }
                .disabled(state.phase != .idle)
                if FeatureFlags.supportReport {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Support report"))
                            SettingCaption(String(localized: "Without audio or dictation text"))
                        }
                        Spacer()
                        Button(String(localized: "Save Report…")) {}
                    }
                }
                if let url = URL(string: "https://dvoineu.github.io/Frazia/") {
                    Link(String(localized: "Help and tips"), destination: url)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loginStatus = SMAppService.mainApp.status
            permissions.refresh(includeEnvironment: true)
        }
    }

    @ViewBuilder private var loginStatusView: some View {
        switch loginStatus {
        case .enabled:
            SettingCaption(String(localized: "Enabled in System Settings › Login Items"))
        case .requiresApproval:
            InlineNotice(
                tone: .attention,
                text: String(localized: "Allow Frazia in Login Items"),
                action: (String(localized: "Open…"), { SMAppService.openSystemSettingsLoginItems() })
            )
        case .notRegistered, .notFound:
            EmptyView()
        @unknown default:
            EmptyView()
        }
    }

    private var versionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !build.isEmpty, build != short {
            return "\(short) (\(build))"
        }
        return short
    }
}

private struct PermissionStatusSection: View {
    @ObservedObject var permissions: PermissionMonitor
    @ObservedObject private var permissionGuide = PermissionGuideCoordinator.shared
    @State private var resetOutcome: Permissions.AccessibilityResetOutcome?
    @State private var isResettingAccessibility = false
    private var micGranted: Bool { permissions.micGranted }
    private var axGranted: Bool { permissions.axGranted }

    var body: some View {
        Section(String(localized: "Access")) {
            VStack(spacing: 10) {
                PermissionGuideCard(
                    target: .microphone,
                    sourceID: "settings.microphone",
                    granted: micGranted,
                    compact: true,
                    coordinator: permissionGuide,
                    onAllow: requestMicrophoneAccess
                )
                PermissionGuideCard(
                    target: .accessibility,
                    sourceID: "settings.accessibility",
                    granted: axGranted,
                    compact: true,
                    coordinator: permissionGuide,
                    onAllow: requestAccessibilityAccess
                )
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))

            if !axGranted {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        SettingCaption(String(localized: "Already switched on in System Settings after an update? Reset the outdated entry and turn Frazia on again."))
                        Spacer(minLength: 8)
                        Button(String(localized: "Reset & Request Again…")) {
                            isResettingAccessibility = true
                            Task {
                                let ok = await Permissions.resetAccessibilityForGuidedSetupAsync()
                                resetOutcome = ok ? .resetAndPrompted : .resetFailed
                                isResettingAccessibility = false
                                permissions.refresh(includeEnvironment: true)
                                if ok {
                                    requestAccessibilityAccess()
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
            }
            AccessibilityEnvironmentNotices(
                installLocation: permissions.installLocation,
                signatureKind: permissions.signatureKind,
                duplicateURLs: permissions.duplicateURLs,
                isDevelopmentBuild: permissions.isDevelopmentBuild
            )
        }
        .onChange(of: axGranted) { granted in
            if granted { resetOutcome = nil }
        }
        .onChange(of: permissionGuide.phase) { _ in
            permissions.refresh(includeEnvironment: true)
        }
        .onDisappear {
            permissionGuide.cancel(ifSourcePrefix: "settings.")
        }
    }

    private func requestMicrophoneAccess() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            Task {
                _ = await Permissions.requestMicrophone()
                permissions.refresh()
                if !Permissions.microphoneAuthorized {
                    permissionGuide.start(
                        target: .microphone,
                        sourceID: "settings.microphone",
                        allowAppDrop: false,
                        onGranted: { permissions.refresh() }
                    )
                }
            }
        } else {
            permissionGuide.start(
                target: .microphone,
                sourceID: "settings.microphone",
                allowAppDrop: false,
                onGranted: { permissions.refresh() }
            )
        }
    }

    private func requestAccessibilityAccess() {
        let allowDrop = !permissions.installLocation.needsMoveToApplications(isDevelopmentBuild: permissions.isDevelopmentBuild)
        permissionGuide.start(
            target: .accessibility,
            sourceID: "settings.accessibility",
            allowAppDrop: allowDrop,
            onGranted: {
                resetOutcome = nil
                permissions.refresh(includeEnvironment: true)
            }
        )
    }
}

struct AccessibilityEnvironmentNotices: View {
    let installLocation: Permissions.InstallLocation
    let signatureKind: Permissions.SignatureKind
    let duplicateURLs: [URL]
    let isDevelopmentBuild: Bool

    var body: some View {
        if installLocation.needsMoveToApplications(isDevelopmentBuild: isDevelopmentBuild) {
            InlineNotice(
                tone: .attention,
                text: installLocation == .diskImage
                    ? String(localized: "Frazia is running from the disk image. Quit Frazia, drag it to Applications, and open it from there so permissions stay saved.")
                    : String(localized: "Frazia is running outside Applications. Quit Frazia, move it to Applications, and open it from there so permissions stay saved."),
                action: (String(localized: "Show in Finder"), { Permissions.revealCurrentAppInFinder() })
            )
        }
        if !isDevelopmentBuild && signatureKind.losesAccessibilityOnUpdate {
            InlineNotice(
                tone: .attention,
                text: String(localized: "This test build has no developer certificate, so macOS will ask for Accessibility again after an update.")
            )
        }
        if let duplicate = duplicateURLs.first {
            InlineNotice(
                tone: .attention,
                text: String(localized: "Another copy of Frazia was found on this Mac. Keep only the copy in Applications so macOS applies permissions to the right version."),
                action: (String(localized: "Show Duplicate"), { Permissions.revealInFinder(duplicate) })
            )
        }
    }
}

struct AccessibilityResetOutcomeNotice: View {
    let outcome: Permissions.AccessibilityResetOutcome

    var body: some View {
        switch outcome {
        case .resetAndPrompted:
            InlineNotice(
                tone: .neutral,
                text: String(localized: "Outdated Accessibility entry cleared. Turn Frazia on in System Settings.")
            )
        case .resetFailed:
            InlineNotice(
                tone: .attention,
                text: String(localized: "Could not reset automatically. In System Settings → Accessibility, select Frazia, click “−” to remove it, then add Frazia from Applications.")
            )
        }
    }
}

// MARK: - Insertion

private struct InsertionTab: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "Method"), selection: $state.insertMethod) {
                    ForEach(TextInjector.Method.allCases) { method in
                        Text(method.label).tag(method)
                    }
                }
                SettingCaption(state.insertMethod.caption)
                Picker(String(localized: "Verification"), selection: $state.insertionReliability) {
                    ForEach(InsertionReliability.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                SettingCaption(state.insertionReliability.summary)
                Toggle(String(localized: "Restore my clipboard"), isOn: $state.restoreClipboard)
                SettingCaption(String(localized: "Right after pasting"))
            } header: {
                Text(String(localized: "How to insert"))
            } footer: {
                if FeatureFlags.appProfiles {
                    HStack(spacing: 4) {
                        Text(String(localized: "Some apps need a different method — configure them in"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button(String(localized: "Apps")) { state.settingsTab = .apps }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }

            Section(String(localized: "Voice commands")) {
                Toggle(String(localized: "Recognize commands at the end of a phrase"), isOn: $state.voiceCommandsEnabled)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(VoiceCommands.all) { command in
                        let visiblePhrases = command.phrases(for: state.languageCode)
                        HStack(spacing: 6) {
                            Text(visiblePhrases.map { "«\($0)»" }.joined(separator: ", "))
                                .font(.caption.weight(.medium))
                            Text("→")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(command.resultSymbol)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Tone.accent.color)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                        .overlay(Capsule(style: .continuous).strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1))
                        .accessibilityLabel(Text("\(visiblePhrases.joined(separator: ", ")), \(command.title)"))
                    }
                }
                .opacity(state.voiceCommandsEnabled ? 1 : 0.45)

                Toggle(String(localized: "\(SubmitKey.symbol(stoppingWith: state.toggleHotkey)) when stopping sends"), isOn: $state.submitWithModifier)
                SettingCaption(String(localized: "Hold while stopping dictation to press Return after insertion."))
            }

            Section(String(localized: "Dictation window")) {
                Picker(String(localized: "Position"), selection: $state.overlayMode) {
                    ForEach(OverlayMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 12) {
                    OverlayModeDiagram(mode: state.overlayMode)
                    SettingCaption(overlayCaption)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var overlayCaption: String {
        switch state.overlayMode {
        case .nearText:
            return String(localized: "Appears near the active text cursor.")
        case .bottom:
            return String(localized: "Appears centered near the bottom of the screen.")
        case .hidden:
            return String(localized: "No floating window; status stays in the menu bar.")
        }
    }
}

private struct OverlayModeDiagram: View {
    let mode: OverlayMode

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Circle()
                        .fill(mode == .hidden ? Tone.accent.color : Color.secondary.opacity(0.35))
                        .frame(width: 5, height: 5)
                        .padding(.trailing, 8)
                }
                .frame(height: 10)
                .background(Color.secondary.opacity(0.1))
                Spacer()
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 28, height: 3)
                Rectangle()
                    .fill(Tone.accent.color)
                    .frame(width: 1.5, height: 9)
            }
            .offset(x: -18, y: -4)

            if mode == .nearText {
                Capsule(style: .continuous)
                    .fill(Tone.accent.color)
                    .frame(width: 34, height: 9)
                    .offset(x: -4, y: 9)
            } else if mode == .bottom {
                Capsule(style: .continuous)
                    .fill(Tone.accent.color)
                    .frame(width: 42, height: 9)
                    .offset(x: 0, y: 20)
            }
        }
        .frame(width: 160, height: 60)
        .accessibilityHidden(true)
    }
}

// MARK: - Recognition

struct RecognitionTab: View {
    @ObservedObject var state: AppState
    var isOnboarding = false
    @ObservedObject private var models = ModelStore.shared
    @State private var useCustomURL = false
    @State private var confirmingUnusedCleanup = false
    #if FRAZIA_DEV_BENCHMARK
    private enum PendingModelSelection: Equatable {
        case speech(String)
        case cleanup(String)
    }
    @State private var pendingSelection: PendingModelSelection?
    @State private var selectedLocalEngine: LocalASREngineKind = .whisper
    @State private var modelPendingDelete: ModelStore.LocalModel?
    @State private var showingComparisonSheet = false
    @State private var showManualModelControls = false
    #endif

    private enum ServerPreset: String, CaseIterable, Identifiable {
        case openAI
        case groq
        case custom

        var id: String { rawValue }
        var title: String {
            switch self {
            case .openAI: return "OpenAI"
            case .groq: return "Groq"
            case .custom: return String(localized: "Custom URL…")
            }
        }
    }

    var body: some View {
        Form {
            Section(String(localized: "Engine")) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(STTProvider.cardOrder) { provider in
                        ChoiceCard(
                            title: provider.cardTitle,
                            subtitle: provider.cardSubtitle,
                            detail: provider.cardDetail,
                            isOn: state.provider == provider
                        ) {
                            state.provider = provider
                        }
                    }
                }
                Picker(String(localized: "Dictation language"), selection: $state.languageCode) {
                    ForEach(LanguageChoice.all) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                SettingCaption(String(localized: "Auto-detect can misidentify short phrases."))
            }

            switch state.provider {
            case .local:
                localModeSection
            case .openai:
                cloudSection(for: .openai)
            case .deepgram:
                cloudSection(for: .deepgram)
            }
            if !isOnboarding {
                customWordsSection
                #if FRAZIA_DEV_BENCHMARK
                if AppIdentity.isDevelopment() {
                    developerToolsSection
                    if showManualModelControls {
                        if state.provider == .local {
                            localSection
                        }
                        cleanupSection
                    }
                }
                #endif
            }
            if isOnboarding {
                Section(String(localized: "Dictation storage")) {
                    SettingCaption(String(localized: "Your current storage choice also applies to the trial. Change it in Settings → Dictations."))
                    Text(state.dictations.retention.title)
                    SettingCaption(String(localized: "With memory-only storage, dictations are removed when Frazia quits. Cloud processing follows the provider’s policy."))
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            models.refresh()
            useCustomURL = currentPreset == .custom
            #if FRAZIA_DEV_BENCHMARK
            if let activeEngine = models.model(for: state.localModelID)?.engine {
                selectedLocalEngine = activeEngine
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            models.refresh()
        }
        #if FRAZIA_DEV_BENCHMARK
        .onReceive(models.downloadEvents) { event in
            guard let pending = pendingSelection else { return }
            switch pending {
            case .speech(let id) where id == event.modelID:
                if event.completed { state.localModelID = id }
                pendingSelection = nil
            case .cleanup(let id) where id == event.modelID:
                if event.completed { state.cleanupModelID = id }
                pendingSelection = nil
            default:
                break
            }
        }
        .onChange(of: state.localModelID) { newID in
            if let engine = models.model(for: newID)?.engine {
                selectedLocalEngine = engine
            }
        }
        .sheet(isPresented: $showingComparisonSheet) {
            ModelComparisonSheet(state: state, record: nil)
        }
        .alert(
            modelPendingDelete.map { String(localized: "Delete \($0.displayName)?") } ?? "",
            isPresented: Binding(
                get: { modelPendingDelete != nil },
                set: { if !$0 { modelPendingDelete = nil } }
            ),
            presenting: modelPendingDelete
        ) { model in
            Button(String(localized: "Delete Model"), role: .destructive) {
                models.delete(model)
                modelPendingDelete = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                modelPendingDelete = nil
            }
        } message: { model in
            Text(String(localized: "Removes \(String(model.sizeMB)) MB from this Mac. You can download it again anytime."))
        }
        #endif
        .alert(
            String(localized: "Remove unused models?"),
            isPresented: $confirmingUnusedCleanup
        ) {
            Button(String(localized: "Remove Models"), role: .destructive) {
                models.deleteUnusedModels(keeping: state.activeLocalModelIDs)
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            let unusedLabel = ModelStore.formatByteCount(models.unusedDownloadedBytes(keeping: state.activeLocalModelIDs))
            Text(String(localized: "Frees \(unusedLabel) on this Mac by removing models not used by your active mode. You can download them again anytime."))
        }
    }

    private var localModeSection: some View {
        let hardware = MacHardware.current
        let recommendedPreset = LocalRecognitionPreset.recommended(for: hardware)
        let activePreset = state.activeLocalPreset(hardware: hardware, isDownloaded: { models.isDownloaded($0) })
        let unusedBytes = models.unusedDownloadedBytes(keeping: state.activeLocalModelIDs)

        return Section {
            SettingCaption(LocalRecognitionPreset.hardwareSummary(for: hardware))
            if isOnboarding, let available = models.availableBytes {
                SettingCaption(String(localized: "Available disk space: \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))"))
            }

            if let activeDownload = models.standaloneDownloadRow {
                standaloneDownloadBanner(row: activeDownload)
            } else if activePreset == nil,
                      models.presetDownload == nil,
                      let failedRow = models.rows.first(where: { $0.model.id == state.localModelID && !$0.isDownloading && !$0.isDownloaded && $0.error != nil }),
                      let errorText = failedRow.error {
                InlineNotice(
                    tone: .failure,
                    text: errorText,
                    action: (String(localized: "Retry"), { models.download(failedRow.model) })
                )
            }

            ForEach(LocalRecognitionPreset.allCases) { preset in
                let spec = preset.resolve(hardware: hardware, isDownloaded: { models.isDownloaded($0) })
                presetRowView(
                    preset: preset,
                    spec: spec,
                    isActive: activePreset == preset,
                    isRecommended: preset == recommendedPreset,
                    prominentDownload: preset == recommendedPreset && activePreset == nil,
                    hardware: hardware
                )
            }

            if !isOnboarding && state.textCleanupMode != .off {
                Picker(String(localized: "Text cleanup style"), selection: $state.textCleanupMode) {
                    Text(TextCleanupMode.fixErrors.title).tag(TextCleanupMode.fixErrors)
                    Text(TextCleanupMode.polish.title).tag(TextCleanupMode.polish)
                }
                SettingCaption(state.textCleanupMode.caption)
            }
        } header: {
            Text(String(localized: "Recognition mode"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if activePreset == nil && !isOnboarding {
                    #if FRAZIA_DEV_BENCHMARK
                    if AppIdentity.isDevelopment() {
                        SettingCaption(String(localized: "Custom combination selected below. Choose a mode above to switch back anytime."))
                    } else {
                        let name = models.model(for: state.localModelID)?.displayName ?? state.localModelID
                        SettingCaption(String(localized: "Previous model (\(name)) is active. Choose a mode above anytime."))
                    }
                    #else
                    let name = models.model(for: state.localModelID)?.displayName ?? state.localModelID
                    SettingCaption(String(localized: "Previous model (\(name)) is active. Choose a mode above anytime."))
                    #endif
                }
                SettingCaption(String(localized: "Models stay in memory for 5 minutes after dictation and unload automatically when macOS needs RAM."))
                if !isOnboarding {
                    HStack {
                        SettingCaption(String(localized: "Storage used: \(ModelStore.formatByteCount(models.totalDownloadedBytes))"))
                        Spacer()
                        if unusedBytes > 0 {
                            Button(String(localized: "Remove Unused (\(ModelStore.formatByteCount(unusedBytes)))"), role: .destructive) {
                                confirmingUnusedCleanup = true
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(models.isDownloading || state.phase != .idle)
                            Text("·").font(.caption).foregroundStyle(.secondary)
                        }
                        Button(String(localized: "Show in Finder")) { models.revealDirectoryInFinder() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func presetRowView(
        preset: LocalRecognitionPreset,
        spec: LocalRecognitionPreset.ResolvedSpec,
        isActive: Bool,
        isRecommended: Bool,
        prominentDownload: Bool,
        hardware: MacHardware
    ) -> some View {
        let batch = models.presetDownload?.preset == preset ? models.presetDownload : nil
        let remainingBytes = models.remainingDownloadBytes(for: spec.requiredModelIDs)
        let totalBytes = models.totalBytes(for: spec.requiredModelIDs)
        let remainingLabel = ModelStore.formatByteCount(remainingBytes)
        let totalLabel = ModelStore.formatByteCount(totalBytes)
        let ramLabel = String(format: "%.1f", spec.estimatedRAMGB)
        let modelChain = spec.requiredModelIDs
            .map { models.model(for: $0)?.displayName ?? $0 }
            .joined(separator: " + ")
        let rowError = models.presetDownloadErrors[preset]
        let isDownloadBlocked = models.isDownloading || state.phase != .idle
        let isActiveAndReady = isActive && spec.missingModelIDs.isEmpty

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    guard spec.isSupported else { return }
                    if spec.missingModelIDs.isEmpty {
                        state.applyLocalPreset(preset, hardware: hardware, isDownloaded: { models.isDownloaded($0) })
                    } else if !isDownloadBlocked {
                        startPresetDownload(preset, spec: spec, hardware: hardware)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: presetIconName(isActive: isActiveAndReady, isSupported: spec.isSupported, isDownloading: batch != nil))
                            .foregroundStyle(isActiveAndReady ? Tone.accent.color : .secondary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(preset.title)
                                    .fontWeight(.medium)
                                    .foregroundStyle(spec.isSupported ? .primary : .secondary)
                                StatusBadge(preset.qualityLabel, tone: .neutral)
                                if isRecommended {
                                    StatusBadge(String(localized: "Recommended for your Mac"), tone: .accent)
                                }
                                if preset.minimumMemoryGB >= 16 {
                                    StatusBadge(
                                        String(localized: "\(String(preset.minimumMemoryGB)) GB+ RAM"),
                                        tone: spec.isSupported ? .neutral : .attention
                                    )
                                }
                            }
                            if let unsupportedReason = spec.unsupportedReason {
                                SettingCaption(unsupportedReason)
                            } else {
                                SettingCaption(preset.whenToUse)
                                SettingCaption(String(localized: "\(modelChain) · ~\(ramLabel) GB RAM · \(totalLabel) on disk"))
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!spec.isSupported || batch != nil || (!spec.missingModelIDs.isEmpty && isDownloadBlocked))

                Spacer(minLength: 8)

                if !spec.isSupported {
                    Text(spec.requiresAppleSilicon && !hardware.isAppleSilicon
                         ? String(localized: "Apple Silicon")
                         : String(localized: "\(String(spec.minimumMemoryGB)) GB+ RAM"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                } else if let batch {
                    HStack(spacing: 6) {
                        ProgressView(value: batch.overallProgress)
                            .frame(width: 84)
                        Text("\(Int((batch.overallProgress * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button(String(localized: "Cancel")) { models.cancelPresetDownload() }
                            .controlSize(.small)
                    }
                } else if isActiveAndReady {
                    StatusBadge(String(localized: "In use"), tone: .success)
                } else if spec.missingModelIDs.isEmpty {
                    Button(String(localized: "Select")) {
                        state.applyLocalPreset(preset, hardware: hardware, isDownloaded: { models.isDownloaded($0) })
                    }
                    .controlSize(.small)
                } else if prominentDownload {
                    Button(String(localized: "Download \(remainingLabel)")) {
                        startPresetDownload(preset, spec: spec, hardware: hardware)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isDownloadBlocked)
                    .help(isDownloadBlocked ? downloadDisabledHelp : "")
                } else {
                    Button(String(localized: "Download \(remainingLabel)")) {
                        startPresetDownload(preset, spec: spec, hardware: hardware)
                    }
                    .controlSize(.small)
                    .disabled(isDownloadBlocked)
                    .help(isDownloadBlocked ? downloadDisabledHelp : "")
                }
            }

            if let batch {
                SettingCaption(
                    String(localized: "Downloading \(String(batch.stepNumber)) of \(String(batch.totalSteps)): \(batch.currentModelName)…")
                )
                .padding(.leading, 24)
            }

            if let rowError {
                InlineNotice(
                    tone: .failure,
                    text: rowError,
                    action: (String(localized: "Retry"), { startPresetDownload(preset, spec: spec, hardware: hardware) })
                )
            }
        }
        .opacity(spec.isSupported ? 1.0 : 0.65)
    }

    @ViewBuilder
    private func standaloneDownloadBanner(row: ModelStore.Row) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(Tone.accent.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Downloading model \(row.model.displayName)"))
                    .font(.callout.weight(.medium))
                SettingCaption(String(localized: "Cancel to choose a different mode right away."))
            }
            Spacer(minLength: 8)
            ProgressView(value: row.progress)
                .frame(width: 84)
            Text("\(Int((row.progress * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button(String(localized: "Cancel")) {
                models.cancelDownload(row.model)
            }
            .controlSize(.small)
        }
    }

    private var downloadDisabledHelp: String {
        if state.phase != .idle {
            return String(localized: "Finish dictation before downloading models.")
        }
        return String(localized: "Another model download is already in progress. Cancel it to start a different one.")
    }

    private func presetIconName(isActive: Bool, isSupported: Bool, isDownloading: Bool) -> String {
        if !isSupported { return "lock.circle" }
        if isDownloading { return "arrow.down.circle" }
        return isActive ? "checkmark.circle.fill" : "circle"
    }

    private func startPresetDownload(
        _ preset: LocalRecognitionPreset,
        spec: LocalRecognitionPreset.ResolvedSpec,
        hardware: MacHardware
    ) {
        models.downloadPreset(preset, modelIDs: spec.missingModelIDs) {
            state.applyLocalPreset(preset, hardware: hardware, isDownloaded: { models.isDownloaded($0) })
        }
    }

    #if FRAZIA_DEV_BENCHMARK
    private var developerToolsSection: some View {
        Section(String(localized: "Developer tools")) {
            HStack {
                Toggle(String(localized: "Manual model controls"), isOn: $showManualModelControls)
                Spacer()
                Button(String(localized: "Compare models…")) { showingComparisonSheet = true }
                    .controlSize(.small)
            }
        }
    }

    private var localSection: some View {
        let recommendation = ModelRecommendation.current(language: state.languageCode)
        let recommendedID = recommendation.modelID
        let visibleEngine: LocalASREngineKind = isOnboarding ? .whisper : selectedLocalEngine
        let displayedRows = models.speechRows(for: visibleEngine, language: state.languageCode)
        return Section {
            if isOnboarding {
                if let available = models.availableBytes {
                    SettingCaption(String(localized: "Available disk space: \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))"))
                }
                SettingCaption(String(localized: "Choose a model. You can try dictation while a download is in progress."))
            } else {
                Picker(String(localized: "Local runtime"), selection: $selectedLocalEngine) {
                    ForEach(LocalASREngineKind.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
                .pickerStyle(.segmented)
                SettingCaption(visibleEngine.caption)
            }

            ForEach(displayedRows) { row in
                modelRowView(
                    row: row,
                    isSelected: state.localModelID == row.model.id && row.isDownloaded,
                    isRecommended: visibleEngine == .whisper && row.model.id == recommendedID,
                    recommendationReason: recommendation.reason,
                    onSelect: { state.localModelID = row.model.id },
                    onDownload: { selectAndDownload(row.model) }
                )
            }

            if !isOnboarding {
                Toggle(String(localized: "Trim silence before recognition"), isOn: $state.vadTrimSilenceEnabled)
                SettingCaption(String(localized: "Removes leading and trailing pauses with voice detection to reduce errors and speed up local models."))
            }
        } header: {
            Text(String(localized: "Model on this Mac"))
        } footer: {
            HStack {
                SettingCaption(String(localized: "Downloaded \(models.totalDownloadedMB) MB"))
                Spacer()
                #if FRAZIA_DEV_BENCHMARK
                if !isOnboarding && AppIdentity.isDevelopment() {
                    Button(String(localized: "Compare models…")) { showingComparisonSheet = true }
                        .buttonStyle(.link)
                        .font(.caption)
                    Text("·").font(.caption).foregroundStyle(.secondary)
                }
                #endif
                Button(String(localized: "Show in Finder")) { models.revealDirectoryInFinder() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    private var cleanupSection: some View {
        let secondaryCandidates = models.downloadedSpeechModels.filter { $0.id != state.localModelID }
        return Section {
            Picker(String(localized: "Cleanup mode"), selection: $state.textCleanupMode) {
                ForEach(TextCleanupMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            SettingCaption(state.textCleanupMode.caption)

            if state.textCleanupMode != .off {
                ForEach(models.cleanupRows) { row in
                    modelRowView(
                        row: row,
                        isSelected: state.cleanupModelID == row.model.id && row.isDownloaded,
                        isRecommended: false,
                        recommendationReason: "",
                        onSelect: { state.cleanupModelID = row.model.id },
                        onDownload: { selectAndDownloadCleanup(row.model) }
                    )
                }

                if !models.isDownloaded(state.cleanupModelID) {
                    InlineNotice(
                        tone: .attention,
                        text: String(localized: "Download a cleanup model above to enable on-device text cleanup.")
                    )
                }

                if state.provider == .local {
                    Toggle(String(localized: "Cross-check with a second model"), isOn: $state.crossCheckEnabled)
                    SettingCaption(String(localized: "Runs a second speech model on the same audio and resolves differences with the cleanup model."))
                    if state.crossCheckEnabled {
                        if secondaryCandidates.isEmpty {
                            SettingCaption(String(localized: "Download at least two speech models to use cross-checking."))
                        } else {
                            Picker(String(localized: "Second speech model"), selection: $state.secondaryLocalModelID) {
                                Text(String(localized: "None")).tag("")
                                ForEach(secondaryCandidates) { model in
                                    Text(model.displayName).tag(model.id)
                                }
                            }
                        }
                    }
                }
            }
        } header: {
            Text(String(localized: "Text cleanup"))
        } footer: {
            SettingCaption(String(localized: "Refines recognized text on this Mac using Qwen 3.5 or Gemma 4."))
        }
    }

    @ViewBuilder
    private func modelRowView(
        row: ModelStore.Row,
        isSelected: Bool,
        isRecommended: Bool,
        recommendationReason: String,
        onSelect: @escaping () -> Void,
        onDownload: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button {
                    if row.isDownloaded {
                        onSelect()
                    } else if !models.isDownloading {
                        onDownload()
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : (row.isDownloading ? "arrow.down.circle" : "circle"))
                            .foregroundStyle(isSelected ? Tone.accent.color : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(row.model.displayName)
                                    .fontWeight(.medium)
                                    .foregroundStyle(.primary)
                                if isRecommended {
                                    StatusBadge(String(localized: "Recommended for your Mac"), tone: .accent)
                                }
                            }
                            SettingCaption(String(localized: "\(row.model.summary) · \(row.model.sizeMB) MB"))
                            if isRecommended {
                                SettingCaption(recommendationReason)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                if row.isDownloading {
                    ProgressView(value: row.progress)
                        .frame(width: 90)
                    Text("\(Int((row.progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(String(localized: "Cancel")) { models.cancelDownload(row.model) }
                        .controlSize(.small)
                } else if isSelected {
                    StatusBadge(String(localized: "In use"), tone: .success)
                } else if row.isDownloaded {
                    Button(String(localized: "Select")) { onSelect() }
                        .controlSize(.small)
                } else {
                    Button(String(localized: "Download")) { onDownload() }
                        .controlSize(.small)
                        .disabled(models.isDownloading)
                }

                if !isOnboarding && row.isDownloaded && !row.isDownloading {
                    Button(role: .destructive) {
                        modelPendingDelete = row.model
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .disabled(state.phase != .idle)
                    .help(String(localized: "Delete model \(row.model.displayName)"))
                    .accessibilityLabel(String(localized: "Delete model \(row.model.displayName)"))
                }
            }
            if let error = row.error {
                InlineNotice(
                    tone: .failure,
                    text: error,
                    action: (String(localized: "Retry"), onDownload)
                )
            }
        }
        .contextMenu {
            if row.isDownloaded {
                Button(String(localized: "Show in Finder")) { models.revealInFinder(row.model) }
                Button(String(localized: "Delete"), role: .destructive) { modelPendingDelete = row.model }
                    .disabled(state.phase != .idle)
            }
        }
    }

    private func selectAndDownloadCleanup(_ model: ModelStore.LocalModel) {
        pendingSelection = .cleanup(model.id)
        models.download(model)
    }

    private func selectAndDownload(_ model: ModelStore.LocalModel) {
        if isOnboarding {
            state.localModelID = model.id
            models.download(model)
            return
        }
        pendingSelection = .speech(model.id)
        models.download(model)
    }
    #endif

    private var customWordsSection: some View {
        Section {
            TextEditor(text: $state.customWords)
                .font(.body)
                .frame(minHeight: 54, maxHeight: 96)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                )
            SettingCaption(String(localized: "Names, project titles, and technical terms separated by commas or new lines."))
        } header: {
            Text(String(localized: "Custom words"))
        }
    }

    private var currentPreset: ServerPreset {
        let trimmed = state.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if useCustomURL { return .custom }
        switch trimmed {
        case "https://api.openai.com/v1": return .openAI
        case "https://api.groq.com/openai/v1": return .groq
        default: return .custom
        }
    }

    private var presetBinding: Binding<ServerPreset> {
        Binding(
            get: { currentPreset },
            set: { preset in
                switch preset {
                case .openAI:
                    useCustomURL = false
                    state.openAIBaseURL = "https://api.openai.com/v1"
                    if state.openAIModel == "whisper-large-v3-turbo" {
                        state.openAIModel = "gpt-4o-mini-transcribe"
                    }
                case .groq:
                    useCustomURL = false
                    state.openAIBaseURL = "https://api.groq.com/openai/v1"
                    if state.openAIModel == "whisper-1" || state.openAIModel == "gpt-4o-mini-transcribe" {
                        state.openAIModel = "whisper-large-v3-turbo"
                    }
                case .custom:
                    useCustomURL = true
                }
            }
        )
    }

    private func cloudSection(for provider: STTProvider) -> some View {
        let keyBinding = provider == .deepgram ? $state.deepgramKey : $state.openAIKey
        let modelBinding = provider == .deepgram ? $state.deepgramModel : $state.openAIModel
        let keyError = provider == .deepgram ? state.deepgramKeyError : state.openAIKeyError
        let currentKey = keyBinding.wrappedValue

        return Section(provider.cardTitle) {
            if provider == .openai {
                Picker(String(localized: "Server"), selection: presetBinding) {
                    ForEach(ServerPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                if presetBinding.wrappedValue == .custom {
                    TextField(String(localized: "Server URL"), text: $state.openAIBaseURL)
                }
            }
            HStack {
                SecureField(String(localized: "API key"), text: keyBinding)
                Button(String(localized: "Check")) {
                    Task { await state.checkKey() }
                }
                .disabled(currentKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.keyCheck == .checking)
            }
            keyStatusView(keyError: keyError, provider: provider)
            TextField(String(localized: "Model"), text: modelBinding)
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SettingCaption(privacyCaption(for: provider))
            }
        }
    }

    @ViewBuilder
    private func keyStatusView(keyError: String?, provider: STTProvider) -> some View {
        switch state.keyCheck {
        case .idle:
            if let keyError {
                InlineNotice(tone: .failure, text: keyError)
            }
        case .checking:
            SettingCaption(String(localized: "Checking key…"))
        case .ok(let model, _):
            StatusBadge(String(localized: "Key works · \(model)"), tone: .success)
        case .rejected:
            InlineNotice(
                tone: .failure,
                text: String(localized: "The server rejected the key (401). Check your key or balance."),
                action: (String(localized: "Open Console"), { openConsole(for: provider) })
            )
        case .offline(let host):
            InlineNotice(
                tone: .attention,
                text: String(localized: "Cannot reach \(host). Check your internet connection.")
            )
        }
    }

    private func privacyCaption(for provider: STTProvider) -> String {
        switch provider {
        case .local:
            return String(localized: "Works without internet. Audio never leaves this Mac.")
        case .deepgram:
            return String(localized: "Audio is sent to Deepgram while you speak. Your API key is stored in the macOS Keychain.")
        case .openai:
            let host = URL(string: state.openAIBaseURL)?.host ?? state.openAIBaseURL
            return String(localized: "Audio is sent to \(host) for transcription. Your API key is stored in the macOS Keychain.")
        }
    }

    private func openConsole(for provider: STTProvider) {
        let urlString: String
        switch provider {
        case .deepgram:
            urlString = "https://console.deepgram.com"
        case .openai:
            if state.openAIBaseURL.contains("groq.com") {
                urlString = "https://console.groq.com/keys"
            } else {
                urlString = "https://platform.openai.com/api-keys"
            }
        case .local:
            return
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Microphone

private struct MicrophoneTab: View {
    @ObservedObject var state: AppState
    var body: some View {
        Form {
            MicrophoneSection(state: state, devices: state.audioDevices)
        }
        .formStyle(.grouped)
    }
}

struct MicrophoneSection: View {
    @ObservedObject var state: AppState
    @ObservedObject var devices: AudioDeviceManager

    var body: some View {
        Section(String(localized: "Microphone")) {
            Picker(String(localized: "Microphone"), selection: $devices.selectedUID) {
                Text(AppDelegate.autoMicrophoneTitle(devices)).tag("")
                ForEach(devices.snapshot.orderedForPicker) { input in
                    Text(input.displayName).tag(input.uid)
                }
                if !devices.selectedUID.isEmpty, !devices.snapshot.inputs.contains(where: { $0.uid == devices.selectedUID }) {
                    Text(String(localized: "Unavailable microphone")).tag(devices.selectedUID)
                }
            }
            .disabled(state.phase != .idle)
            SettingCaption(String(localized: "Auto uses the system input and skips virtual devices (BlackHole, Teams)."))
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
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    LevelMeter(level: state.microphoneTestLevel)
                    StatusBadge(state.microphoneVerdict.title, tone: state.microphoneVerdict.tone)
                    if state.microphoneVerdict == .silent {
                        Menu(String(localized: "Change Microphone")) {
                            Button(AppDelegate.autoMicrophoneTitle(devices)) { devices.selectedUID = "" }
                            ForEach(devices.snapshot.orderedForPicker) { input in
                                Button(input.displayName) { devices.selectedUID = input.uid }
                            }
                        }
                        .controlSize(.small)
                    }
                }
                SettingCaption(String(localized: "Speak in your normal voice: the bar should reach the green zone. Audio is not saved."))
            }
        }
        Section {
            Picker(String(localized: "Stop after a pause"), selection: $state.autoStopDelay) {
                ForEach(AutoStopDelay.allCases) { Text($0.title).tag($0) }
            }
            SettingCaption(String(localized: "Only for recordings started with a tap. Ignored while you hold the key."))
            LabeledContent(String(localized: "Maximum dictation length"), value: String(localized: "Up to 10 minutes"))
        } header: {
            Text(String(localized: "Recording"))
        } footer: {
            Text(String(localized: "If the microphone disconnects, changes, or this Mac sleeps, recording stops and captured audio stays in Dictations so you can recognize it again."))
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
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

// MARK: - Shortcuts

private struct ShortcutsTab: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Section(String(localized: "Dictation")) {
                HotkeyRow(
                    title: String(localized: "Start or stop"),
                    subtitle: state.hotkeyMode.summary,
                    action: .toggle,
                    hotkey: $state.toggleHotkey,
                    conflict: state.conflict(for: .toggle),
                    allowClear: false
                )
                Picker(String(localized: "How it works"), selection: $state.hotkeyMode) {
                    ForEach(HotkeyMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                modeCards(for: state.hotkeyMode)
                if state.hotkeyMode == .separateKeys {
                    HotkeyRow(
                        title: String(localized: "Push to talk"),
                        subtitle: String(localized: "Hold to record, release to insert"),
                        action: .pushToTalk,
                        hotkey: $state.pushToTalkHotkey,
                        conflict: state.conflict(for: .pushToTalk),
                        allowClear: true
                    )
                }
            }

            Section(String(localized: "Insertion")) {
                HotkeyRow(
                    title: String(localized: "Paste last dictation"),
                    subtitle: String(localized: "Pastes your latest dictation where the cursor is now"),
                    action: .pasteLast,
                    hotkey: $state.pasteLastHotkey,
                    conflict: state.conflict(for: .pasteLast),
                    allowClear: true
                )
                if state.pasteLastHotkeyNeedsChoice {
                    InlineNotice(
                        tone: .attention,
                        text: String(localized: "⌥⇧V is already used by another Frazia shortcut. Choose a shortcut for Paste last dictation.")
                    )
                }
            }

            Section(String(localized: "Commands")) {
                HotkeyRow(
                    title: String(localized: "Command palette"),
                    subtitle: String(localized: "Search settings and recent dictations from the keyboard"),
                    action: .commandPalette,
                    hotkey: $state.commandPaletteHotkey,
                    conflict: state.conflict(for: .commandPalette),
                    allowClear: true
                )
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Cancel"))
                        SettingCaption(String(localized: "Stops the active dictation"))
                    }
                    Spacer()
                    KeyCap("esc")
                }
                if state.submitWithModifier {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Send"))
                            SettingCaption(String(localized: "Hold while stopping to press Return after insertion"))
                        }
                        Spacer()
                        KeyCap(SubmitKey.symbol(stoppingWith: state.toggleHotkey))
                    }
                }
            } header: {
                Text(String(localized: "While recording"))
            } footer: {
                Text(String(localized: "Shortcuts work system-wide and do not steal focus from the frontmost app."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func modeCards(for mode: HotkeyMode) -> some View {
        let pair: [(title: String, body: String)] = {
            switch mode {
            case .pressAndHold:
                return [
                    (String(localized: "Tap once"), String(localized: "Starts recording. Tap again to stop and insert.")),
                    (String(localized: "Hold down"), String(localized: "Records while held. Release to stop and insert.")),
                ]
            case .toggleOnly:
                return [
                    (String(localized: "First press"), String(localized: "Starts recording hands-free.")),
                    (String(localized: "Second press"), String(localized: "Stops recording and inserts text.")),
                ]
            case .separateKeys:
                return [
                    (String(localized: "Dictation key"), String(localized: "Tap once to start, tap again to stop.")),
                    (String(localized: "Push-to-talk key"), String(localized: "Hold to record, release to insert.")),
                ]
            }
        }()
        HStack(alignment: .top, spacing: 10) {
            ForEach(Array(pair.enumerated()), id: \.offset) { _, card in
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.title)
                        .font(.subheadline.weight(.semibold))
                    SettingCaption(card.body)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
                )
            }
        }
    }
}

struct HotkeyRow: View {
    let title: String
    let subtitle: String
    let action: ShortcutAction
    @Binding var hotkey: Hotkey?
    let conflict: ShortcutConflict?
    let allowClear: Bool

    @State private var listening = false
    @State private var localConflict: ShortcutConflict?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    SettingCaption(subtitle)
                }
                Spacer()
                if listening {
                    KeyCap(String(localized: "Press keys…"), isRecording: true)
                    Button(String(localized: "Cancel")) {
                        listening = false
                        localConflict = nil
                    }
                    .controlSize(.small)
                } else {
                    if let hotkey {
                        KeyCap(hotkey.keyCapDisplay)
                    } else {
                        Text(String(localized: "Not set"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(String(localized: "Change")) {
                        localConflict = nil
                        listening = true
                    }
                    .controlSize(.small)
                    if allowClear, hotkey != nil {
                        Button {
                            hotkey = nil
                            localConflict = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(String(localized: "Disable shortcut")))
                    }
                }
            }
            .background(
                KeyCatcher(isActive: listening) { event in
                    if event.keyCode == 53 { // esc cancels recording a shortcut
                        listening = false
                        localConflict = nil
                        return nil
                    }
                    if let new = Hotkey(event: event) {
                        hotkey = new
                        localConflict = nil
                        listening = false
                    } else {
                        localConflict = ShortcutConflict(action: action, kind: .missingModifier, keyDisplay: "")
                    }
                    return nil
                }
            )
            if let displayedConflict = localConflict ?? conflict {
                InlineNotice(tone: displayedConflict.tone, text: displayedConflict.message)
            }
        }
    }
}

/// Invisible NSViewRepresentable that swallows key events while a shortcut is
/// being recorded.
private struct KeyCatcher: NSViewRepresentable {
    let isActive: Bool
    let onKey: (NSEvent) -> NSEvent?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.detach()
        guard isActive else { return }
        context.coordinator.attach(onKey: onKey)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var monitor: Any?

        func attach(onKey: @escaping (NSEvent) -> NSEvent?) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                onKey(event)
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { detach() }
    }
}
