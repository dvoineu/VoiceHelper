import AppKit
import SwiftUI
import Combine
import Darwin

@main
@MainActor
enum FraziaMain {
    static func main() {
        #if FRAZIA_DEV_BENCHMARK
        if let options = DevBenchmarkRunner.parseOptions(from: CommandLine.arguments) {
            let application = NSApplication.shared
            application.setActivationPolicy(.prohibited)
            Task { @MainActor in
                let exitCode = await DevBenchmarkRunner.run(options: options)
                let group = DispatchGroup()
                group.enter(); WhisperEngine.shared.shutdown { group.leave() }
                group.enter(); MLXAudioASREngine.shared.shutdown { group.leave() }
                group.enter(); LlamaAudioEngine.shared.shutdown { group.leave() }
                group.enter(); MLXTextPostProcessor.shared.shutdown { group.leave() }
                group.enter(); SpeechDetector.shared.shutdown { group.leave() }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    group.notify(queue: .main) { continuation.resume() }
                }
                exit(exitCode)
            }
            application.run()
            return
        }
        #endif
        AppSettingsPersistence.migrateLegacyInterfaceLanguage()
        #if !DEBUG
        if AppIdentity.allowsProductionAnalytics() {
            AnalyticsClient.classifyAtLaunch()
        }
        #endif
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.mainMenu = delegate.makeMainMenu()
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    struct SetupEnvironment {
        var microphoneDenied: () -> Bool
        var accessibilityTrusted: () -> Bool
        var isLocalModelDownloaded: (String) -> Bool

        @MainActor
        static let live = Self(
            microphoneDenied: { Permissions.microphoneDenied },
            accessibilityTrusted: { Permissions.accessibilityTrusted },
            isLocalModelDownloaded: { ModelStore.shared.isInstalledInSnapshot($0) }
        )

        static let clean = Self(
            microphoneDenied: { false },
            accessibilityTrusted: { true },
            isLocalModelDownloaded: { _ in true }
        )
    }

    private let state: AppState
    private let setupEnvironment: SetupEnvironment
    private let onboarding: OnboardingState
    private let analyticsHandoff = AnalyticsHandoff()
    let updates: UpdateController

    init(state: AppState? = nil, setupEnvironment: SetupEnvironment? = nil, onboarding: OnboardingState? = nil, updates: UpdateController? = nil) {
        let resolvedState = state ?? AppState.shared
        self.state = resolvedState
        self.updates = updates ?? UpdateController(state: resolvedState)
        self.onboarding = onboarding ?? OnboardingState(onOutcome: { outcome in
            guard resolvedState === AppState.shared else { return }
            AnalyticsClient.shared.recordSetup(outcome == .completed ? .completed : .skipped)
        })
        if let setupEnvironment {
            self.setupEnvironment = setupEnvironment
        } else {
            self.setupEnvironment = resolvedState === AppState.shared ? .live : .clean
        }
        super.init()
    }
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private weak var activeMicrophoneMenuItem: NSMenuItem?
    private weak var activeMicrophoneSubmenu: NSMenu?
    private var statusIconTimer: Timer?
    private var statusIconStep = 0
    private var languageScroller = StatusBarLanguageScroller()
    private let statusBarToast = StatusBarToastPanel()
    private var scrollEventMonitor: Any?
    private var menuPanelController: MenuPanelController?
    private var commandPaletteController: CommandPaletteController?
    private lazy var menuMicCoordinator = MenuMicrophoneMonitorCoordinator(
        canMonitor: { [weak self] in
            guard let self else { return false }
            return self.state.phase == .idle
                && !self.setupEnvironment.microphoneDenied()
                && (self.state !== AppState.shared || Permissions.microphoneAuthorized)
        },
        startMonitor: { [weak self] in self?.state.startMicrophoneMonitor() },
        stopMonitor: { [weak self] in self?.state.stopMicrophoneTest() }
    )

    var isStatusIconTimerRunning: Bool { statusIconTimer != nil }

