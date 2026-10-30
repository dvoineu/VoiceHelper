import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) {
                    Image(nsImage: icon).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
                }
                Text("VoiceHelper").font(.title2.weight(.semibold))
                Spacer()
            }.padding(.horizontal, 20).padding(.top, 12)
            TabView(selection: $state.settingsTab) {
            GeneralTab(state: state)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(AppState.SettingsTab.general)
            RecognitionTab(state: state)
                .tabItem { Label("Recognition", systemImage: "waveform") }
                .tag(AppState.SettingsTab.recognition)
            DictationsTab(state: state, library: state.dictations)
                .tabItem { Label("Dictations", systemImage: "text.bubble") }
                .tag(AppState.SettingsTab.dictations)
            ShortcutsTab(state: state)
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(AppState.SettingsTab.shortcuts)
            AboutTab()
                .tabItem { Label("Permissions", systemImage: "checkmark.shield") }
                .tag(AppState.SettingsTab.permissions)
        }
            .frame(width: 620, height: 500)
        }
        .frame(width: 620, height: 558)
    }
}

// MARK: - General

private struct GeneralTab: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $state.languageCode) {
                    ForEach(LanguageChoice.all) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                Picker("Insert text using", selection: $state.insertMethod) {
                    ForEach(TextInjector.Method.allCases) { method in
                        Text(method.label).tag(method)
                    }
                }
                Toggle("Restore clipboard after verified paste", isOn: $state.restoreClipboard)
                Toggle("Verify inserted text", isOn: $state.verifyInsertedText)
                Picker("Dictation window", selection: $state.overlayMode) {
                    ForEach(OverlayMode.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Launch at login", isOn: $state.launchAtLogin)
            } footer: {
                Text("Dictation uses the original app and text field. If they change or cannot be checked safely, copy the result from Dictations.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Verification reads only the newly inserted text range through Accessibility, up to 64 KB. It never reads the whole document. Without verification, delivery is unconfirmed and paste keeps the previous clipboard in memory. Check the destination, then use Restore Previous Clipboard in Dictations before another automatic paste. An unconfirmed paste stays on the clipboard after quitting.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(4)
    }
}

// MARK: - Recognition

private struct RecognitionTab: View {
    @ObservedObject var state: AppState
    @ObservedObject private var models = ModelStore.shared

    var body: some View {
        Form {
            MicrophoneSection(state: state, devices: state.audioDevices)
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
        .padding(4)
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
                                    Text(error).font(.caption).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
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
            if let error = state.openAIKeyError { Text(error).font(.caption).foregroundColor(.red) }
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
            if let error = state.deepgramKeyError { Text(error).font(.caption).foregroundColor(.red) }
            TextField("Model", text: $state.deepgramModel)
        } footer: {
            Text("Streams audio live to Deepgram (nova-3 by default), so the transcript appears word by word while you speak.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

private struct MicrophoneSection: View {
    @ObservedObject var state: AppState
    @ObservedObject var devices: AudioDeviceManager

    var body: some View {
        Section {
            Picker("Microphone", selection: $devices.selectedUID) {
                Text("System Default").tag("")
                ForEach(devices.snapshot.inputs) { input in Text(input.name).tag(input.uid) }
                if !devices.selectedUID.isEmpty, !devices.snapshot.inputs.contains(where: { $0.uid == devices.selectedUID }) {
                    Text("Unavailable microphone").tag(devices.selectedUID)
                }
            }
            .disabled(state.phase != .idle || state.isTestingMicrophone)
            if let input = devices.currentInput {
                LabeledContent("Current input", value: input.name)
            } else {
                Text("The selected microphone is unavailable. Choose an available microphone.")
                    .font(.caption).foregroundColor(.orange)
            }
            if let error = devices.error { Text(error).font(.caption).foregroundColor(.red) }
            HStack {
                Button(state.isTestingMicrophone ? "Stop Test" : "Test Microphone") {
                    if state.isTestingMicrophone { state.stopMicrophoneTest() }
                    else { state.startMicrophoneTest() }
                }
                .disabled(state.phase != .idle || (!state.isTestingMicrophone && devices.currentInput == nil))
                ProgressView(value: Double(state.microphoneTestLevel), total: 1)
                    .accessibilityLabel("Microphone input level")
                    .accessibilityValue(Text("\(Int(state.microphoneTestLevel * 100)) percent"))
                Button("Refresh Microphones") { devices.refresh() }.disabled(state.phase != .idle || state.isTestingMicrophone)
            }
            if !state.microphoneTestMessage.isEmpty {
                Text(state.microphoneTestMessage).font(.caption).foregroundColor(.secondary)
            }
        } header: {
            Text("Microphone")
        } footer: {
            Text("Each dictation is limited to 10 minutes. At the limit, recording stops and available audio stays in Dictations for recovery.\nChanging or disconnecting the input, an audio format change, or sleep also stops dictation. Recording never resumes automatically. The level test lasts five seconds; audio is discarded and never sent for recognition.")
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onDisappear { state.stopMicrophoneTest() }
    }
}

// MARK: - Shortcuts

private struct ShortcutsTab: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Section {
                HotkeyRow(
                    title: "Toggle recording",
                    subtitle: "Press once to start, press again to stop",
                    hotkey: $state.toggleHotkey,
                    allowClear: false
                )
                HotkeyRow(
                    title: "Push to talk",
                    subtitle: "Hold to record, release to transcribe",
                    hotkey: $state.pushToTalkHotkey,
                    allowClear: true
                )
                HotkeyRow(
                    title: "Paste last dictation",
                    subtitle: "Pastes your latest dictation where the cursor is now",
                    hotkey: $state.pasteLastHotkey,
                    allowClear: true
                )
                if state.pasteLastHotkeyNeedsChoice {
                    Text("⌥⇧V is already used by another VoiceHelper shortcut. Choose a shortcut for Paste last dictation.")
                        .font(.caption).foregroundColor(.orange)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cancel dictation")
                        Text("Stops the active dictation")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Text("esc")
                        .font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
                }
            } footer: {
                if let error = state.shortcutError {
                    Text(error).foregroundColor(.red)
                }
                Text("Shortcuts work system-wide and do not steal focus from the frontmost app.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(4)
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

// MARK: - Permissions

private struct AboutTab: View {
    @State private var micGranted = Permissions.microphoneAuthorized
    @State private var axGranted = Permissions.accessibilityTrusted

    var body: some View {
        Form {
            Section {
                permissionRow(
                    title: "Microphone",
                    subtitle: "Required to record your speech",
                    granted: micGranted
                ) {
                    Task {
                        _ = await Permissions.requestMicrophone()
                        micGranted = Permissions.microphoneAuthorized
                        if !micGranted { Permissions.openSystemSettings(.microphone) }
                    }
                }

                permissionRow(
                    title: "Accessibility",
                    subtitle: "Required to type the transcript into the frontmost app",
                    granted: axGranted
                ) {
                    Permissions.promptForAccessibility()
                    Permissions.openSystemSettings(.accessibility)
                }
            } footer: {
                Text("After granting Accessibility, restart VoiceHelper so macOS picks up the new permission.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section {
                HStack {
                    Text("VoiceHelper version")
                    Spacer()
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                        .foregroundColor(.secondary)
                }
                Button("Check permissions again") {
                    micGranted = Permissions.microphoneAuthorized
                    axGranted = Permissions.accessibilityTrusted
                }
            }
        }
        .formStyle(.grouped)
        .padding(4)
        .onAppear {
            micGranted = Permissions.microphoneAuthorized
            axGranted = Permissions.accessibilityTrusted
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundColor(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if !granted {
                Button("Grant…", action: action)
            }
        }
    }
}
