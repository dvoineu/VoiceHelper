import AppKit
import Combine
import SwiftUI

// MARK: - Command Palette Engine (#220)

struct CommandPaletteItem: Identifiable, Equatable, Sendable {
    enum Group: String, CaseIterable, Sendable {
        case actions
        case language
        case mode
        case microphone
        case dictations
        case app

        var title: String {
            switch self {
            case .actions: return String(localized: "Actions")
            case .language: return String(localized: "Language")
            case .mode: return String(localized: "Recognition mode")
            case .microphone: return String(localized: "Microphone")
            case .dictations: return String(localized: "Dictations")
            case .app: return "Frazia"
            }
        }
    }

    enum Command: Equatable, Sendable {
        case toggleDictation
        case pasteLast
        case copyLast
        case selectLanguage(code: String)
        case selectPreset(LocalRecognitionPreset)
        case selectProvider(STTProvider)
        case selectMicrophone(uid: String)
        case pasteDictation(id: UUID)
        case openDictations
        case openSettings
        case checkForUpdates
        case openOnboarding
        case toggleClassicMenu
        case quit
    }

    let id: String
    let group: Group
    let symbol: String
    let title: String
    let subtitle: String
    let badge: String
    let keywords: String
    let isTopItem: Bool
    let isEnabled: Bool
    let command: Command
}

