import AppKit
import SwiftUI
import Combine
import Darwin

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
        case .inserting: title = String(localized: "Inserting text…")
        }
        let toggle = menu.addItem(withTitle: title, action: #selector(toggleDictation), keyEquivalent: "")
        toggle.target = self
        toggle.isEnabled = state.phase == .idle || state.phase == .recording
        if state.phase != .idle {
            menu.addItem(withTitle: String(localized: "Cancel Dictation"), action: #selector(cancelDictation), keyEquivalent: "").target = self
        }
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
        let latest = state.dictations.latest
        let pasteLast = menu.addItem(withTitle: String(localized: "Paste Last Dictation"), action: #selector(pasteLast), keyEquivalent: "")
        pasteLast.target = self; pasteLast.isEnabled = latest != nil && state.phase == .idle
        let copyLast = menu.addItem(withTitle: String(localized: "Copy Last Dictation"), action: #selector(copyLast), keyEquivalent: "")
        copyLast.target = self; copyLast.isEnabled = latest != nil
        menu.addItem(withTitle: String(localized: "Dictations…"), action: #selector(openDictations), keyEquivalent: "").target = self
        if TextInjector.hasPendingClipboard {
            menu.addItem(withTitle: String(localized: "Restore Previous Clipboard"), action: #selector(restoreClipboard), keyEquivalent: "").target = self
        }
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
    @objc private func cancelDictation() { state.cancelDictation() }
    @objc private func selectProvider(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let provider = STTProvider(rawValue: raw) { state.provider = provider }
    }
    @objc private func selectLanguage(_ item: NSMenuItem) {
        if let code = item.representedObject as? String { state.languageCode = code }
    }
    @objc private func pasteLast() { state.pasteLastDictation() }
    @objc private func copyLast() { state.copyLastDictation() }
    @objc private func openSettings() { showSettingsWindow() }
    @objc private func openDictations() { state.settingsTab = .dictations; showSettingsWindow() }
    @objc private func restoreClipboard() {
        if !TextInjector.restorePendingClipboard() { state.dictations.error = String(localized: "The previous clipboard could not be restored. Check clipboard access and try again.") }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private var settingsWindow: NSWindow?
    private var terminating = false
    private var terminationApproved = false
    private let shutdownCoordinator = ShutdownCoordinator()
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
        guard !terminating else { return terminationApproved ? .terminateNow : .terminateLater }
        terminating = true
        let exitCode = diagnosticExitCode ?? 0
        // Arm the hard deadline before audio/pasteboard cleanup too: even a
        // stalled system API must not delay the process-exit fallback.
        shutdownCoordinator.start(drain: { [self] completion in
            log("application: preparing to quit")
            state.shutdown()
            TextInjector.leavePendingClipboardOnQuit()
            let group = DispatchGroup()
            group.enter(); state.flushDictations { group.leave() }
            group.enter(); WhisperEngine.shared.shutdown { group.leave() }
            group.enter(); SpeechDetector.shared.shutdown { group.leave() }
            group.notify(queue: .global(qos: .userInitiated), execute: completion)
        }, completed: { [weak self] in
            guard let owner = self else { return }
            TerminationReplyScheduler.schedule { [owner] in
                log("application: native cleanup complete")
                owner.terminationApproved = true
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }, expired: {
            _exit(exitCode)
        })
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        shutdownCoordinator.acknowledgeTermination()
        log("application: will terminate")
        TextInjector.leavePendingClipboardOnQuit()
        state.shutdown()
        // Native drain has already finished; the deadline path uses _exit and
        // never reaches this notification or C++/Metal static destructors.
        if let diagnosticExitCode { exit(diagnosticExitCode) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let diagnostic = CommandLine.arguments.contains("--transcribe-test") || CommandLine.arguments.contains("--insert-test") || CommandLine.arguments.contains("--record-test") || CommandLine.arguments.contains("--list-audio-inputs")
        if !diagnostic { installStatusItem() }
        if CommandLine.arguments.contains("--list-audio-inputs") {
            do {
                let snapshot = try CoreAudioInputs.snapshot()
                for input in snapshot.inputs {
                    log("audio-input: id=\(input.id), default=\(input.id == snapshot.defaultID), name=\(input.name), rate=\(input.sampleRate), channels=\(input.channels)")
                }
                diagnosticExitCode = 0
            } catch { diagnosticExitCode = 1; log("audio-input ERROR: unavailable") }
            NSApp.terminate(nil); return
        }
        // Hardware smoke test: capture briefly into memory and discard the audio.
        if CommandLine.arguments.contains("--record-test") {
            Task { @MainActor in
                let recorder = AudioRecorder()
                let devices = AudioDeviceManager(persistSelection: false, selectedUID: "")
                var interruption: AudioInterruption?
                var interruptedAudio: AudioRecorder.Recording?
                let stopInterrupted: (AudioInterruption) -> Void = { reason in
                    guard interruptedAudio == nil else { return }
                    interruption = reason
                    log("record-test interruption: \(reason.rawValue)")
                    interruptedAudio = recorder.stop(); devices.endUse()
                }
                devices.onInterruption = stopInterrupted
                devices.acceptsInitialConfiguration = { [weak recorder] in recorder?.canAcceptInitialConfiguration == true }
                recorder.onInterruption = stopInterrupted
                defer { devices.shutdown(); recorder.cancel(); recorder.onInterruption = nil }
                do {
                    if let index = CommandLine.arguments.firstIndex(of: "--input-device-id"), CommandLine.arguments.count > index + 1 {
                        guard let id = UInt32(CommandLine.arguments[index + 1]), id > 0 else { throw AudioRecorder.RecorderError.unavailable }
                        recorder.inputDeviceID = id
                        guard let input = devices.snapshot.inputs.first(where: { $0.id == id }) else { throw AudioRecorder.RecorderError.unavailable }
                        devices.selectedUID = input.uid
                    }
                    guard Permissions.microphoneAuthorized else {
                        log("record-test ERROR: microphone permission is not granted")
                        diagnosticExitCode = 1
                        NSApp.terminate(nil)
                        return
                    }
                    recorder.inputDeviceID = try devices.beginUse().id
                    var milliseconds = 350
                    if let index = CommandLine.arguments.firstIndex(of: "--record-duration-ms"), CommandLine.arguments.count > index + 1 {
                        guard let value = Int(CommandLine.arguments[index + 1]), (100...5000).contains(value) else { throw AudioRecorder.RecorderError.noInput }
                        milliseconds = value
                    }
                    try recorder.start()
                    try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
                    if CommandLine.arguments.contains("--cancel") {
                        let start = ContinuousClock.now
                        recorder.cancel()
                        let elapsed = start.duration(to: .now)
                        diagnosticExitCode = elapsed < .milliseconds(500) && !recorder.isRunning && interruption == nil ? 0 : 1
                        log("record-test CANCEL: \(elapsed); audio discarded")
                    } else {
                        let recording = interruptedAudio ?? recorder.stop()
                        diagnosticExitCode = recording.samples.isEmpty || recording.interruption != nil || interruption != nil ? 1 : 0
                        log("record-test RESULT: \(recording.samples.count) samples, \(recording.duration)s, interruption=\((interruption ?? recording.interruption)?.rawValue ?? "none"); audio discarded")
                    }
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
            // Opt-in lifecycle smoke: quit while the real native worker owns a
            // model. No effect on normal launches or ordinary transcription QA.
            if let quitIndex = CommandLine.arguments.firstIndex(of: "--quit-after"),
               CommandLine.arguments.count > quitIndex + 1,
               let seconds = Double(CommandLine.arguments[quitIndex + 1]), seconds > 0, seconds <= 30 {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    NSApp.terminate(nil)
                }
            }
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
                    if let speech = error as? SpeechRecognitionFailure {
                        log("transcribe-test ERROR: \(speech.code); input WAV preserved")
                    } else { log("transcribe-test ERROR: \(error.localizedDescription)") }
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
            Task { @MainActor in
                if let idx = CommandLine.arguments.firstIndex(of: "--capture-delay-ms"), idx + 1 < CommandLine.arguments.count,
                   let milliseconds = Int(CommandLine.arguments[idx + 1]) {
                    try? await Task.sleep(nanoseconds: UInt64(max(0, min(10000, milliseconds))) * 1_000_000)
                }
                var target = await TextInjector.captureTarget()
                let foregroundBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1" { log("insert-test foreground: \(foregroundBundle ?? "unknown")") }
                if let expected = CommandLine.arguments.firstIndex(of: "--expected-bundle"), expected + 1 < CommandLine.arguments.count {
                    if foregroundBundle != CommandLine.arguments[expected + 1] { target = .manual(.focusChanged) }
                    if case .target(let actual) = target {
                        if actual.bundleID != CommandLine.arguments[expected + 1] { target = .manual(.focusChanged) }
                    }
                }
                if let expected = CommandLine.arguments.firstIndex(of: "--expected-field"), expected + 1 < CommandLine.arguments.count {
                    if case .target(let actual) = target, actual.fieldIdentifier != CommandLine.arguments[expected + 1] { target = .manual(.focusChanged) }
                }
                if let expected = CommandLine.arguments.firstIndex(of: "--expected-refusal"), expected + 1 < CommandLine.arguments.count {
                    if case .manual(let actual) = target, actual.rawValue == CommandLine.arguments[expected + 1] {} else { target = .manual(.focusChanged) }
                }
                if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1", case .target(let captured) = target {
                    log("insert-test target: \(captured.bundleID ?? "unknown"); AX-writable=\(captured.axWritable); selection-known=\(captured.selection != nil)")
                }
                let delayIndex = CommandLine.arguments.firstIndex(of: "--insert-delay-ms")
                let delay = delayIndex.flatMap { $0 + 1 < CommandLine.arguments.count ? Int(CommandLine.arguments[$0 + 1]) : nil } ?? 1000
                try? await Task.sleep(nanoseconds: UInt64(max(0, min(10000, delay))) * 1_000_000)
                do {
                    let methodIndex = CommandLine.arguments.firstIndex(of: "--insertion-method")
                    let method = methodIndex.flatMap { $0 + 1 < CommandLine.arguments.count ? TextInjector.Method(rawValue: CommandLine.arguments[$0 + 1]) : nil } ?? self.state.insertMethod
                    let outcome = try await TextInjector.insert(text, method: method, restoreClipboard: self.state.restoreClipboard,
                        target: target, verify: CommandLine.arguments.contains("--verify-insertion"))
                    log("insert-test OUTCOME: \(outcome.code); reason=\(outcome.reason?.rawValue ?? "none")")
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