    func beginAnalyticsLink() {
        guard let state = analyticsHandoff.begin(analyticsAvailable: AnalyticsClient.shared.isEnabled),
              var components = URLComponents(string: "https://dvoineu.github.io/Frazia/analytics-link.html") else { return }
        components.fragment = "state=\(state.uuidString.lowercased())"
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let visitor = analyticsHandoff.consume(url, analyticsAvailable: AnalyticsClient.shared.isEnabled) else { continue }
            _ = AnalyticsClient.shared.linkWebsiteVisitor(visitor)
        }
    }
    private var statusObservation: AnyCancellable?
    private var updatesObservation: AnyCancellable?

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "VoiceHelper" // Keep the existing menu bar placement after the rename.
        item.behavior = []
        item.isVisible = true
        let menu = NSMenu(title: "Frazia")
        menu.delegate = self
        statusMenu = menu
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        installScrollGestureMonitor()
        state.onCommandPaletteRequested = { [weak self] in self?.toggleCommandPalette() }
        updateStatusItem()
        statusObservation = state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateStatusItem() }
        updatesObservation = updates.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updateStatusItem() }
    }

    private func installScrollGestureMonitor() {
        guard scrollEventMonitor == nil else { return }
        scrollEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleStatusItemScroll(event) ? nil : event
        }
    }

    private func handleStatusItemScroll(_ event: NSEvent) -> Bool {
        guard state.menuBarGesturesEnabled,
              state.phase == .idle,
              let buttonWindow = statusItem?.button?.window,
              event.window === buttonWindow else {
            return false
        }
        let isMomentum = !event.momentumPhase.isEmpty
        let phaseEnded = event.phase == .ended || event.phase == .cancelled
        guard let nextCode = languageScroller.handleScroll(
            deltaY: event.scrollingDeltaY,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            isMomentum: isMomentum,
            phaseEnded: phaseEnded,
            currentCode: state.languageCode,
            recentCodes: state.recentLanguageCodes
        ) else {
            return true
        }
        state.languageCode = nextCode
        statusBarToast.show(text: state.languageName, below: statusItem?.button)
        return true
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true
        if isRightClick {
            popUpClassicStatusMenu()
            return
        }
        let isOptionClick = event?.modifierFlags.contains(.option) == true
        if isOptionClick, state.menuBarGesturesEnabled, (state.phase == .idle || state.phase == .recording) {
            state.toggleDictation()
            return
        }
        openPrimaryStatusSurface()
    }

    func makeMenuPanelController() -> MenuPanelController {
        if let existing = menuPanelController { return existing }
        let controller = MenuPanelController(
            state: state,
            updates: updates,
            actions: .init(
                setupProblem: { [weak self] in self?.setupProblem },
                isMicrophoneDenied: { [weak self] in self?.setupEnvironment.microphoneDenied() ?? false },
                onToggleDictation: { [weak self] in self?.state.toggleDictation() },
                onCancelDictation: { [weak self] in self?.state.cancelDictation() },
                onFixProblem: { [weak self] tab in
                    self?.state.settingsTab = tab
                    self?.showSettingsWindow()
                },
                onSelectPreset: { [weak self] preset in self?.state.applyLocalPreset(preset) },
                onOpenRecognitionSettings: { [weak self] in
                    self?.state.settingsTab = .recognition
                    self?.showSettingsWindow()
                },
                onPasteRecord: { [weak self] record in self?.state.paste(record) },
                onCopyRecord: { [weak self] record in self?.state.copy(record) },
                onOpenDictations: { [weak self] in
                    self?.state.settingsTab = .history
                    self?.showSettingsWindow()
                },
                onOpenSettings: { [weak self] in self?.showSettingsWindow() },
                onOpenCommandPalette: { [weak self] in self?.toggleCommandPalette() },
                onCheckForUpdates: { [weak self] in self?.updates.checkForUpdates() },
                onOpenOnboarding: { [weak self] in
                    guard let self else { return }
                    self.showOnboardingWindow(restart: !self.onboarding.needsPresentation)
                },
                onOpenClassicMenu: { [weak self] in self?.popUpClassicStatusMenu() },
                onQuit: { NSApp.terminate(nil) }
            )
        )
        menuPanelController = controller
        return controller
    }

    func makeCommandPaletteController() -> CommandPaletteController {
        if let existing = commandPaletteController { return existing }
        let controller = CommandPaletteController(
            state: state,
            updates: updates,
            actions: .init(
                onToggleDictation: { [weak self] in self?.state.toggleDictation() },
                onPasteLast: { [weak self] in self?.state.pasteLastDictation() },
                onCopyLast: { [weak self] in self?.state.copyLastDictation() },
                onSelectLanguage: { [weak self] code in self?.state.languageCode = code },
                onSelectPreset: { [weak self] preset in self?.state.applyLocalPreset(preset) },
                onSelectProvider: { [weak self] provider in self?.state.provider = provider },
                onSelectMicrophone: { [weak self] uid in self?.state.audioDevices.selectedUID = uid },
                onPasteDictation: { [weak self] id in
                    guard let self, let record = self.state.dictations.records.first(where: { $0.id == id }) else { return }
                    self.state.paste(record)
                },
                onOpenDictations: { [weak self] in
                    self?.state.settingsTab = .history
                    self?.showSettingsWindow()
                },
                onOpenSettings: { [weak self] in self?.showSettingsWindow() },
                onCheckForUpdates: { [weak self] in self?.updates.checkForUpdates() },
                onOpenOnboarding: { [weak self] in
                    guard let self else { return }
                    self.showOnboardingWindow(restart: !self.onboarding.needsPresentation)
                },
                onToggleClassicMenu: { [weak self] in self?.state.useClassicMenu.toggle() },
                onQuit: { NSApp.terminate(nil) }
            )
        )
        commandPaletteController = controller
        return controller
    }

    func toggleCommandPalette() {
        menuPanelController?.close()
        makeCommandPaletteController().toggle()
    }

    /// Primary click action on the status bar icon: toggles Control Panel unless classic menu is enabled.
    func openPrimaryStatusSurface() {
        if state.useClassicMenu {
            popUpClassicStatusMenu()
        } else {
            makeMenuPanelController().toggle(relativeTo: statusItem?.button)
        }
    }

    func popUpClassicStatusMenu() {
        menuPanelController?.close()
        guard let item = statusItem, let menu = statusMenu else { return }
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    func statusBarVisualState(now: Date = Date()) -> StatusBarVisualState {
        switch state.phase {
        case .idle:
            if setupProblem != nil {
                return .attention(hasSetupProblem: true)
            }
            if updates.availableUpdateVersion != nil {
                return .attention(hasSetupProblem: false)
            }
            return .idle
        case .recording:
            let elapsed = max(0, Int(now.timeIntervalSince(state.recordingStartedAt)))
            return .recording(level: state.level, elapsedSeconds: elapsed)
        case .transcribing, .inserting:
            return .busy(step: statusIconStep)
        }
    }

    func statusItemAppearance() -> (symbol: String, label: String) {
        switch state.phase {
        case .idle:
            if let problem = setupProblem {
                return ("waveform.badge.exclamationmark", "Frazia — \(problem.title)")
            }
            if let version = updates.availableUpdateVersion {
                let symbol = NSImage(systemSymbolName: "waveform.badge.plus", accessibilityDescription: nil) != nil
                    ? "waveform.badge.plus"
                    : "waveform"
                return (symbol, String(localized: "Frazia — Update \(version) available"))
            }
            return ("waveform", "Frazia")
        case .recording:
            return ("waveform.circle.fill", "Frazia, \(String(localized: "recording"))")
        case .transcribing:
            return ("ellipsis.circle", "Frazia, \(String(localized: "recognizing"))")
        case .inserting:
            return ("ellipsis.circle", "Frazia, \(String(localized: "inserting text"))")
        }
    }

    /// Icon stays compact in idle so Frazia never disappears behind the notch.
    /// Live animation timers run only while recording or recognizing and stop immediately in idle.
    func updateStatusItem(reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        let visual = statusBarVisualState()
        syncStatusIconTimer(for: visual, reduceMotion: reduceMotion)
        guard let button = statusItem?.button else { return }
        let appearance = statusItemAppearance()
        let rendered = StatusBarIconRenderer.makeImage(
            for: visual,
            accessibilityLabel: appearance.label,
            reduceMotion: reduceMotion,
            phaseStep: statusIconStep
        )
        button.image = rendered.image
        button.title = rendered.title
        button.imagePosition = rendered.title.isEmpty ? .imageOnly : .imageLeading
        if !rendered.title.isEmpty {
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        }
        button.toolTip = appearance.label
        button.setAccessibilityLabel(appearance.label)
    }

    private func syncStatusIconTimer(for visual: StatusBarVisualState, reduceMotion: Bool) {
        let interval: TimeInterval? = {
            switch visual {
            case .recording:
                // Even with Reduce Motion, update elapsed timer once per second during recording.
                return reduceMotion ? 1.0 : visual.animationInterval
            case .busy:
                return reduceMotion ? nil : visual.animationInterval
            case .idle, .attention:
                return nil
            }
        }()
        guard let interval else {
            statusIconTimer?.invalidate()
            statusIconTimer = nil
            statusIconStep = 0
            return
        }
        if let existing = statusIconTimer, abs(existing.timeInterval - interval) < 0.01 {
            return
        }
        statusIconTimer?.invalidate()
        statusIconTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.statusIconStep &+= 1
                self.updateStatusItem()
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === activeMicrophoneSubmenu {
            menuMicCoordinator.setSubmenuOpen(true)
            return
        }
        activeMicrophoneMenuItem = nil
        activeMicrophoneSubmenu = nil
        menu.autoenablesItems = false
        menu.removeAllItems()
        if let problem = setupProblem {
            let fix = menu.addItem(withTitle: problem.title, action: #selector(fixSetup(_:)), keyEquivalent: "")
            fix.target = self
            fix.representedObject = problem.section
            let config = NSImage.SymbolConfiguration(paletteColors: [Tone.attention.nsColor])
            fix.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            menu.addItem(.separator())
        }

        let title: String
        switch state.phase {
        case .idle: title = String(localized: "Start Dictation")
        case .recording: title = String(localized: "Stop Dictation")
        case .transcribing: title = String(localized: "Recognizing…")
        case .inserting: title = String(localized: "Inserting text…")
        }
        let toggle = menu.addItem(withTitle: title, action: #selector(toggleDictation), keyEquivalent: "")
        toggle.target = self
        toggle.isEnabled = state.phase == .recording || (state.phase == .idle && recordingProblem == nil)
        if toggle.isEnabled { Self.showShortcut(state.toggleHotkey, on: toggle) }
        if state.phase != .idle {
            let cancel = menu.addItem(withTitle: String(localized: "Cancel Dictation"), action: #selector(cancelDictation), keyEquivalent: "\u{1b}")
            cancel.target = self; cancel.keyEquivalentModifierMask = []
        }
        menu.addItem(.separator())

        let latest = state.dictations.latest
        if let latest {
            var parts = [String(localized: "Last"), latest.createdAt.formatted(date: .omitted, time: .shortened)]
            if let app = latest.targetApp?.name { parts.append(app) }
            menu.addItem(withTitle: parts.joined(separator: " · "), action: nil, keyEquivalent: "").isEnabled = false
            let preview = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
            preview.attributedTitle = NSAttributedString(string: Self.preview(latest.bestText ?? ""),
                attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor])
            preview.isEnabled = false
            let pasteLast = menu.addItem(withTitle: String(localized: "Paste Last Dictation"), action: #selector(pasteLast), keyEquivalent: "")
            pasteLast.target = self; pasteLast.isEnabled = state.phase == .idle
            Self.showShortcut(state.pasteLastHotkey, on: pasteLast)
            let copyLast = menu.addItem(withTitle: String(localized: "Copy Last Dictation"), action: #selector(copyLast), keyEquivalent: "")
            copyLast.target = self; copyLast.isEnabled = true
        } else {
            let hintText = Self.emptyDictationHint(toggleHotkey: state.toggleHotkey)
            let hint = menu.addItem(withTitle: hintText, action: nil, keyEquivalent: "")
            hint.attributedTitle = NSAttributedString(
                string: hintText,
                attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]
            )
            hint.isEnabled = false
        }
        menu.addItem(.separator())

        let activePreset = state.activeLocalPreset()
        let engine = menu.addItem(
            withTitle: Self.recognitionMenuTitle(provider: state.provider, activePreset: activePreset),
            action: nil,
            keyEquivalent: ""
        )
        engine.toolTip = engineDetails
        engine.submenu = engineMenu()
        engine.isEnabled = state.phase == .idle

        let language = menu.addItem(
            withTitle: String(localized: "Language: \(state.languageName)"),
            action: nil,
            keyEquivalent: ""
        )
        language.submenu = languageMenu()
        language.isEnabled = state.phase == .idle

        let devices = state.audioDevices
        let micTitle = String(localized: "Microphone: \(devices.currentInput?.name ?? String(localized: "Unavailable"))")
        let microphone = menu.addItem(withTitle: micTitle, action: nil, keyEquivalent: "")
        let micSubmenu = microphoneMenu()
        micSubmenu.delegate = self
        microphone.submenu = micSubmenu
        microphone.isEnabled = state.phase == .idle
        microphone.view = MicrophoneMenuRowView(
            title: micTitle,
            isAccessDenied: setupEnvironment.microphoneDenied(),
            isEnabled: state.phase == .idle,
            state: state
        )
        activeMicrophoneMenuItem = microphone
        activeMicrophoneSubmenu = micSubmenu
        menu.addItem(.separator())

        menu.addItem(withTitle: String(localized: "All Dictations…"), action: #selector(openDictations), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        if let version = updates.availableUpdateVersion {
            let install = menu.addItem(withTitle: String(localized: "Install Update \(version)…"), action: #selector(checkForUpdates), keyEquivalent: "")
            install.target = self
            install.isEnabled = state.phase == .idle && updates.canCheckForUpdates
        }
        let more = menu.addItem(withTitle: String(localized: "More"), action: nil, keyEquivalent: "")
        more.submenu = moreMenu()
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit Frazia"), action: #selector(quit), keyEquivalent: "q").target = self
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard menu !== activeMicrophoneSubmenu else { return }
        let isMicRow = item != nil && item === activeMicrophoneMenuItem
        menuMicCoordinator.setRowHighlighted(isMicRow)
        activeMicrophoneMenuItem?.view?.needsDisplay = true
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === activeMicrophoneSubmenu {
            menuMicCoordinator.setSubmenuOpen(false)
            return
        }
        menuMicCoordinator.menuDidClose()
    }

    nonisolated static func emptyDictationHint(toggleHotkey: Hotkey?) -> String {
        if let hotkey = toggleHotkey {
            return String(localized: "Press \(hotkey.display) and speak — text will appear here")
        }
        return String(localized: "Set a dictation shortcut in Settings")
    }

    nonisolated static func recognitionMenuTitle(provider: STTProvider, activePreset: LocalRecognitionPreset?) -> String {
        switch provider {
        case .local:
            if let preset = activePreset {
                return String(localized: "Mode: \(preset.title)")
            }
            return String(localized: "Mode: Custom")
        case .openai, .deepgram:
            return String(localized: "Recognition: \(provider.shortLabel)")
        }
    }

    /// Shortcuts are shown for reference; the status menu only sees key presses while it is open.
    static func showShortcut(_ hotkey: Hotkey?, on item: NSMenuItem) {
        guard let hotkey, let equivalent = hotkey.menuKeyEquivalent else { return }
        item.keyEquivalent = equivalent.key
        item.keyEquivalentModifierMask = equivalent.modifiers
    }

    static func preview(_ text: String, maxLineLength: Int = 48) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return "“”" }
        var lines: [String] = [""]
        var truncated = false
        for word in words {
            let clippedWord = word.count > maxLineLength ? String(word.prefix(maxLineLength)) : word
            let current = lines[lines.count - 1]
            let candidate = current.isEmpty ? clippedWord : "\(current) \(clippedWord)"
            if candidate.count <= maxLineLength {
                lines[lines.count - 1] = candidate
                if word.count > maxLineLength {
                    truncated = true
                    break
                }
            } else if lines.count < 2 {
                lines.append(clippedWord)
                if word.count > maxLineLength {
                    truncated = true
                    break
                }
            } else {
                truncated = true
                break
            }
        }
        var body = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        if truncated {
            body += "…"
        }
        return "“" + body + "”"
    }

    private var engineDetails: String {
        switch state.provider {
        case .local:
            let base: String
            if let model = ModelStore.shared.model(for: state.localModelID) {
                switch model.engine {
                case .whisper, .none:
                    base = "Whisper \(model.displayName)"
                case .qwen3ASR, .gemma4Audio:
                    base = model.displayName
                }
            } else {
                let name = state.localModelID.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
                base = "Whisper \(name)"
            }
            if let preset = state.activeLocalPreset() {
                return "\(base) · \(preset.qualityLabel)"
            }
            return base
        case .openai: return "\(state.provider.shortLabel) · \(state.openAIModel)"
        case .deepgram: return "\(state.provider.shortLabel) · \(state.deepgramModel)"
        }
    }

    private func engineMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Speech Recognition"))
        menu.autoenablesItems = false
        for provider in STTProvider.allCases {
            let item = menu.addItem(withTitle: provider.shortLabel, action: #selector(selectProvider(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = provider.rawValue
            item.state = provider == state.provider ? .on : .off
        }
        if state.provider == .local, state === AppState.shared {
            menu.addItem(.separator())
            let hardware = MacHardware.current
            let activePreset = state.activeLocalPreset(hardware: hardware)
            for preset in LocalRecognitionPreset.allCases {
                let spec = preset.resolve(hardware: hardware, isDownloaded: setupEnvironment.isLocalModelDownloaded)
                guard spec.isSupported else { continue }
                if spec.missingModelIDs.isEmpty {
                    let item = menu.addItem(withTitle: preset.title, action: #selector(selectLocalPreset(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = preset.rawValue
                    item.toolTip = "\(preset.qualityLabel) — \(preset.whenToUse)"
                    item.state = activePreset == preset ? .on : .off
                } else {
                    let sizeLabel = ModelStore.formatByteCount(ModelStore.shared.totalBytes(for: spec.missingModelIDs))
                    let title = String(localized: "\(preset.title) — Download \(sizeLabel)…")
                    let item = menu.addItem(withTitle: title, action: #selector(openRecognitionSettings), keyEquivalent: "")
                    item.target = self
                }
            }
            #if FRAZIA_DEV_BENCHMARK
            if AppIdentity.isDevelopment() {
                menu.addItem(.separator())
                for row in ModelStore.shared.rows where row.isDownloaded {
                    let item = menu.addItem(withTitle: row.model.displayName, action: #selector(selectModel(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = row.model.id
                    item.state = row.model.id == state.localModelID ? .on : .off
                }
            }
            #endif
        }
        menu.addItem(.separator())
        let detailItem = menu.addItem(withTitle: engineDetails, action: nil, keyEquivalent: "")
        detailItem.attributedTitle = NSAttributedString(
            string: engineDetails,
            attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]
        )
        detailItem.isEnabled = false
        return menu
    }

    private func languageMenu() -> NSMenu {
        let languages = NSMenu(title: String(localized: "Language"))
        languages.autoenablesItems = false
        for language in LanguageChoice.all {
            let item = languages.addItem(withTitle: language.name, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.code
            item.state = language.code == state.languageCode ? .on : .off
        }
        return languages
    }

    private func moreMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "More"))
        menu.autoenablesItems = false
        if updates.availableUpdateVersion == nil && updates.eligibility.isEnabled {
            let check = menu.addItem(withTitle: String(localized: "Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "")
            check.target = self
            check.isEnabled = state.phase == .idle && updates.canCheckForUpdates
        }
        let setup = menu.addItem(withTitle: String(localized: "Repeat Initial Setup…"), action: #selector(openOnboarding), keyEquivalent: "")
        setup.target = self
        setup.isEnabled = state.phase == .idle
        return menu
    }

    private func microphoneMenu() -> NSMenu {
        let devices = state.audioDevices
        let menu = NSMenu(title: String(localized: "Microphone"))
        menu.autoenablesItems = false
        let automatic = menu.addItem(withTitle: Self.autoMicrophoneTitle(devices), action: #selector(selectMicrophone(_:)), keyEquivalent: "")
        automatic.target = self; automatic.representedObject = ""
        automatic.state = devices.selectedUID.isEmpty ? .on : .off
        menu.addItem(.separator())
        for input in devices.snapshot.orderedForPicker {
            let item = menu.addItem(withTitle: input.displayName, action: #selector(selectMicrophone(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = input.uid
            item.state = input.uid == devices.selectedUID ? .on : .off
        }
        return menu
    }

    /// "Auto (MacBook Pro Microphone)" while Auto is selected.
    @MainActor static func autoMicrophoneTitle(_ devices: AudioDeviceManager) -> String {
        guard devices.selectedUID.isEmpty, let input = devices.currentInput else { return String(localized: "Auto") }
        return String(localized: "Auto (\(input.name))")
    }

    private var recordingProblem: (title: String, section: AppState.SettingsTab)? {
        state.recordingProblem(microphoneDenied: setupEnvironment.microphoneDenied(),
                               isDownloaded: setupEnvironment.isLocalModelDownloaded)
    }

    /// Lack of Accessibility or a shortcut still allows dictation and manual copying.
    var setupProblem: (title: String, section: AppState.SettingsTab)? {
        if let problem = recordingProblem { return problem }
        if !setupEnvironment.accessibilityTrusted() {
            return (String(localized: "Accessibility access needed — Fix…"), .general)
        }
        if state.shortcutError != nil || !state.shortcutConflicts.isEmpty {
            return (String(localized: "Shortcut problem — Fix…"), .shortcuts)
        }
        return nil
    }

    func makeMainMenu() -> NSMenu {
        let root = NSMenu()
        let application = NSMenu(title: "Frazia")
        application.addItem(withTitle: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        if updates.eligibility.isEnabled {
            application.addItem(withTitle: String(localized: "Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "").target = self
        }
        application.addItem(withTitle: String(localized: "Quit Frazia"), action: #selector(quit), keyEquivalent: "q").target = self
        root.addItem(withTitle: "Frazia", action: nil, keyEquivalent: "").submenu = application
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        root.addItem(withTitle: String(localized: "Edit"), action: nil, keyEquivalent: "").submenu = edit
        return root
    }

    @objc private func toggleDictation() { state.toggleDictation() }
    @objc private func cancelDictation() { state.cancelDictation() }
    @objc private func selectProvider(_ item: NSMenuItem) {
        guard state.phase == .idle, let raw = item.representedObject as? String, let provider = STTProvider(rawValue: raw) else { return }
        guard state.recognitionReadiness(for: provider, isDownloaded: setupEnvironment.isLocalModelDownloaded).canRecord else {
            openRecognitionSettings()
            return
        }
        state.provider = provider
    }
    @objc private func selectLocalPreset(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let preset = LocalRecognitionPreset(rawValue: raw) {
            state.applyLocalPreset(preset)
        }
    }
    @objc private func openRecognitionSettings() {
        state.settingsTab = .recognition
        showSettingsWindow()
    }
    @objc private func selectModel(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { state.localModelID = id }
    }
    @objc private func selectMicrophone(_ item: NSMenuItem) {
        if let uid = item.representedObject as? String { state.audioDevices.selectedUID = uid }
    }
    @objc private func fixSetup(_ item: NSMenuItem) {
        if let section = item.representedObject as? AppState.SettingsTab { state.settingsTab = section }
        showSettingsWindow()
    }
    @objc private func selectLanguage(_ item: NSMenuItem) {
        if let code = item.representedObject as? String { state.languageCode = code }
    }
    @objc private func pasteLast() { state.pasteLastDictation() }
    @objc private func copyLast() { state.copyLastDictation() }
    @objc private func openSettings() { showSettingsWindow() }
    @objc private func checkForUpdates() { updates.checkForUpdates() }
    @objc private func openOnboarding() { showOnboardingWindow(restart: !onboarding.needsPresentation) }
    @objc private func openDictations() { state.settingsTab = .history; showSettingsWindow() }
    @objc private func quit() { NSApp.terminate(nil) }

    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var terminating = false
    private var terminationApproved = false
    private let shutdownCoordinator = ShutdownCoordinator()
    private var diagnosticExitCode: Int32?

    func showSettingsWindow() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(state: state, updates: updates))
            let window = NSWindow(contentViewController: host)
            window.title = String(localized: "Frazia Settings")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 720, height: 540))
            window.contentMinSize = NSSize(width: 720, height: 540)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func showOnboardingWindow(restart: Bool = false) {
        guard state.phase == .idle else { return }
        if onboardingWindow == nil {
            if restart { onboarding.restart() }
            state.stopMicrophoneTest()
            settingsWindow?.close()
            let host = NSHostingController(rootView: OnboardingView(state: state, onboarding: onboarding) { [weak self] in
                self?.onboardingWindow?.close()
            })
            let window = NSWindow(contentViewController: host)
            window.title = String(localized: "Welcome to Frazia")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 720, height: 540))
            window.contentMinSize = NSSize(width: 720, height: 540)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            onboardingWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            PermissionGuideCoordinator.shared.cancel(ifSourcePrefix: "settings.")
            return
        }
        guard window === onboardingWindow else { return }
        PermissionGuideCoordinator.shared.cancel(ifSourcePrefix: "onboarding.")
        if state.onboardingTrial?.hasRecording == true, state.phase != .idle { state.cancelDictation() }
        state.stopMicrophoneTest()
        state.onboardingTrial = nil
        // Destroy the host, so polling and trial-field closures end on close.
        window.contentViewController = nil
        onboardingWindow = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.isVisible = true
        if onboarding.needsPresentation { showOnboardingWindow() }
        else { showSettingsWindow() }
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
            group.enter(); MLXAudioASREngine.shared.shutdown { group.leave() }
            group.enter(); LlamaAudioEngine.shared.shutdown { group.leave() }
            group.enter(); MLXTextPostProcessor.shared.shutdown { group.leave() }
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
            LlamaAudioEngine.terminateAllImmediately()
            _exit(exitCode)
        })
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        statusIconTimer?.invalidate()
        statusIconTimer = nil
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
            scrollEventMonitor = nil
        }
        statusBarToast.hide()
        menuPanelController?.close()
        commandPaletteController?.close()
        menuMicCoordinator.menuDidClose()
        shutdownCoordinator.acknowledgeTermination()
        log("application: will terminate")
        TextInjector.leavePendingClipboardOnQuit()
        state.shutdown()
        if state === AppState.shared { AnalyticsClient.shared.shutdown() }
        // Native drain has already finished; the deadline path uses _exit and
        // never reaches this notification or C++/Metal static destructors.
        if let diagnosticExitCode { exit(diagnosticExitCode) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let e2e = CommandLine.arguments.contains("--sparkle-e2e-report")
        let diagnostic = e2e || CommandLine.arguments.contains("--transcribe-test") || CommandLine.arguments.contains("--insert-test") || CommandLine.arguments.contains("--record-test") || CommandLine.arguments.contains("--list-audio-inputs")
        if !diagnostic { installStatusItem() }
        if !diagnostic && state === AppState.shared { AnalyticsClient.shared.resume(installClass: AnalyticsClient.storedInstallClass()) }
        if CommandLine.arguments.contains("--list-audio-inputs") {
            Task { @MainActor in
                do {
                    let snapshot = try await CoreAudioInputs.snapshotAsync()
                    for input in snapshot.inputs {
                        log("audio-input: id=\(input.id), default=\(input.id == snapshot.defaultID), name=\(input.name), rate=\(input.sampleRate), channels=\(input.channels)")
                    }
                    diagnosticExitCode = 0
                } catch { diagnosticExitCode = 1; log("audio-input ERROR: unavailable") }
                NSApp.terminate(nil)
            }
            return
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
                    await devices.refreshAsync()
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
                    recorder.inputDeviceID = try await devices.beginUseAsync().id
                    var milliseconds = 350
                    if let index = CommandLine.arguments.firstIndex(of: "--record-duration-ms"), CommandLine.arguments.count > index + 1 {
                        guard let value = Int(CommandLine.arguments[index + 1]), (100...5000).contains(value) else { throw AudioRecorder.RecorderError.noInput }
                        milliseconds = value
                    }
                    try await recorder.startAsync()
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
        // Explicit destinations remain available for QA and support. Legacy
        // hasShownSettings never marks the new onboarding as completed.
        let forceSettings = CommandLine.arguments.contains("--settings")
        let forceOnboarding = CommandLine.arguments.contains("--onboarding")
        let e2eReport = CommandLine.arguments.contains("--sparkle-e2e-report")
        guard !e2eReport, onboarding.needsPresentation || forceSettings || forceOnboarding else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if forceOnboarding { self.showOnboardingWindow(restart: true) }
            else if forceSettings { self.showSettingsWindow() }
            else { self.showOnboardingWindow() }
        }
    }
}
