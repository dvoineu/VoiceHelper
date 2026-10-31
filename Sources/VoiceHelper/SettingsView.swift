import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// System Settings–style window: sidebar sections, a permissions banner on
/// top of every section, one-line explanations under each setting.
struct SettingsView: View {
    @ObservedObject var state: AppState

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
                        PermissionBanner(state: state)
                    }
                }
                .navigationTitle(state.settingsTab.title)
        }
        .frame(minWidth: 720, minHeight: 540)
    }

    @ViewBuilder private var detail: some View {
        switch state.settingsTab {
        case .general: GeneralTab(state: state)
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
        case .history: return String(localized: "History")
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

/// Shown above non-General sections while Microphone or Accessibility is missing.
/// Polls once a second while visible, so granting access needs no restart.
private struct PermissionBanner: View {
    @ObservedObject var state: AppState
    @State private var micGranted = Permissions.microphoneAuthorized
    @State private var axGranted = Permissions.accessibilityTrusted
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if !micGranted || !axGranted {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.attention.color)
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(buttonTitle) { allow() }
                }
                .padding(10)
                .background(Tone.attention.fill)
            }
        }
        .onReceive(timer) { _ in refresh() }
        .onAppear(perform: refresh)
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

    private func refresh() {
        micGranted = Permissions.microphoneAuthorized
        axGranted = Permissions.accessibilityTrusted
    }

    private func allow() {
        if !micGranted && !axGranted {
            state.settingsTab = .general
        } else if !micGranted {
            Task {
                _ = await Permissions.requestMicrophone()
                refresh()
                if !Permissions.microphoneAuthorized { Permissions.openSystemSettings(.microphone) }
            }
        } else {
            Permissions.promptForAccessibility()
            Permissions.openSystemSettings(.accessibility)
        }
    }
}

// MARK: - General

private struct GeneralTab: View {
    @ObservedObject var state: AppState
    @State private var interfaceLanguage = InterfaceLanguage.current()
    @State private var initialLanguage = InterfaceLanguage.current()
    @State private var loginStatus = SMAppService.mainApp.status

