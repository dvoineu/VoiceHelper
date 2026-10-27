import AppKit
import SwiftUI
import Combine

@main
@MainActor
enum VoiceHelperMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.mainMenu = delegate.makeMainMenu()
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let state: AppState
    init(state: AppState? = nil) {
        self.state = state ?? AppState.shared
        super.init()
    }
    private var statusItem: NSStatusItem?
    private var statusObservation: AnyCancellable?

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "VoiceHelper"
        item.behavior = []
        item.isVisible = true
        let menu = NSMenu(title: "VoiceHelper")
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusItem()
        statusObservation = state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateStatusItem() }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let symbol = state.phase == .recording ? "waveform.circle.fill" : "waveform"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "VoiceHelper")
        button.image?.isTemplate = true
        button.imagePosition = .imageLeading
        button.title = " VoiceHelper"
        button.toolTip = "VoiceHelper — Speech Dictation"
        button.setAccessibilityLabel("VoiceHelper")
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.autoenablesItems = false
        menu.removeAllItems()
        menu.addItem(withTitle: "VoiceHelper", action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        let title: String
        switch state.phase {
        case .idle: title = "Start Dictation"
        case .recording: title = "Stop Dictation"
        case .transcribing: title = "Transcribing…"
        }
        let toggle = menu.addItem(withTitle: title, action: #selector(toggleDictation), keyEquivalent: "")
        toggle.target = self
        toggle.isEnabled = state.phase != .transcribing
        if !state.hudMessage.isEmpty { menu.addItem(withTitle: state.hudMessage, action: nil, keyEquivalent: "").isEnabled = false }
        if let error = state.shortcutError { menu.addItem(withTitle: error, action: nil, keyEquivalent: "").isEnabled = false }
        menu.addItem(.separator())
        let providers = NSMenu(title: "Speech Recognition")
        for provider in STTProvider.allCases {
            let item = providers.addItem(withTitle: provider.shortLabel, action: #selector(selectProvider(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = provider.rawValue
            item.state = provider == state.provider ? .on : .off
        }
        let providerItem = menu.addItem(withTitle: "Speech Recognition", action: nil, keyEquivalent: "")
        providerItem.submenu = providers
        let languages = NSMenu(title: "Language")
        for language in LanguageChoice.all {
            let item = languages.addItem(withTitle: language.name, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.code
            item.state = language.code == state.languageCode ? .on : .off
        }
        menu.addItem(withTitle: "Language", action: nil, keyEquivalent: "").submenu = languages
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit VoiceHelper", action: #selector(quit), keyEquivalent: "q").target = self
    }

    func makeMainMenu() -> NSMenu {
        let root = NSMenu()
        let application = NSMenu(title: "VoiceHelper")
        application.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        application.addItem(withTitle: "Quit VoiceHelper", action: #selector(quit), keyEquivalent: "q").target = self
        root.addItem(withTitle: "VoiceHelper", action: nil, keyEquivalent: "").submenu = application
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        root.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        return root
    }

    @objc private func toggleDictation() { state.handleTogglePressed() }
    @objc private func selectProvider(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let provider = STTProvider(rawValue: raw) { state.provider = provider }
    }
    @objc private func selectLanguage(_ item: NSMenuItem) {
        if let code = item.representedObject as? String { state.languageCode = code }
    }
    @objc private func openSettings() { showSettingsWindow() }
    @objc private func quit() { NSApp.terminate(nil) }

    private var settingsWindow: NSWindow?
    private var terminating = false
    private var diagnosticExitCode: Int32?

    func showSettingsWindow() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(state: state))
            let window = NSWindow(contentViewController: host)
            window.title = "VoiceHelper Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.isVisible = true
        showSettingsWindow()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateNow }
        terminating = true
        log("application: preparing to quit")
        state.shutdown()
        // Wait on the inference queue before AppKit/C++ teardown. This also
        // avoids deferred termination callbacks being lost during run-loop exit.
        WhisperEngine.shared.shutdownAndWait()
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        TextInjector.restorePendingClipboard()
        state.shutdown()
        WhisperEngine.shared.shutdownAndWait()
        if let diagnosticExitCode { exit(diagnosticExitCode) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let diagnostic = CommandLine.arguments.contains("--transcribe-test") || CommandLine.arguments.contains("--insert-test") || CommandLine.arguments.contains("--record-test")
        if !diagnostic { installStatusItem() }
        // Hardware smoke test: capture briefly into memory and discard the audio.
        if CommandLine.arguments.contains("--record-test") {
            Task { @MainActor in
                let recorder = AudioRecorder()
                do {
                    guard Permissions.microphoneAuthorized else {
                        log("record-test ERROR: microphone permission is not granted")
                        diagnosticExitCode = 1
                        NSApp.terminate(nil)
                        return
                    }
                    try recorder.start()
                    try await Task.sleep(nanoseconds: 350_000_000)
                    let recording = recorder.stop()
                    diagnosticExitCode = recording.samples.isEmpty ? 1 : 0
                    log("record-test RESULT: \(recording.samples.count) samples; audio discarded")
                } catch {
                    recorder.cancel()
                    diagnosticExitCode = 1
                    log("record-test ERROR: \(error.localizedDescription)")
                }
                NSApp.terminate(nil)
            }
            return
        }
        // `--transcribe-test audio.wav [local|openai|deepgram]` runs the real
        // transcription pipeline on a WAV file and logs the result, then exits.
        if let idx = CommandLine.arguments.firstIndex(of: "--transcribe-test"),
           CommandLine.arguments.count > idx + 1 {
            let path = CommandLine.arguments[idx + 1]
            let forced = CommandLine.arguments.count > idx + 2 ? STTProvider(rawValue: CommandLine.arguments[idx + 2]) : nil
            let modelIndex = CommandLine.arguments.firstIndex(of: "--model")
            let model = modelIndex.flatMap { CommandLine.arguments.count > $0 + 1 ? CommandLine.arguments[$0 + 1] : nil }
            Task { @MainActor in
                guard let recording = AudioEncoding.readWAV(URL(fileURLWithPath: path)) else {
                    log("transcribe-test: cannot read WAV at \(path)")
                    diagnosticExitCode = 1
                    NSApp.terminate(nil)
                    return
                }
                log("transcribe-test: \(recording.samples.count) samples (\(String(format: "%.1f", recording.duration))s), provider: \(state.provider.rawValue)")
                do {
                    let text = try await state.transcribe(recording, provider: forced, modelID: model)
                    diagnosticExitCode = 0
                    log("transcribe-test RESULT: \(text)")
                } catch {
                    diagnosticExitCode = 1
                    log("transcribe-test ERROR: \(error.localizedDescription)")
                }
                NSApp.terminate(nil)
            }
            return
        }
        // `--insert-test "text"` types text at the current caret and exits —
        // a quick way to verify Accessibility permission and text insertion.
        if let idx = CommandLine.arguments.firstIndex(of: "--insert-test"),
           CommandLine.arguments.count > idx + 1 {
            let text = CommandLine.arguments[idx + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                do {
                    try TextInjector.insert(text, method: self.state.insertMethod, restoreClipboard: self.state.restoreClipboard)
                    log("insert-test done")
                    self.diagnosticExitCode = 0
                } catch {
                    log("insert-test ERROR: \(error.localizedDescription)")
                    self.diagnosticExitCode = 1
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { NSApp.terminate(nil) }
            }
            return
        }
        // `--settings` opens the settings window at launch (also handy for QA).
        let firstLaunch = !UserDefaults.standard.bool(forKey: "hasShownSettings")
        guard firstLaunch || CommandLine.arguments.contains("--settings") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            self.showSettingsWindow()
            UserDefaults.standard.set(true, forKey: "hasShownSettings")
        }
    }
}