enum CommandPaletteEngine {
    static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tokens(in text: String) -> [String] {
        normalize(text)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func languageKeywords(for code: String) -> String {
        switch code {
        case "auto": return "language auto autodetect язык авто автоопределение"
        case "ru": return "language russian ru язык русский рус"
        case "en": return "language english en язык английский англ"
        case "uk": return "language ukrainian uk ua язык украинский укр"
        case "de": return "language german deutsch de язык немецкий нем"
        case "fr": return "language french francais fr язык французский фр"
        case "es": return "language spanish espanol es язык испанский исп"
        case "it": return "language italian italiano it язык итальянский ит"
        case "pt": return "language portuguese pt язык португальский порт"
        case "pl": return "language polish pl язык польский пол"
        case "tr": return "language turkish tr язык турецкий тур"
        case "zh": return "language chinese zh язык китайский кит"
        case "ja": return "language japanese ja jp язык японский яп"
        case "ko": return "language korean ko язык корейский кор"
        case "ar": return "language arabic ar язык арабский ар"
        default: return "language язык \(code)"
        }
    }

    static func presetKeywords(for preset: LocalRecognitionPreset) -> String {
        switch preset {
        case .ultraFast:
            return "mode quality speed fast quick replies ultra-fast режим качество скорость быстро сверхбыстро ультрабыстрый быстрые ответы короткий ответ"
        case .balanced:
            return "mode quality standard balanced everyday text режим качество стандарт сбалансированный повседневный текст"
        case .highAccuracy:
            return "mode quality high accuracy emails docs documents cleanup режим качество высокая точность письма документы очистка"
        case .maximumAccuracy:
            return "mode quality maximum max accuracy terms numbers precision режим качество максимальная максимум точность термины цифры"
        }
    }

    @MainActor
    static func buildItems(
        state: AppState,
        updates: UpdateController,
        hardware: MacHardware = .current,
        isDownloaded: ((String) -> Bool)? = nil
    ) -> [CommandPaletteItem] {
        let checkDownloaded = isDownloaded ?? { state.modelStore.isInstalledInSnapshot($0) }
        var items: [CommandPaletteItem] = []
        let isIdle = state.phase == .idle
        let problem = isIdle ? state.recordingProblem(microphoneDenied: state.microphoneAccessDenied,
                                                      isDownloaded: checkDownloaded) : nil

        // Actions
        let toggleTitle: String = state.phase == .recording
            ? String(localized: "Stop Dictation")
            : String(localized: "Start Dictation")
        items.append(CommandPaletteItem(
            id: "action.toggle",
            group: .actions,
            symbol: "mic.fill",
            title: toggleTitle,
            subtitle: problem?.title ?? (state.provider == .local ? String(localized: "Works offline on this Mac") : state.provider.shortLabel),
            badge: state.toggleHotkey?.display ?? "",
            keywords: "start stop dictation record voice начать остановить диктовку запись голос старт",
            isTopItem: true,
            isEnabled: state.phase == .recording || (isIdle && problem == nil),
            command: .toggleDictation
        ))

        if let latest = state.dictations.latest {
            let previewSubtitle = state.hideDictationTextInPanel
                ? String(localized: "Text hidden — open Dictations to view")
                : AppDelegate.preview(latest.bestText ?? "", maxLineLength: 42).replacingOccurrences(of: "\n", with: " ")
            items.append(CommandPaletteItem(
                id: "action.pasteLast",
                group: .actions,
                symbol: "arrow.right.to.line",
                title: String(localized: "Paste Last Dictation"),
                subtitle: previewSubtitle,
                badge: state.pasteLastHotkey?.display ?? "",
                keywords: "paste last dictation вставить последнюю диктовку текст",
                isTopItem: true,
                isEnabled: isIdle,
                command: .pasteLast
            ))
            items.append(CommandPaletteItem(
                id: "action.copyLast",
                group: .actions,
                symbol: "doc.on.doc",
                title: String(localized: "Copy Last Dictation"),
                subtitle: String(localized: "Copy to clipboard"),
                badge: "",
                keywords: "copy last dictation clipboard скопировать копировать последнюю диктовку буфер",
                isTopItem: false,
                isEnabled: true,
                command: .copyLast
            ))
        }

        // Languages
        for language in LanguageChoice.all {
            let selected = language.code == state.languageCode
            items.append(CommandPaletteItem(
                id: "lang.\(language.code)",
                group: .language,
                symbol: "globe",
                title: String(localized: "Language: \(language.name)"),
                subtitle: selected ? String(localized: "Selected") : String(localized: "Switch language"),
                badge: selected ? "✓" : "",
                keywords: languageKeywords(for: language.code),
                isTopItem: selected,
                isEnabled: isIdle,
                command: .selectLanguage(code: language.code)
            ))
        }

        // Modes (local presets + cloud providers)
        let activePreset = state.activeLocalPreset(hardware: hardware)
        for preset in LocalRecognitionPreset.allCases {
            let spec = preset.resolve(hardware: hardware, isDownloaded: checkDownloaded)
            guard spec.isSupported else { continue }
            let selected = state.provider == .local && activePreset == preset
            let missing = spec.missingModelIDs.first.map { id in
                state.downloadingProgress(for: id) == nil ? RecognitionReadiness.missingModel(id) : .downloading(id)
            }
            items.append(CommandPaletteItem(
                id: "mode.\(preset.rawValue)",
                group: .mode,
                symbol: preset.symbol,
                title: String(localized: "Mode: \(preset.title)"),
                subtitle: missing?.message ?? "\(preset.qualityLabel) · \(preset.whenToUse)",
                badge: selected ? "✓" : "",
                keywords: presetKeywords(for: preset),
                isTopItem: selected,
                isEnabled: isIdle && missing == nil,
                command: .selectPreset(preset)
            ))
        }
        for provider in [STTProvider.openai, STTProvider.deepgram] {
            let selected = state.provider == provider
            let readiness = state.recognitionReadiness(for: provider, isDownloaded: checkDownloaded)
            items.append(CommandPaletteItem(
                id: "provider.\(provider.rawValue)",
                group: .mode,
                symbol: "cloud",
                title: String(localized: "Recognition: \(provider.shortLabel)"),
                subtitle: readiness.message ?? provider.cardSubtitle,
                badge: selected ? "✓" : "",
                keywords: "provider cloud recognition api openai deepgram провайдер облако распознавание",
                isTopItem: selected,
                isEnabled: isIdle && readiness.canRecord,
                command: .selectProvider(provider)
            ))
        }

        // Microphones
        let devices = state.audioDevices
        let autoSelected = devices.selectedUID.isEmpty
        items.append(CommandPaletteItem(
            id: "mic.auto",
            group: .microphone,
            symbol: "mic",
            title: String(localized: "Microphone: \(AppDelegate.autoMicrophoneTitle(devices))"),
            subtitle: autoSelected ? String(localized: "Selected") : String(localized: "Automatic input"),
            badge: autoSelected ? "✓" : "",
            keywords: "microphone mic input audio auto микрофон мик вход авто",
            isTopItem: autoSelected,
            isEnabled: isIdle,
            command: .selectMicrophone(uid: "")
        ))
        for input in devices.snapshot.orderedForPicker {
            let selected = input.uid == devices.selectedUID
            items.append(CommandPaletteItem(
                id: "mic.\(input.uid)",
                group: .microphone,
                symbol: "mic",
                title: String(localized: "Microphone: \(input.displayName)"),
                subtitle: selected ? String(localized: "Selected") : String(localized: "Switch microphone"),
                badge: selected ? "✓" : "",
                keywords: "microphone mic input audio микрофон мик вход \(input.name)",
                isTopItem: selected,
                isEnabled: isIdle,
                command: .selectMicrophone(uid: input.uid)
            ))
        }

        // Dictations (respects hideDictationTextInPanel privacy setting!)
        if !state.hideDictationTextInPanel {
            let searchableRecords = state.dictations.records.filter {
                guard let text = $0.bestText else { return false }
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.prefix(25)

            for (index, record) in searchableRecords.enumerated() {
                let text = record.bestText ?? ""
                var metaParts: [String] = []
                if let appName = record.targetApp?.name, !appName.isEmpty { metaParts.append(appName) }
                metaParts.append(record.createdAt.formatted(date: .omitted, time: .shortened))
                items.append(CommandPaletteItem(
                    id: "dict.\(record.id.uuidString)",
                    group: .dictations,
                    symbol: "text.quote",
                    title: text,
                    subtitle: metaParts.joined(separator: " · "),
                    badge: index < 3 ? "⌥\(index + 1)" : "",
                    keywords: "dictation history text диктовка текст \(record.targetApp?.name ?? "")",
                    isTopItem: index < 2,
                    isEnabled: isIdle,
                    command: .pasteDictation(id: record.id)
                ))
            }
        }

        // App & maintenance items
        items.append(CommandPaletteItem(
            id: "app.dictations",
            group: .app,
            symbol: "list.bullet",
            title: String(localized: "All Dictations…"),
            subtitle: String(localized: "Open full dictation list"),
            badge: "",
            keywords: "all dictations history list все диктовки история список",
            isTopItem: false,
            isEnabled: true,
            command: .openDictations
        ))
        items.append(CommandPaletteItem(
            id: "app.settings",
            group: .app,
            symbol: "gearshape",
            title: String(localized: "Settings…"),
            subtitle: String(localized: "Preferences and shortcuts"),
            badge: "⌘,",
            keywords: "settings preferences options настройки параметры",
            isTopItem: false,
            isEnabled: true,
            command: .openSettings
        ))
        if let version = updates.availableUpdateVersion {
            items.append(CommandPaletteItem(
                id: "app.update",
                group: .app,
                symbol: "arrow.down.circle",
                title: String(localized: "Install Update \(version)…"),
                subtitle: String(localized: "Update available"),
                badge: "",
                keywords: "update install version обновление обновить установить версия",
                isTopItem: true,
                isEnabled: isIdle && updates.canCheckForUpdates,
                command: .checkForUpdates
            ))
        } else if updates.eligibility.isEnabled {
            items.append(CommandPaletteItem(
                id: "app.update",
                group: .app,
                symbol: "arrow.down.circle",
                title: String(localized: "Check for Updates…"),
                subtitle: String(localized: "Check for a newer version of Frazia"),
                badge: "",
                keywords: "check updates version проверить обновления обновить версия",
                isTopItem: false,
                isEnabled: isIdle && updates.canCheckForUpdates,
                command: .checkForUpdates
            ))
        }
        items.append(CommandPaletteItem(
            id: "app.onboarding",
            group: .app,
            symbol: "sparkles",
            title: String(localized: "Repeat Initial Setup…"),
            subtitle: String(localized: "Permissions and recognition mode"),
            badge: "",
            keywords: "setup onboarding wizard permissions повторить первичную настройку мастер онбординг разрешения",
            isTopItem: false,
            isEnabled: isIdle,
            command: .openOnboarding
        ))
        items.append(CommandPaletteItem(
            id: "app.classicMenu",
            group: .app,
            symbol: "menubar.rectangle",
            title: state.useClassicMenu ? String(localized: "Use Control Panel") : String(localized: "Use Classic Menu"),
            subtitle: String(localized: "Switch primary menu bar style"),
            badge: "",
            keywords: "classic menu control panel пульт классическое меню панель",
            isTopItem: false,
            isEnabled: true,
            command: .toggleClassicMenu
        ))
        items.append(CommandPaletteItem(
            id: "app.quit",
            group: .app,
            symbol: "power",
            title: String(localized: "Quit Frazia"),
            subtitle: "",
            badge: "⌘Q",
            keywords: "quit exit close выйти выход закрыть",
            isTopItem: false,
            isEnabled: true,
            command: .quit
        ))

        return items
    }

    /// Filters items by word-prefix matching across bilingual titles and keywords,
    /// returning curated top items when query is empty.
    static func filter(items: [CommandPaletteItem], query: String) -> [CommandPaletteItem] {
        let queryTokens = tokens(in: query)
        guard !queryTokens.isEmpty else {
            return items.filter(\.isTopItem)
        }

        var scored: [(item: CommandPaletteItem, score: Int, order: Int)] = []
        for (index, item) in items.enumerated() {
            let titleTokens = tokens(in: item.title)
            let subtitleTokens = tokens(in: item.subtitle)
            let keywordTokens = tokens(in: item.keywords)
            let allTokens = titleTokens + subtitleTokens + keywordTokens

            var totalScore = 0
            var allMatched = true
            for qToken in queryTokens {
                if titleTokens.contains(where: { $0 == qToken }) {
                    totalScore += 30
                } else if titleTokens.contains(where: { $0.hasPrefix(qToken) }) {
                    totalScore += 22
                } else if keywordTokens.contains(where: { $0 == qToken }) {
                    totalScore += 18
                } else if allTokens.contains(where: { $0.hasPrefix(qToken) }) {
                    totalScore += 12
                } else {
                    allMatched = false
                    break
                }
            }
            if allMatched {
                // Prefer actionable commands over passive dictations when scores tie.
                if item.group != .dictations { totalScore += 3 }
                scored.append((item, totalScore, index))
            }
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.order < rhs.order
            }
            .map(\.item)
    }
}

// MARK: - Voice Command Matcher Research (#221)

/// Isolated research matcher for spoken settings commands inside the Command Palette.
/// NEVER invoked from `VoiceCommands` or normal dictation sessions.
enum PaletteVoiceCommandMatcher {
    enum Outcome: Equatable, Sendable {
        case matched(CommandPaletteItem)
        case ambiguous([CommandPaletteItem])
        case noMatch
    }

    private static let fillerWords: Set<String> = [
        // RU conversational fillers / command verbs
        "переключи", "переключить", "включи", "включить", "выбери", "выбрать",
        "поставь", "поставить", "смени", "сменить", "открой", "открыть",
        "на", "в", "и", "пожалуйста", "мне", "сейчас", "фразья", "фразия", "frazia",
        // EN conversational fillers / command verbs
        "switch", "set", "change", "select", "turn", "open", "use", "to", "the", "my", "please", "on", "for", "and",
    ]

    /// Maps a spoken transcript strictly against non-dictation palette commands.
    /// Returns `.ambiguous` when multiple candidates score closely so destructive or
    /// unintended switches never auto-execute.
    static func match(transcript: String, items: [CommandPaletteItem]) -> Outcome {
        let rawTokens = CommandPaletteEngine.tokens(in: transcript)
        guard !rawTokens.isEmpty, rawTokens.count <= 8 else { return .noMatch }

        let contentTokens = rawTokens.filter { !fillerWords.contains($0) }
        guard !contentTokens.isEmpty else { return .noMatch }

        // Strictly exclude dictation records — voice commands only target settings/actions.
        let eligible = items.filter { $0.group != .dictations && $0.isEnabled }
        guard !eligible.isEmpty else { return .noMatch }

        var scored: [(item: CommandPaletteItem, score: Double)] = []
        for item in eligible {
            let titleTokens = Set(CommandPaletteEngine.tokens(in: item.title))
            let keywordTokens = Set(CommandPaletteEngine.tokens(in: item.keywords))
            let allTokens = titleTokens.union(keywordTokens)

            var matchedTokens = 0
            var specificityPoints: Double = 0

            for token in contentTokens {
                if titleTokens.contains(token) {
                    matchedTokens += 1
                    specificityPoints += 1.0
                } else if keywordTokens.contains(token) {
                    matchedTokens += 1
                    specificityPoints += 0.85
                } else if token.count >= 3, allTokens.contains(where: { $0.hasPrefix(token) || token.hasPrefix($0) && $0.count >= 4 }) {
                    matchedTokens += 1
                    specificityPoints += 0.65
                }
            }

            // Every meaningful content token must be accounted for to prevent false positives on ordinary sentences.
            guard matchedTokens == contentTokens.count else { continue }

            // Bonus for hitting a specific value (not just a category word like "язык" or "language").
            let categoryWords: Set<String> = [
                "language", "язык", "mode", "режим", "quality", "качество",
                "microphone", "микрофон", "мик", "provider", "провайдер",
            ]
            let hasSpecificToken = contentTokens.contains { !categoryWords.contains($0) }
            let score = (specificityPoints / Double(contentTokens.count)) + (hasSpecificToken ? 0.5 : 0.0)
            scored.append((item, score))
        }

        guard !scored.isEmpty else { return .noMatch }
        scored.sort { $0.score > $1.score }

        let top = scored[0]
        // Category-only phrase (no specific value token) is always ambiguous if >1 candidate exists.
        if top.score < 1.15 && scored.count > 1 {
            return .ambiguous(Array(scored.prefix(4).map(\.item)))
        }
        if scored.count >= 2 && (top.score - scored[1].score) < 0.15 {
            let close = scored.filter { top.score - $0.score < 0.15 }.prefix(4).map(\.item)
            return .ambiguous(Array(close))
        }
        guard top.score >= 1.1 else { return .noMatch }
        return .matched(top.item)
    }
}

// MARK: - Command Palette Controller (#220)

@MainActor
final class CommandPaletteController {
    struct Actions {
        var onToggleDictation: () -> Void
        var onPasteLast: () -> Void
        var onCopyLast: () -> Void
        var onSelectLanguage: (String) -> Void
        var onSelectPreset: (LocalRecognitionPreset) -> Void
        var onSelectProvider: (STTProvider) -> Void
        var onSelectMicrophone: (String) -> Void
        var onPasteDictation: (UUID) -> Void
        var onOpenDictations: () -> Void
        var onOpenSettings: () -> Void
        var onCheckForUpdates: () -> Void
        var onOpenOnboarding: () -> Void
        var onToggleClassicMenu: () -> Void
        var onQuit: () -> Void
    }

    private let state: AppState
    private let updates: UpdateController
    private let actions: Actions
    private(set) var panel: MenuPanelWindow?
    private let model = CommandPaletteViewModel()
    private var availabilityObservation: AnyCancellable?
    private var globalMouseMonitor: Any?
    private var workspaceObserver: NSObjectProtocol?
    private(set) var isShown = false

    init(state: AppState, updates: UpdateController, actions: Actions) {
        self.state = state
        self.updates = updates
        self.actions = actions
    }

    func toggle() {
        if isShown { close() } else { show() }
    }

    func show() {
        refreshItems()
        // A hardware refresh or a completed download can change the enabled
        // commands while the palette is open. Ignore level and progress events.
        availabilityObservation = Publishers.MergeMany([
            state.$phase.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            state.$keyCheck.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            state.audioDevices.$snapshot.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            state.audioDevices.$error.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            state.modelStore.downloadEvents.map { _ in () }.eraseToAnyPublisher()
        ])
        .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
        .sink { [weak self] in self?.refreshItems() }
        if state.microphoneUnavailable { state.audioDevices.scheduleRefresh() }
        model.query = ""
        model.selectedIndex = 0
        model.feedback = nil
        ensurePanel()
        guard let panel else { return }
        positionPanel(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        isShown = true
        installDismissMonitors()
    }

    func close() {
        guard isShown || panel?.isVisible == true else { return }
        isShown = false
        availabilityObservation = nil
        removeDismissMonitors()
        panel?.orderOut(nil)
    }

    func refreshItems() {
        model.allItems = CommandPaletteEngine.buildItems(state: state, updates: updates)
    }

    func execute(_ item: CommandPaletteItem) {
        guard item.isEnabled else { return }
        switch item.command {
        case .toggleDictation:
            close()
            actions.onToggleDictation()
        case .pasteLast:
            close()
            actions.onPasteLast()
        case .copyLast:
            actions.onCopyLast()
            close()
        case .selectLanguage(let code):
            actions.onSelectLanguage(code)
            close()
        case .selectPreset(let preset):
            guard state.phase == .idle else { return }
            let spec = preset.resolve(hardware: .current, isDownloaded: state.modelStore.isDownloaded)
            guard spec.isSupported, spec.missingModelIDs.isEmpty else { refreshItems(); return }
            actions.onSelectPreset(preset)
            close()
        case .selectProvider(let provider):
            guard state.phase == .idle,
                  state.recognitionReadiness(for: provider, isDownloaded: state.modelStore.isDownloaded).canRecord
            else { refreshItems(); return }
            actions.onSelectProvider(provider)
            close()
        case .selectMicrophone(let uid):
            actions.onSelectMicrophone(uid)
            close()
        case .pasteDictation(let id):
            close()
            actions.onPasteDictation(id)
        case .openDictations:
            close()
            actions.onOpenDictations()
        case .openSettings:
            close()
            actions.onOpenSettings()
        case .checkForUpdates:
            close()
            actions.onCheckForUpdates()
        case .openOnboarding:
            close()
            actions.onOpenOnboarding()
        case .toggleClassicMenu:
            actions.onToggleClassicMenu()
            close()
        case .quit:
            close()
            actions.onQuit()
        }
    }

    private func ensurePanel() {
        if panel != nil { return }
        let window = MenuPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.sharingType = .none

        let view = CommandPaletteView(
            model: model,
            onExecute: { [weak self] item in self?.execute(item) },
            onClose: { [weak self] in self?.close() }
        )
        window.contentView = NSHostingView(rootView: view)
        panel = window
    }

    private func positionPanel(_ panel: NSPanel) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = min(480, visible.width - 24)
        let height: CGFloat = min(420, visible.height - 48)
        let x = visible.midX - width * 0.5
        let y = visible.maxY - height - min(140, visible.height * 0.16)
        panel.setFrame(CGRect(x: floor(x), y: floor(max(visible.minY + 16, y)), width: width, height: height), display: true)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.close() }
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if activated?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                Task { @MainActor [weak self] in self?.close() }
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor); self.globalMouseMonitor = nil }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver); self.workspaceObserver = nil }
    }

    deinit {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
    }
}

@MainActor
final class CommandPaletteViewModel: ObservableObject {
    @Published var query: String = "" {
        didSet { selectedIndex = 0 }
    }
    @Published var allItems: [CommandPaletteItem] = []
    @Published var selectedIndex: Int = 0
    @Published var feedback: String?

    var filteredItems: [CommandPaletteItem] {
        CommandPaletteEngine.filter(items: allItems, query: query)
    }

    func moveSelection(by delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { selectedIndex = 0; return }
        selectedIndex = min(max(0, selectedIndex + delta), count - 1)
    }

    var selectedItem: CommandPaletteItem? {
        let items = filteredItems
        guard selectedIndex >= 0, selectedIndex < items.count else { return items.first }
        return items[selectedIndex]
    }
}