    var body: some View {
        Form {
            PermissionStatusSection()
            Section(String(localized: "Startup")) {
                Toggle(String(localized: "Open at login"), isOn: $state.launchAtLogin)
                    .onChange(of: state.launchAtLogin) { _ in loginStatus = SMAppService.mainApp.status }
                loginStatusView
                Toggle(String(localized: "Play sound when recording starts and stops"), isOn: $state.playSounds)
                Picker(String(localized: "Interface language"), selection: $interfaceLanguage) {
                    ForEach(InterfaceLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .onChange(of: interfaceLanguage) { next in
                    InterfaceLanguage.apply(next)
                }
                if interfaceLanguage != initialLanguage {
                    HStack {
                        SettingCaption(String(localized: "Takes effect after restarting VoiceHelper"))
                        Spacer()
                        Button(String(localized: "Restart")) { restartApp() }
                            .controlSize(.small)
                    }
                }
            }
            Section(String(localized: "About")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("VoiceHelper \(versionString)")
                        if FeatureFlags.updates {
                            SettingCaption(String(localized: "Automatic update checks enabled"))
                        }
                    }
                    Spacer()
                    if FeatureFlags.updates {
                        Button(String(localized: "Check for Updates")) {}
                    }
                }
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
                if let url = URL(string: "https://github.com/dvoineu/VoiceHelper#readme") {
                    Link(String(localized: "Help and tips"), destination: url)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loginStatus = SMAppService.mainApp.status
        }
    }

    @ViewBuilder private var loginStatusView: some View {
        switch loginStatus {
        case .enabled:
            SettingCaption(String(localized: "Enabled in System Settings › Login Items"))
        case .requiresApproval:
            InlineNotice(
                tone: .attention,
                text: String(localized: "Allow VoiceHelper in Login Items"),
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

    private func restartApp() {
        let url = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

private struct PermissionStatusSection: View {
    @State private var micGranted = Permissions.microphoneAuthorized
    @State private var axGranted = Permissions.accessibilityTrusted
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Section(String(localized: "Access")) {
            row(title: String(localized: "Microphone"), subtitle: String(localized: "To record your speech"), granted: micGranted) {
                Task {
                    _ = await Permissions.requestMicrophone()
                    micGranted = Permissions.microphoneAuthorized
                    if !micGranted { Permissions.openSystemSettings(.microphone) }
                }
            }
            row(title: String(localized: "Accessibility"), subtitle: String(localized: "To insert text where the cursor is"), granted: axGranted) {
                Permissions.promptForAccessibility()
                Permissions.openSystemSettings(.accessibility)
            }
        }
        .onReceive(timer) { _ in
            micGranted = Permissions.microphoneAuthorized
            axGranted = Permissions.accessibilityTrusted
        }
        .onAppear {
            micGranted = Permissions.microphoneAuthorized
            axGranted = Permissions.accessibilityTrusted
        }
    }

    private func row(title: String, subtitle: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                SettingCaption(subtitle)
            }
            Spacer()
            if granted {
                StatusBadge(String(localized: "Allowed"), tone: .success)
            } else {
                Button(String(localized: "Allow…"), action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
        .listRowBackground(granted ? nil : Tone.attention.fill)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title), \(granted ? String(localized: "Allowed") : String(localized: "Not allowed"))"))
    }
}

// MARK: - Insertion

private struct InsertionTab: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Section {
                Picker("Insert text", selection: $state.insertMethod) {
                    ForEach(TextInjector.Method.allCases) { method in
                        Text(method.label).tag(method)
                    }
                }
                SettingCaption(String(localized: "Pasting is fastest and works in most apps."))
                Picker("Reliability", selection: $state.insertionReliability) {
                    ForEach(InsertionReliability.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                SettingCaption(state.insertionReliability.summary)
                Toggle("\(SubmitKey.symbol(stoppingWith: state.toggleHotkey)) when stopping sends the message", isOn: $state.submitWithModifier)
                SettingCaption(String(localized: "Hold it while you stop dictation to press Return after the text is inserted."))
                Toggle("Voice commands", isOn: $state.voiceCommandsEnabled)
                ForEach(VoiceCommands.all) { command in
                    SettingCaption(command.phrases.map { "«\($0)»" }.joined(separator: ", ") + " — " + command.title)
                }
                Toggle("Restore my clipboard", isOn: $state.restoreClipboard)
                SettingCaption(String(localized: "Your previous clipboard comes back after pasting."))
            }
            Section {
                Picker("Dictation window", selection: $state.overlayMode) {
                    ForEach(OverlayMode.allCases) { Text($0.label).tag($0) }
                }
                SettingCaption(String(localized: "Where the recording overlay appears."))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Recognition

private struct RecognitionTab: View {
    @ObservedObject var state: AppState
    @ObservedObject private var models = ModelStore.shared

    var body: some View {
        Form {
            Section {
                Picker("Speech to text", selection: $state.provider) {
                    ForEach(STTProvider.allCases) { provider in
                        Text(provider.label).tag(provider)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Language", selection: $state.languageCode) {
                    ForEach(LanguageChoice.all) { language in
                        Text(language.name).tag(language.code)
                    }
                }
            }

            switch state.provider {
            case .local:
                localSection
            case .openai:
                openAISection
            case .deepgram:
                deepgramSection
            }
        }
        .formStyle(.grouped)
    }

    private var localSection: some View {
        Section {
            ForEach(models.rows) { row in
                HStack(spacing: 12) {
                    Button {
                        if row.isDownloaded {
                            state.localModelID = row.model.id
                        }
                    } label: {
                        HStack {
                            Image(systemName: state.localModelID == row.model.id
                                  ? (row.isDownloaded ? "checkmark.circle.fill" : "circle.dashed")
                                  : "circle")
                                .foregroundColor(state.localModelID == row.model.id ? .accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.model.displayName).foregroundColor(.primary)
                                HStack(spacing: 6) {
                                    meter(label: "Speed", value: row.model.speed)
                                    meter(label: "Accuracy", value: row.model.accuracy)
                                    Text("\(row.model.sizeMB) MB")
                                        .foregroundColor(.secondary)
                                }
                                .font(.caption2)
                                if let error = row.error {
                                    Text(error).font(.caption).foregroundStyle(Tone.failure.color).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if row.isDownloading {
                        ProgressView(value: row.progress)
                            .frame(width: 110)
                        Button("Cancel") { models.cancelDownload(row.model) }
                    } else if row.isDownloaded {
                        Button("Delete") { models.delete(row.model) }
                        Button {
                            models.revealInFinder(row.model)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                    } else {
                        Button("Download") { models.download(row.model) }
                            .disabled(models.isDownloading)
                    }
                }
            }
        } footer: {
            Text("Models run fully offline via whisper.cpp (Metal on Apple Silicon). Russian works best with Small or larger. Files live in ~/Library/Application Support/VoiceHelper/Models.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func meter(label: String, value: Int) -> some View {
        HStack(spacing: 2) {
            Text(label).foregroundColor(.secondary)
            ForEach(1...5, id: \.self) { i in
                Circle()
                    .fill(i <= value ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: 4, height: 4)
            }
        }
    }

    private var openAISection: some View {
        Section {
            TextField("Base URL", text: $state.openAIBaseURL)
            SecureField("API key", text: $state.openAIKey)
            if let error = state.openAIKeyError { Text(error).font(.caption).foregroundStyle(Tone.failure.color) }
            TextField("Model", text: $state.openAIModel)
        } footer: {
            Text("Any OpenAI-compatible endpoint (OpenAI, Groq, OpenRouter, local server): POST {base}/audio/transcriptions. Keys are stored in the macOS Keychain.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var deepgramSection: some View {
        Section {
            SecureField("API key", text: $state.deepgramKey)
            if let error = state.deepgramKeyError { Text(error).font(.caption).foregroundStyle(Tone.failure.color) }
            TextField("Model", text: $state.deepgramModel)
        } footer: {
            Text("Streams audio live to Deepgram (nova-3 by default), so the transcript appears word by word while you speak.")
                .font(.caption)
                .foregroundColor(.secondary)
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

private struct MicrophoneSection: View {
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
            Text(String(localized: "If the microphone disconnects, changes, or this Mac sleeps, recording stops and captured audio stays in History so you can recognize it again."))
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
            Section {
                HotkeyRow(
                    title: "Dictation",
                    subtitle: state.hotkeyMode.summary,
                    hotkey: $state.toggleHotkey,
                    allowClear: false
                )
                Picker("Dictation key", selection: $state.hotkeyMode) {
                    ForEach(HotkeyMode.allCases) { Text($0.title).tag($0) }
                }
                if state.hotkeyMode == .separateKeys {
                    HotkeyRow(
                        title: "Push to talk",
                        subtitle: "Hold to record, release to insert",
                        hotkey: $state.pushToTalkHotkey,
                        allowClear: true
                    )
                }
                HotkeyRow(
                    title: "Paste last dictation",
                    subtitle: "Pastes your latest dictation where the cursor is now",
                    hotkey: $state.pasteLastHotkey,
                    allowClear: true
                )
                if state.pasteLastHotkeyNeedsChoice {
                    Text("⌥⇧V is already used by another VoiceHelper shortcut. Choose a shortcut for Paste last dictation.")
                        .font(.caption).foregroundStyle(Tone.attention.color)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cancel dictation")
                        Text("Stops the active dictation")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    KeyCap("esc")
                }
            } footer: {
                if let error = state.shortcutError {
                    Text(error).foregroundStyle(Tone.failure.color)
                }
                Text("Shortcuts work system-wide and do not steal focus from the frontmost app.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct HotkeyRow: View {
    let title: String
    let subtitle: String
    @Binding var hotkey: Hotkey?
    let allowClear: Bool

    @State private var listening = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if allowClear, hotkey != nil {
                Button {
                    hotkey = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            Button {
                listening = true
            } label: {
                Text(listening ? "Press shortcut…" : (hotkey?.display ?? "Record shortcut"))
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 110)
            }
            .background(
                KeyCatcher(isActive: listening) { event in
                    if event.keyCode == 53 { // esc cancels recording a shortcut
                        listening = false
                        return nil
                    }
                    if let new = Hotkey(event: event) {
                        hotkey = new
                        listening = false
                    }
                    return nil
                }
            )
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
