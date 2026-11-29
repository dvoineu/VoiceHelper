import AppKit
import Combine
import ServiceManagement

enum FeatureFlags {
    static var appProfiles = false
    static var dictionary = false
    static var updates = true
    static var supportReport = false
}

enum InterfaceLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = ""
    case ru = "ru"
    case en = "en"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "System default")
        case .ru: return "Русский"
        case .en: return "English"
        }
    }

    static func current(defaults: UserDefaults = .standard) -> Self {
        if let stored = defaults.string(forKey: "interfaceLanguage"), let value = Self(rawValue: stored) {
            return value
        }
        if let list = defaults.stringArray(forKey: "AppleLanguages"), list.count == 1,
           let first = list.first, let value = Self(rawValue: first), value != .system {
            return value
        }
        return .system
    }

    static func apply(_ language: Self, defaults: UserDefaults = .standard) {
        switch language {
        case .system:
            defaults.removeObject(forKey: "interfaceLanguage")
            defaults.removeObject(forKey: "AppleLanguages")
        case .ru, .en:
            defaults.set(language.rawValue, forKey: "interfaceLanguage")
            defaults.set([language.rawValue], forKey: "AppleLanguages")
        }
        defaults.synchronize()
    }
}

enum STTProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case local
    case openai
    case deepgram

    var id: String { rawValue }

    var label: String {
        switch self {
        case .local: return String(localized: "Local Whisper")
        case .openai: return String(localized: "OpenAI-compatible API")
        case .deepgram: return String(localized: "Deepgram (streaming)")
        }
    }

    var shortLabel: String {
        switch self {
        case .local: return String(localized: "Local Whisper")
        case .openai: return String(localized: "OpenAI API")
        case .deepgram: return "Deepgram"
        }
    }

    static var cardOrder: [STTProvider] { [.local, .openai, .deepgram] }

    var cardTitle: String {
        switch self {
        case .local: return String(localized: "On this Mac")
        case .deepgram: return "Deepgram"
        case .openai: return String(localized: "OpenAI-compatible API")
        }
    }

    var cardSubtitle: String {
        switch self {
        case .local: return String(localized: "Offline models")
        case .deepgram: return String(localized: "Streaming")
        case .openai: return String(localized: "Cloud API")
        }
    }

    var cardDetail: String {
        switch self {
        case .local: return String(localized: "Works without internet. Audio never leaves this Mac.")
        case .deepgram: return String(localized: "Recognizes while you speak. Requires an API key.")
        case .openai: return String(localized: "Transcribes after you stop. Requires an API key.")
        }
    }
}

enum KeyCheck: Equatable, Sendable {
    case idle
    case checking
    case ok(model: String, at: Date)
    case rejected(code: Int)
    case offline(host: String)
}

enum ProviderProbe {
    static func check(
        provider: STTProvider,
        key: String,
        baseURL: String = "https://api.openai.com/v1",
        model: String,
        session: URLSession = .shared,
        now: Date = Date()
    ) async -> KeyCheck {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, provider != .local else { return .idle }

        let endpointURL: URL?
        let authValue: String
        let fallbackHost: String
        switch provider {
        case .local:
            return .idle
        case .deepgram:
            endpointURL = URL(string: "https://api.deepgram.com/v1/projects")
            authValue = "Token \(trimmedKey)"
            fallbackHost = "api.deepgram.com"
        case .openai:
            let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            endpointURL = URL(string: "\(base)/models")
            authValue = "Bearer \(trimmedKey)"
            fallbackHost = URL(string: base)?.host ?? base
        }

        guard let url = endpointURL, provider == .deepgram || isProbeableBaseURL(baseURL),
              let host = url.host, !host.isEmpty else {
            return .offline(host: fallbackHost)
        }

        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "GET"
        request.setValue(authValue, forHTTPHeaderField: "Authorization")

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .offline(host: host)
            }
            if (200..<300).contains(http.statusCode) {
                let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
                return .ok(model: trimmedModel.isEmpty ? provider.shortLabel : trimmedModel, at: now)
            }
            return .rejected(code: http.statusCode)
        } catch {
            return .offline(host: host)
        }
    }

    /// The key goes only to a complete https address; plain http is allowed
    /// for a server on this Mac.
    static func isProbeableBaseURL(_ baseURL: String) -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else { return false }
        let isLoopback = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
        switch scheme {
        case "https":
            return isLoopback || (host.contains(".") && !host.hasSuffix(".") && !host.hasPrefix("."))
        case "http":
            return isLoopback
        default:
            return false
        }
    }
}

struct LanguageChoice: Identifiable, Hashable {
    let code: String
    let name: String
    var id: String { code }

    static var all: [LanguageChoice] {
        [
            .init(code: "auto", name: String(localized: "Auto-detect")),
            .init(code: "ru", name: String(localized: "Russian")),
            .init(code: "en", name: String(localized: "English")),
            .init(code: "uk", name: String(localized: "Ukrainian")),
            .init(code: "de", name: String(localized: "German")),
            .init(code: "fr", name: String(localized: "French")),
            .init(code: "es", name: String(localized: "Spanish")),
            .init(code: "it", name: String(localized: "Italian")),
            .init(code: "pt", name: String(localized: "Portuguese")),
            .init(code: "pl", name: String(localized: "Polish")),
            .init(code: "tr", name: String(localized: "Turkish")),
            .init(code: "zh", name: String(localized: "Chinese")),
            .init(code: "ja", name: String(localized: "Japanese")),
            .init(code: "ko", name: String(localized: "Korean")),
            .init(code: "ar", name: String(localized: "Arabic")),
        ]
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    let dictations: DictationLibrary
    let audioDevices: AudioDeviceManager
    private let manageAudioInput: Bool
    private var isAudioCaptureActive = false
    @Published private(set) var isTestingMicrophone = false
    @Published private(set) var microphoneTestLevel: Float = 0
    @Published private(set) var microphoneTestMessage = ""
    @Published private(set) var microphoneVerdict: MicLevelVerdict = .quiet
    private var microphoneTracker = MicLevelTracker()
    private var microphoneTestID: UUID?
    private var microphoneTestWork: Task<Void, Never>?
    enum SettingsTab: String, CaseIterable, Hashable, Identifiable, Sendable {
        case general, microphone, recognition, insertion, apps, dictionary, history, shortcuts
        var id: String { rawValue }

        static func migrated(stored: String?) -> Self {
            guard let stored, let tab = Self(rawValue: stored), visible.contains(tab) else { return .general }
            return tab
        }
    }
    @Published var settingsTab: SettingsTab = .general {
        didSet { persist(settingsTab.rawValue, "settingsTab") }
    }

    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
        case inserting
    }

    // MARK: Published state

    @Published var phase: Phase = .idle {
        didSet {
            if phase != oldValue { phaseChangedAt = Date() }
            if phase != .recording { autoStop = nil; if autoStopProgress != nil { autoStopProgress = nil } }
            syncCancelHotkey()
        }
    }
    private(set) var phaseChangedAt = Date()
    /// Latest input level; the overlay draws from `levels`, so this is not published.
    var level: Float = 0
    let levels = LevelHistory()
    @Published var interimText: String = ""
    /// Result shown under the overlay after a dictation ends. One value replaces the
    /// old message-plus-flag pair, so a success can never carry an error style.
    /// A refused insertion with the recognized text kept for Paste Here / Copy.
    struct NeedsAction: Equatable {
        var reason: InsertionReason
        var text: String
        var partial = false

        var title: String { partial ? String(localized: "Partly inserted") : String(localized: "Not inserted") }
        /// The one-line reason under the title.
        var detail: String { reason.shortMessage }
        var warning: String? {
            partial ? String(localized: "Some text may already be in the field. Check it before pasting to avoid duplicates.") : nil
        }
        var opensAccessibilitySettings: Bool { reason == .permissionDenied && !partial }

        init(reason: InsertionReason, text: String, partial: Bool = false) {
            self.reason = reason; self.text = text; self.partial = partial
        }
        init?(_ outcome: InsertionOutcome, text: String) {
            guard outcome.isFailure, let reason = outcome.reason else { return nil }
            self.init(reason: reason, text: text, partial: outcome.typingProgress != nil)
        }
    }

    struct Problem: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case noSpeech(microphone: String, quiet: Bool)
            case microphoneDenied
            case modelDownloading(progress: Double, model: String)
            case modelMissing(model: String)
        }

        var kind: Kind

        /// Setup problems wait for the user (amber); a download in progress is
        /// informational (accent). Red stays for real failures.
        var tone: Tone {
            switch kind {
            case .noSpeech, .microphoneDenied, .modelMissing: return .attention
            case .modelDownloading: return .accent
            }
        }

        var symbol: String {
            switch kind {
            case .noSpeech: return "mic.fill"
            case .microphoneDenied: return "mic.slash.fill"
            case .modelDownloading: return "arrow.down.circle.fill"
            case .modelMissing: return "exclamationmark.triangle.fill"
            }
        }

        var isModelDownloading: Bool {
            if case .modelDownloading = kind { return true }
            return false
        }

        var title: String {
            switch kind {
            case .noSpeech(_, let quiet):
                return quiet ? String(localized: "Sound is too quiet") : String(localized: "No speech detected")
            case .microphoneDenied:
                return String(localized: "Microphone access is not allowed")
            case .modelDownloading(_, let model):
                return String(localized: "Downloading model \(model)")
            case .modelMissing(let model):
                return String(localized: "Model \(model) is not downloaded")
            }
        }

        var detail: String {
            switch kind {
            case .noSpeech(let microphone, _):
                return String(localized: "Input: \(microphone)")
            case .microphoneDenied:
                return String(localized: "Allow access so Frazia can hear you.")
            case .modelDownloading:
                return String(localized: "Your recording is saved and will be recognized when the download finishes.")
            case .modelMissing:
                return String(localized: "Download the model or switch to a cloud engine.")
            }
        }
    }

    enum HUDResult: Equatable {
        case none
        case inserted(words: Int, submitted: Bool = false)
        case copied(noField: Bool)
        case notice(String)
        case failure(String)
        case needsAction(NeedsAction)
        case problem(Problem)

        static var copied: Self { .copied(noField: false) }

        var isFailure: Bool {
            switch self {
            case .failure, .problem: return true
            default: return false
            }
        }
        var needsAction: NeedsAction? { if case .needsAction(let value) = self { return value }; return nil }
        var problem: Problem? { if case .problem(let value) = self { return value }; return nil }
        /// Results that wait for the user keep Esc registered so it can close them.
        var dismissibleByEscape: Bool { isFailure || needsAction != nil || problem != nil }
        var message: String {
            switch self {
            case .none: return ""
            case .inserted(let words, let submitted):
                return submitted ? String(localized: "Inserted and sent") : String(localized: "Inserted · \(words) words")
            case .copied(let noField):
                return noField ? String(localized: "Copied · ⌘V to paste") : String(localized: "Copied")
            case .notice(let message), .failure(let message): return message
            case .needsAction(let action): return action.title
            case .problem(let problem): return problem.title
            }
        }
        /// How long the result stays; nil keeps it until it is dismissed.
        var displayDuration: TimeInterval? {
            switch self {
            case .none, .needsAction, .problem: return nil
            case .inserted: return 0.9
            case .copied(let noField): return noField ? 2.0 : 0.9
            case .notice: return 2.5
            case .failure: return 6
            }
        }
    }
    @Published var hudResult: HUDResult = .none { didSet { syncCancelHotkey() } }
    var onboardingTrial: OnboardingTrial?
    var hudMessage: String { hudResult.message }
    var hudIsError: Bool { hudResult.isFailure }
    @Published var recordingStartedAt = Date()

    // MARK: Settings (persisted)

    @Published var provider: STTProvider = .local {
        didSet {
            persist(provider.rawValue, "provider")
            keyCheckWork?.cancel()
            keyCheck = .idle
        }
    }
    @Published var languageCode: String = "auto" { didSet { persist(languageCode, "language") } }
    @Published var insertMethod: TextInjector.Method = .paste { didSet { persist(insertMethod.rawValue, "insertMethod") } }
    @Published var restoreClipboard = true { didSet { persist(restoreClipboard, "restoreClipboard") } }
    @Published var verifyInsertedText = false {
        didSet { persist(verifyInsertedText, "verifyInsertedText"); if !verifyInsertedText { verificationLease?.cancel() } }
    }
    @Published var overlayMode: OverlayMode = .nearText { didSet { persist(overlayMode.rawValue, "overlayMode") } }
    /// Replaces the separate "Verify inserted text" switch: Strict verifies,
    /// Balanced is the previous default, Fast skips the target re-check while
    /// the same app stays in front.
    @Published var insertionReliability: InsertionReliability = .balanced {
        didSet {
            persist(insertionReliability.rawValue, "insertionReliability")
            if verifyInsertedText != insertionReliability.verifies { verifyInsertedText = insertionReliability.verifies }
        }
    }
    @Published var playSounds = false { didSet { persist(playSounds, "playSounds") } }
    /// Holding the submit modifier (⇧, or ⌃ when the shortcut uses ⇧) while
    /// stopping presses Return after a successful insertion.
    @Published var submitWithModifier = true { didSet { persist(submitWithModifier, "submitWithModifier") } }
    /// "New line", "new paragraph" and a final "send it" (ru and en).
    @Published var voiceCommandsEnabled = true { didSet { persist(voiceCommandsEnabled, "voiceCommands") } }
    /// Stop after a pause; toggle recordings only, never while a key is held.
    @Published var autoStopDelay: AutoStopDelay = .off { didSet { persist(autoStopDelay.rawValue, "autoStopAfterSilence") } }
    /// Remaining part of the auto-stop countdown (1 → 0) for the overlay.
    @Published private(set) var autoStopProgress: Double?
    private var autoStop: SilenceAutoStop?
    private var startedByPushToTalk = false
    /// True while recording and the submit modifier is held: the overlay shows "↩ send".
    @Published private(set) var submitArmed = false
    private var submitPoll: Timer?
    private let modifierFlags: () -> CGEventFlags
    private let pressReturn: @MainActor (pid_t) -> Void
    @Published var launchAtLogin = false { didSet { persist(launchAtLogin, "launchAtLogin"); applyLoginItem() } }

    @Published var toggleHotkey: Hotkey? = Hotkey.toggleDefault {
        didSet { persistHotkey(toggleHotkey, "toggleHotkey"); reregisterHotkeys() }
    }
    @Published var pushToTalkHotkey: Hotkey? = nil {
        didSet { persistHotkey(pushToTalkHotkey, "pttHotkey"); reregisterHotkeys() }
    }
    @Published var hotkeyMode: HotkeyMode = .pressAndHold {
        didSet { persist(hotkeyMode.rawValue, "hotkeyMode"); pressAndHold.reset(); reregisterHotkeys() }
    }
    private var pressAndHold = PressAndHold()
    /// Short hint under the recording capsule ("Release to insert", "Press ⌥Space to stop").
    @Published private(set) var recordingHint = ""
    /// The input the last recording used, for failure messages and the HUD.
    private(set) var lastUsedInput: AudioInputDevice?
    /// Shown for the first second of a recording when the input is worth naming.
    private(set) var microphoneNotice = ""
    @Published var pasteLastHotkey: Hotkey? = Hotkey.pasteLastDefault {
        didSet {
            persistHotkey(pasteLastHotkey, "pasteLastHotkey")
            if !suppressPersist, systemIntegration { UserDefaults.standard.set(true, forKey: "pasteLastHotkey.configured") }
            pasteLastHotkeyNeedsChoice = false
            reregisterHotkeys()
        }
    }
    /// ⌥⇧V was taken by another Frazia shortcut when the feature arrived.
    @Published private(set) var pasteLastHotkeyNeedsChoice = false
    /// Name and bundle ID of the app that was frontmost when dictation started.
    private var targetApp: TargetApp?

    @Published var localModelID: String = "base" { didSet { persist(localModelID, "localModelID") } }
    @Published var vadTrimSilenceEnabled: Bool = true { didSet { persist(vadTrimSilenceEnabled, "vadTrimSilenceEnabled") } }
    @Published var textCleanupMode: TextCleanupMode = .off { didSet { persist(textCleanupMode.rawValue, "textCleanupMode") } }
    @Published var cleanupModelID: String = "qwen3.5-4b-4bit" { didSet { persist(cleanupModelID, "cleanupModelID") } }
    @Published var customWords: String = "" { didSet { persist(customWords, "customWords") } }
    @Published var crossCheckEnabled: Bool = false { didSet { persist(crossCheckEnabled, "crossCheckEnabled") } }
    @Published var secondaryLocalModelID: String = "" { didSet { persist(secondaryLocalModelID, "secondaryLocalModelID") } }

    /// Model IDs currently required by the active local configuration.
    var activeLocalModelIDs: Set<String> {
        var ids: Set<String> = []
        if !localModelID.isEmpty { ids.insert(localModelID) }
        if textCleanupMode != .off {
            if !cleanupModelID.isEmpty { ids.insert(cleanupModelID) }
            if crossCheckEnabled, !secondaryLocalModelID.isEmpty {
                ids.insert(secondaryLocalModelID)
            }
        }
        return ids
    }

    func activeLocalPreset(
        hardware: MacHardware = .current,
        isDownloaded: ((String) -> Bool)? = nil
    ) -> LocalRecognitionPreset? {
        let check: (String) -> Bool = isDownloaded ?? { ModelStore.shared.isDownloaded($0) }
        return LocalRecognitionPreset.matching(
            provider: provider,
            localModelID: localModelID,
            secondaryLocalModelID: secondaryLocalModelID,
            cleanupModelID: cleanupModelID,
            cleanupMode: textCleanupMode,
            crossCheckEnabled: crossCheckEnabled,
            vadTrimSilenceEnabled: vadTrimSilenceEnabled,
            hardware: hardware,
            isDownloaded: check
        )
    }

    func applyLocalPreset(
        _ preset: LocalRecognitionPreset,
        hardware: MacHardware = .current,
        isDownloaded: ((String) -> Bool)? = nil
    ) {
        let check: (String) -> Bool = isDownloaded ?? { ModelStore.shared.isDownloaded($0) }
        let spec = preset.resolve(hardware: hardware, isDownloaded: check)
        guard spec.isSupported else { return }
        provider = .local
        localModelID = spec.primaryModelID
        if !spec.cleanupModelID.isEmpty {
            cleanupModelID = spec.cleanupModelID
        }
        textCleanupMode = spec.cleanupMode
        crossCheckEnabled = spec.crossCheckEnabled
        secondaryLocalModelID = spec.secondaryModelID
        vadTrimSilenceEnabled = spec.vadTrimSilenceEnabled
    }

    @Published var openAIBaseURL: String = "https://api.openai.com/v1" {
        didSet {
            persist(openAIBaseURL, "openAIBaseURL")
            if !suppressPersist, systemIntegration { scheduleKeyCheck() }
        }
    }
    @Published var openAIModel: String = "whisper-1" { didSet { persist(openAIModel, "openAIModel") } }
    @Published var deepgramModel: String = "nova-3" { didSet { persist(deepgramModel, "deepgramModel") } }

    @Published var openAIKey: String = "" {
        didSet {
            openAIKeyError = saveKey(openAIKey, key: "openai_api_key")
            if !suppressPersist, systemIntegration { scheduleKeyCheck() }
        }
    }
    @Published var deepgramKey: String = "" {
        didSet {
            deepgramKeyError = saveKey(deepgramKey, key: "deepgram_api_key")
            if !suppressPersist, systemIntegration { scheduleKeyCheck() }
        }
    }
    @Published var keyCheck: KeyCheck = .idle
    private var keyCheckWork: Task<Void, Never>?

    // MARK: Internals

    private let recorder: any AudioRecording
    private let requestMicrophone: () async -> Bool
    private let systemIntegration: Bool
    typealias Recognition = @MainActor (AudioRecorder.Recording, TranscriptionConfig) async throws -> String
    private let recognize: Recognition?
    private let processText: @MainActor (String) async throws -> String
    private let modelStore: ModelStore
    private let localPipelineDependencies: LocalTranscriptionPipeline.Dependencies
    private let assessSpeech: @MainActor ([Float]) async throws -> SpeechAssessment
    typealias Insertion = @MainActor (String, TextInjector.Method, Bool, InsertionDestination, Bool) async throws -> InsertionOutcome
    private let insertText: Insertion?
    private let insertionClient: InsertionClient?
    private var verificationLease: SessionLease?
    private var insertionLease: SessionLease?
    private var typingProgress: TypingProgress?
    private let captureInsertionTarget: @MainActor () async -> InsertionDestination
    private let requestAccessibilitySettings: @MainActor () -> Void
    private var insertionTarget: InsertionDestination = .manual(.unknownTarget)
    private let makeStream: (DeepgramStream.Config) -> DeepgramStream
    private var hudWork: Task<Void, Never>?
    private var sessionID: UUID?
    private var savedSessionID: UUID?
    private var analyticsFinishedOperation: UUID?
    private var recoveryLease: SessionLease?
    private var stoppedRecording: AudioRecorder.Recording?
    private var activeConfig: TranscriptionConfig?
    private var finishWork: Task<Void, Never>?
    private var isShuttingDown = false
    @Published var shortcutError: String?
    @Published var shortcutConflicts: [ShortcutAction: ShortcutConflict] = [:]
    @Published var openAIKeyError: String?

    private struct PendingModelSession {
        let id: UUID
        let recording: AudioRecorder.Recording
        let config: TranscriptionConfig
        let lease: SessionLease?
        let method: TextInjector.Method
        let restore: Bool
        let target: InsertionDestination
        let verify: Bool
        let submit: Bool
    }
    private var pendingModelSession: PendingModelSession?
    /// Test hook for simulating an in-progress local model download.
    var simulatedDownloadingModel: (id: String, progress: Double)?

    func downloadingProgress(for modelID: String) -> Double? {
        if let sim = simulatedDownloadingModel, sim.id == modelID {
            return sim.progress
        }
        if systemIntegration,
           let row = ModelStore.shared.rows.first(where: { $0.model.id == modelID }),
           row.isDownloading {
            return row.progress
        }
        return nil
    }

    func conflict(for action: ShortcutAction) -> ShortcutConflict? {
        shortcutConflicts[action]
    }
    @Published var deepgramKeyError: String?
    private var deepgram: DeepgramStream?
    private var startWork: Task<Void, Never>?
    private var suppressPersist = true
    private var cancellables = Set<AnyCancellable>()

    init(recorder: any AudioRecording = AudioRecorder(),
         requestMicrophone: @escaping () async -> Bool = { await Permissions.requestMicrophone() },
         systemIntegration: Bool = true,
         recognize: Recognition? = nil,
         processText: @escaping @MainActor (String) async throws -> String = { $0 },
         insertText: Insertion? = nil,
         insertionClient: InsertionClient? = nil,
         captureInsertionTarget: (@MainActor () async -> InsertionDestination)? = nil,
         makeStream: @escaping (DeepgramStream.Config) -> DeepgramStream = { DeepgramStream(config: $0) },
         audioDevices: AudioDeviceManager? = nil,
         sessionStore: SessionStore? = nil,
         modelStore: ModelStore? = nil,
         localPipelineDependencies: LocalTranscriptionPipeline.Dependencies? = nil,
         assessSpeech: (@MainActor ([Float]) async throws -> SpeechAssessment)? = nil,
         modifierFlags: (() -> CGEventFlags)? = nil,
         pressReturn: (@MainActor (pid_t) -> Void)? = nil,
         requestAccessibilitySettings: (@MainActor () -> Void)? = nil) {
        self.modifierFlags = modifierFlags ?? (systemIntegration ? { CGEventSource.flagsState(.combinedSessionState) } : { [] })
        self.pressReturn = pressReturn ?? (systemIntegration ? { pid in SubmitKey.postReturn(to: pid) } : { _ in })
        self.requestAccessibilitySettings = requestAccessibilitySettings ?? (systemIntegration ? {
            Permissions.promptForAccessibility()
            Permissions.openSystemSettings(.accessibility)
        } : {})
        self.recorder = recorder
        self.requestMicrophone = requestMicrophone
        self.systemIntegration = systemIntegration
        self.manageAudioInput = systemIntegration || audioDevices != nil
        self.audioDevices = audioDevices ?? (systemIntegration ? AudioDeviceManager() : AudioDeviceManager(monitor: false, persistSelection: false, inventory: { .init() }))
        self.recognize = recognize
        self.processText = processText
        self.modelStore = modelStore ?? .shared
        self.localPipelineDependencies = localPipelineDependencies ?? .live
        self.assessSpeech = assessSpeech ?? { try await SpeechDetector.shared.assess($0) }
        self.insertText = insertText
        self.insertionClient = insertionClient
        self.captureInsertionTarget = captureInsertionTarget ?? (systemIntegration ? { await TextInjector.captureTarget() } : { .manual(.unknownTarget) })
        self.makeStream = makeStream
        let policy = DictationRetention(rawValue: UserDefaults.standard.string(forKey: "dictationRetention") ?? "off") ?? .off
        dictations = DictationLibrary(store: sessionStore ?? (systemIntegration ? .standard(retention: policy) : nil), persistSettings: systemIntegration)
        if systemIntegration { load() }
        else { overlayMode = .hidden; hotkeyMode = .toggleOnly }

        suppressPersist = false
        self.audioDevices.onInterruption = { [weak self] reason in self?.audioInterrupted(reason) }
        self.audioDevices.acceptsInitialConfiguration = { [weak self] in self?.recorder.canAcceptInitialConfiguration == true }

        guard systemIntegration else { return }

        // Keep the floating overlay in sync with dictation state.
        Publishers.CombineLatest3($phase, $hudResult, $interimText)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in
                guard let self else { return }
                if self.isHUDVisible && self.overlayMode != .hidden {
                    HUDPanel.shared.show()
                } else {
                    HUDPanel.shared.hide()
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest($phase, $hudResult)
            .map { phase, result in Self.announcement(phase: phase, result: result) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in
                guard let self, self.overlayMode != .hidden else { return }
                HUDPanel.shared.announce(text)
            }
            .store(in: &cancellables)

        $overlayMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                if mode == .hidden { HUDPanel.shared.hide() }
                else if self?.isHUDVisible == true { HUDPanel.shared.show() }
            }
            .store(in: &cancellables)

        let hotkeys = HotkeyManager.shared
        hotkeys.onTogglePressed = { [weak self] in self?.handleTogglePressed() }
        hotkeys.onToggleReleased = { [weak self] in self?.handleToggleReleased() }
        hotkeys.onPTTPressed = { [weak self] in self?.handlePTTPressed() }
        hotkeys.onPTTReleased = { [weak self] in self?.handlePTTReleased() }
        hotkeys.onEscPressed = { [weak self] in self?.cancelDictation() }
        hotkeys.onPasteLastPressed = { [weak self] in self?.pasteLastDictation() }
        reregisterHotkeys()

        let previousDownloadEnded = ModelStore.shared.onDownloadEnded
        ModelStore.shared.onDownloadEnded = { [weak self] modelID, completed in
            previousDownloadEnded?(modelID, completed)
            self?.handleModelDownloadEnded(modelID: modelID, completed: completed)
        }
    }

    // MARK: - Key Probe & Microphone

    func scheduleKeyCheck() {
        keyCheckWork?.cancel()
        keyCheck = .idle
        let activeProvider = provider
        let key = activeProvider == .deepgram ? deepgramKey : openAIKey
        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || activeProvider == .local {
            keyCheck = .idle
            return
        }
        // Never send the key to a half-typed server address.
        if activeProvider == .openai, !ProviderProbe.isProbeableBaseURL(openAIBaseURL) {
            keyCheck = .idle
            return
        }
        keyCheckWork = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await self?.checkKey()
        }
    }

    /// The Check button calls this directly; it must not cancel `keyCheckWork`,
    /// because the debounced check runs inside that very task.
    func checkKey(session: URLSession = .shared) async {
        let activeProvider = provider
        guard activeProvider != .local else {
            keyCheck = .idle
            return
        }
        let key = activeProvider == .deepgram ? deepgramKey : openAIKey
        let model = activeProvider == .deepgram ? deepgramModel : openAIModel
        let baseURL = openAIBaseURL
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            keyCheck = .idle
            return
        }
        keyCheck = .checking
        let result = await ProviderProbe.check(
            provider: activeProvider,
            key: key,
            baseURL: baseURL,
            model: model,
            session: session
        )
        let currentKey = provider == .deepgram ? deepgramKey : openAIKey
        if !Task.isCancelled, provider == activeProvider, currentKey == key, openAIBaseURL == baseURL {
            keyCheck = result
        }
    }

    func startMicrophoneMonitor() {
        startMicrophoneCapture(duration: nil)
    }

    func startMicrophoneTest() {
        startMicrophoneCapture(duration: 5)
    }

    private func startMicrophoneCapture(duration: TimeInterval?) {
        guard phase == .idle, !isTestingMicrophone, !isShuttingDown else { return }
        let id = UUID()
        let now = Date()
        microphoneTestID = id; isTestingMicrophone = true; microphoneTestLevel = 0
        microphoneTracker = MicLevelTracker(startedAt: now)
        microphoneVerdict = .quiet
        microphoneTestMessage = duration == nil ? "" : String(localized: "Speak to check the input level. Audio is discarded after five seconds.")
        microphoneTestWork = Task { [weak self] in
            guard let self else { return }
            do {
                let granted = await requestMicrophone()
                try Task.checkCancellation()
                guard microphoneTestID == id else { return }
                guard granted else { throw AudioRecorder.RecorderError.startFailed(String(localized: "Microphone access is denied. Enable it in System Settings → Privacy → Microphone.")) }
                let selectedDevice = try await audioDevices.beginUseAsync()
                try Task.checkCancellation()
                guard microphoneTestID == id else { return }
                recorder.inputDeviceID = selectedDevice.id
                recorder.onChunk = nil
                recorder.onLevel = { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.microphoneTestID == id else { return }
                        let timestamp = Date()
                        self.microphoneTestLevel = value
                        self.microphoneTracker.push(value, at: timestamp)
                        let next = self.microphoneTracker.verdict(at: timestamp)
                        if next != self.microphoneVerdict { self.microphoneVerdict = next }
                    }
                }
                recorder.onInterruption = { [weak self] reason in
                    Task { @MainActor [weak self] in
                        guard self?.microphoneTestID == id else { return }
                        self?.audioInterrupted(reason)
                    }
                }
                try await recorder.startAsync()
                try Task.checkCancellation()
                guard microphoneTestID == id else { return }
                if let duration {
                    try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                    guard microphoneTestID == id else { return }
                    stopMicrophoneTest()
                    microphoneTestMessage = String(localized: "Microphone test finished. Audio discarded.")
                } else {
                    while !Task.isCancelled, microphoneTestID == id {
                        try await Task.sleep(nanoseconds: 250_000_000)
                        guard microphoneTestID == id else { return }
                        let next = microphoneTracker.verdict(at: Date())
                        if next != microphoneVerdict { microphoneVerdict = next }
                    }
                }
            } catch is CancellationError { }
            catch {
                guard microphoneTestID == id else { return }
                stopMicrophoneTest(); microphoneTestMessage = error.localizedDescription
            }
        }
    }

    func stopMicrophoneTest() {
        guard isTestingMicrophone else { return }
        microphoneTestID = nil; isTestingMicrophone = false
        microphoneTestWork?.cancel(); microphoneTestWork = nil
        recorder.cancel(); recorder.onLevel = nil; recorder.onChunk = nil; recorder.onInterruption = nil
        audioDevices.endUse(); microphoneTestLevel = 0
        microphoneVerdict = .quiet
        microphoneTestMessage = String(localized: "Microphone test stopped. Audio discarded.")
    }

    /// Menu and window buttons: a plain start/stop, independent of key gestures.
    func toggleDictation() {
        switch phase {
        case .idle: startDictation()
        case .recording: finishDictation()
        case .transcribing, .inserting: break
        }
    }

    func handleTogglePressed() {
        if hotkeyMode == .pressAndHold {
            switch pressAndHold.press(at: Date(), idle: phase == .idle, recording: phase == .recording) {
            case .start: startDictation()
            case .stop: finishDictation(submit: submitRequested(stoppedWith: toggleHotkey))
            case .none: break
            }
            return
        }
        switch phase {
        case .idle:
            startDictation()
        case .recording:
            finishDictation(submit: submitRequested(stoppedWith: toggleHotkey))
        case .transcribing, .inserting:
            break
        }
    }

    /// Read at the moment of the stop event, never later.
    private func submitRequested(stoppedWith hotkey: Hotkey?) -> Bool {
        submitWithModifier && SubmitKey.isHeld(modifierFlags(), stoppingWith: hotkey)
    }

    /// 10 Hz while recording: the "↩ send" and hold/tap hints.
    private func startSubmitPolling(stopKey: Hotkey?) {
        submitPoll?.invalidate(); submitArmed = false
        recordingHint = computeRecordingHint(at: Date())
        guard systemIntegration else { return }
        submitPoll = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.phase == .recording else {
                    self.submitPoll?.invalidate(); self.submitPoll = nil; self.submitArmed = false; self.recordingHint = ""; return
                }
                let armed = self.submitWithModifier && SubmitKey.isHeld(self.modifierFlags(), stoppingWith: stopKey)
                if armed != self.submitArmed { self.submitArmed = armed }
                let hint = self.computeRecordingHint(at: Date())
                if hint != self.recordingHint { self.recordingHint = hint }
            }
        }
    }

    var recordingHintShowsKeyCap: Bool {
        guard let key = toggleHotkey, !recordingHint.isEmpty else { return false }
        return recordingHint == String(localized: "Press \(key.display) to stop")
    }

    private func computeRecordingHint(at now: Date) -> String {
        if !microphoneNotice.isEmpty, now.timeIntervalSince(recordingStartedAt) < 1 { return microphoneNotice }
        if hotkeyMode == .pressAndHold, pressAndHold.isHolding(at: now) { return String(localized: "Release to insert") }
        // The stop hint is shown only for the first seconds of a recording.
        guard now.timeIntervalSince(recordingStartedAt) < 2.5, !pressAndHold.keyDown, let key = toggleHotkey else { return "" }
        return String(localized: "Press \(key.display) to stop")
    }

    func handleToggleReleased() {
        guard hotkeyMode == .pressAndHold else { return }
        if pressAndHold.release(at: Date(), recording: phase == .recording) == .stop {
            finishDictation(submit: submitRequested(stoppedWith: toggleHotkey))
        }
    }

    func handlePTTPressed() {
        guard phase == .idle else { return }
        startDictation()
        startedByPushToTalk = true; autoStop = nil
    }

    func handlePTTReleased() {
        if phase == .recording { finishDictation(submit: submitRequested(stoppedWith: pushToTalkHotkey)) }
    }

    // MARK: - Dictation lifecycle

    func startDictation() {
        guard phase == .idle, !isShuttingDown else { return }
        stopMicrophoneTest()
        isAudioCaptureActive = true
        let id = UUID()
        onboardingTrial?.begin(recording: id)
        hudWork?.cancel()
        sessionID = id
        savedSessionID = id
        recoveryLease = SessionLease()
        stoppedRecording = nil
        activeConfig = transcriptionConfig
        let selectedProvider = provider
        let selectedLanguage = languageCode
        let selectedModel = localModelID
        let streamConfig = DeepgramStream.Config(apiKey: deepgramKey, model: deepgramModel, language: selectedLanguage,
            baseURL: UserDefaults.standard.string(forKey: "deepgramBaseURL"))
        log("recording started (provider: \(provider.rawValue))")
        let overlay = overlayMode
        if systemIntegration { HUDPanel.shared.beginSession(mode: overlay) }
        targetApp = systemIntegration ? Self.frontmostApp() : nil
        if systemIntegration, playSounds { NSSound(named: "Tink")?.play() }
        phase = .recording
        startSubmitPolling(stopKey: toggleHotkey)
        recordingStartedAt = Date()
        startedByPushToTalk = false
        autoStop = autoStopDelay == .off ? nil : SilenceAutoStop(silence: autoStopDelay.rawValue)
        level = 0
        levels.reset()
        interimText = ""
        hudResult = .none

        startWork = Task { [self] in
            log("start task begin")
            // Target capture may walk an app's AX tree or place the caret
            // (Electron recovery); it must never delay the microphone, or the
            // first words are lost. Insertion waits for it via this task.
            let capture = captureInsertionTarget
            let targetCapture = Task { @MainActor in
                let destination = await capture()
                if self.systemIntegration, overlay == .nearText, self.sessionID == id {
                    await self.placeOverlay(near: destination, session: id)
                }
                return destination
            }
            do {
                let micGranted = await requestMicrophone()
                guard !Task.isCancelled, sessionID == id else { return }
                log("microphone access: \(micGranted ? "granted" : "denied")")
                guard micGranted else {
                    fail(
                        String(localized: "Microphone access is denied. Enable it in System Settings → Privacy → Microphone."),
                        problem: .init(kind: .microphoneDenied)
                    )
                    return
                }

                if selectedProvider == .local, systemIntegration {
                    if let modelPath = ModelStore.shared.modelPath(for: selectedModel) {
                        log("model ready: \(modelPath)")
                    } else if downloadingProgress(for: selectedModel) == nil {
                        fail(
                            String(localized: "Whisper model is not downloaded yet — open Settings → Recognition."),
                            problem: .init(kind: .modelMissing(model: selectedModel))
                        )
                        return
                    }
                }

                try await dictations.begin(id, config: savedConfig(for: activeConfig ?? transcriptionConfig))
                guard !Task.isCancelled, sessionID == id else { targetCapture.cancel(); dictations.discardRecording(id); return }
                if let targetApp { await dictations.setTargetApp(id, app: targetApp) }

                if manageAudioInput {
                    let input = try await audioDevices.beginUseAsync()
                    guard !Task.isCancelled, sessionID == id else {
                        if sessionID == id {
                            audioDevices.endUse()
                            dictations.discardRecording(id)
                        }
                        targetCapture.cancel()
                        return
                    }
                    let substituted = audioDevices.autoSubstituted
                    recorder.inputDeviceID = input.id
                    microphoneNotice = Self.microphoneNotice(input: input, previous: lastUsedInput, substituted: substituted) ?? ""
                    lastUsedInput = input
                }

                recorder.onLevel = { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.sessionID == id else { return }
                        self.level = value
                        self.levels.push(value)
                        self.feedAutoStop(value)
                    }
                }
                recorder.onInterruption = { [weak self] reason in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionID == id else { return }
                        self.audioInterrupted(reason)
                    }
                }

                if selectedProvider == .deepgram {
                    let stream = makeStream(streamConfig)
                    stream.onFailure = { [weak self] error in
                        Task { @MainActor in
                            guard let self, self.sessionID == id else { return }
                            self.fail(error.localizedDescription, code: DictationLibrary.failureCode(error))
                        }
                    }
                    stream.onInterim = { [weak self] text in
                        Task { @MainActor in
                            guard let self, self.sessionID == id else { return }
                            self.interimText = text
                        }
                    }
                    try stream.connect()
                    deepgram = stream
                } else {
                    deepgram = nil
                }
                let stream = deepgram
                let journal = dictations.store
                recorder.onChunk = { [weak self, stream] chunk in
                    stream?.send(chunk)
                    journal?.appendPCM(chunk, to: id, onFailure: { message in
                        Task { @MainActor in
                            guard let self, self.sessionID == id else { return }
                            self.dictations.warning = message
                        }
                    })
                }

                try await recorder.startAsync()
                guard !Task.isCancelled, sessionID == id else {
                    if sessionID == id {
                        recorder.cancel()
                        audioDevices.endUse()
                        dictations.discardRecording(id)
                    }
                    targetCapture.cancel()
                    return
                }
                log("audio engine running")
                let destination = await targetCapture.value
                guard !Task.isCancelled, sessionID == id else { return }
                insertionTarget = destination
            } catch is CancellationError {
                targetCapture.cancel()
            } catch {
                targetCapture.cancel()
                log("start failed: \(error.localizedDescription)")
                guard sessionID == id, !Task.isCancelled else { return }
                fail(error.localizedDescription, code: DictationLibrary.failureCode(error))
            }
        }
    }

    func finishDictation(submit: Bool = false) {
        guard phase == .recording, let id = sessionID else { return }
        submitPoll?.invalidate(); submitPoll = nil; submitArmed = false
        if systemIntegration, playSounds { NSSound(named: "Pop")?.play() }
        phase = .transcribing
        let pendingStart = startWork
        // Settings changes apply to the next recording, never to an in-flight job.
        let config = activeConfig ?? transcriptionConfig
        let insertion = insertMethod
        let restore = restoreClipboard
        let lease = recoveryLease
        let verify = verifyInsertedText

        finishWork = Task { [self] in
            // The recorder may still be starting (e.g. a pending mic-permission
            // dialog) — wait for it so we never stop an empty recording.
            await pendingStart?.value
            guard phase == .transcribing, sessionID == id, !Task.isCancelled else { return } // start failed and reset

            let recording = recorder.stop()
            isAudioCaptureActive = false
            audioDevices.endUse()
            stoppedRecording = recording
            log("recording stopped: \(recording.samples.count) samples, \(String(format: "%.1f", recording.duration))s")
            if let interruption = recording.interruption {
                fail(interruption.message + " " + String(localized: "Available audio is in Dictations. Use Recognize Again to recover it."), code: interruption.code, interrupted: true)
                return
            }

            do {
                try await dictations.finishAudio(id, recording: recording, lease: lease)
                try checkSession(id)
                stoppedRecording = nil
                if config.provider == .local, let progress = downloadingProgress(for: config.modelID) {
                    // Only one dictation waits for the model; an earlier one stays
                    // in History with its audio so it can be recognized from there.
                    if let earlier = pendingModelSession {
                        Task { await dictations.finish(earlier.id, insertionRequested: false, lease: earlier.lease) }
                    }
                    pendingModelSession = PendingModelSession(
                        id: id,
                        recording: recording,
                        config: config,
                        lease: lease,
                        method: insertion,
                        restore: restore,
                        target: insertionTarget,
                        verify: verify,
                        submit: submit
                    )
                    deepgram?.abort()
                    deepgram = nil
                    interimText = ""
                    level = 0
                    sessionID = nil
                    savedSessionID = nil
                    activeConfig = nil
                    phase = .idle
                    let problem = Problem(kind: .modelDownloading(progress: progress, model: config.modelID))
                    show(overlayMode == .hidden ? .failure(problem.title) : .problem(problem))
                    return
                }
                try await recognizeAndSave(recording, config: config, operation: id, saved: id,
                                           insert: true, method: insertion, restore: restore, target: insertionTarget, verify: verify,
                                           submit: submit)
            } catch is CancellationError {
                guard sessionID == id else { return }
                cancelDictation()
            } catch {
                guard sessionID == id, !Task.isCancelled else { return }
                var message = error.localizedDescription
                var problem: Problem?
                if let speech = error as? SpeechRecognitionFailure {
                    if let hint = Self.inputHint(lastUsedInput) { message += " " + hint }
                    let micName = lastUsedInput?.displayName ?? audioDevices.currentInput?.displayName ?? String(localized: "Default microphone")
                    problem = .init(kind: .noSpeech(microphone: micName, quiet: speech == .lowSignal))
                } else if case TranscriptionError.modelMissing(let missingID) = error {
                    problem = .init(kind: .modelMissing(model: missingID))
                }
                fail(message, code: DictationLibrary.failureCode(error, inserting: phase == .inserting), problem: problem)
            }
            guard sessionID == id else { return }
            deepgram?.abort()
            deepgram = nil
            interimText = ""
            level = 0
            sessionID = nil
            savedSessionID = nil
            activeConfig = nil
            phase = .idle
        }
    }

    func cancelDictation() {
        log("cancel requested (phase: \(phase))")
        pressAndHold.reset()
        switch phase {
        case .recording, .transcribing, .inserting:
            let stoppedTyping = stoppedTypingOutcome()
            if self === AppState.shared, let saved = savedSessionID, let operation = sessionID,
               analyticsFinishedOperation != operation {
                analyticsFinishedOperation = operation
                let trial = onboardingTrial?.contains(recording: saved) == true
                if phase == .inserting {
                    AnalyticsClient.shared.recordDictation(trial: trial, delivery: .interrupted)
                } else {
                    AnalyticsClient.shared.recordUnsuccessfulDictation(trial: trial, outcome: .cancelled)
                }
            }
            insertionLease?.cancel(); insertionLease = nil; typingProgress = nil
            verificationLease?.cancel(); verificationLease = nil
            recoveryLease?.cancel(); recoveryLease = nil
            if let saved = savedSessionID {
                if phase == .recording { dictations.discardRecording(saved) }
                else { dictations.failed(saved, recording: stoppedRecording, code: "cancelled", cancelled: true, insertionOutcome: stoppedTyping) }
            }
            let wasInserting = phase == .inserting
            sessionID = nil
            savedSessionID = nil
            stoppedRecording = nil
            activeConfig = nil
            startWork?.cancel()
            finishWork?.cancel()
            recorder.cancel()
            isAudioCaptureActive = false
            audioDevices.endUse()
            recorder.onChunk = nil
            recorder.onLevel = nil
            recorder.onInterruption = nil
            deepgram?.abort()
            deepgram = nil
            interimText = ""
            level = 0
            phase = .idle
            transient(stoppedTyping?.message ?? (wasInserting
                ? String(localized: "Dictation cancelled. Some text may already have been inserted.")
                : String(localized: "Dictation cancelled")))
        case .idle:
            if hudResult.dismissibleByEscape { dismissHUD() }
        }
    }

    func dismissHUD() {
        hudWork?.cancel()
        hudResult = .none
    }

    /// Esc is a global hotkey only while there is something to cancel or close.
    private func syncCancelHotkey() {
        guard systemIntegration, !isShuttingDown else { return }
        HotkeyManager.shared.setCancelEnabled(phase != .idle || hudResult.dismissibleByEscape)
    }

    nonisolated static func announcement(phase: Phase, result: HUDResult) -> String {
        if result != .none { return result.message }
        switch phase {
        case .recording: return String(localized: "Recording")
        case .transcribing: return String(localized: "Recognizing")
        case .inserting, .idle: return ""
        }
    }

    struct TranscriptionConfig {
        var provider: STTProvider
        var modelID: String
        let language: String
        let openAI: OpenAITranscriber.Config
        let deepgram: DeepgramStream.Config
    }

    private func savedConfig(for config: TranscriptionConfig) -> SavedRecognitionConfig {
        let model: String
        let endpoint: String?
        switch config.provider {
        case .local: model = config.modelID; endpoint = nil
        case .openai: model = config.openAI.model; endpoint = config.openAI.baseURL
        case .deepgram: model = config.deepgram.model; endpoint = config.deepgram.baseURL
        }
        return .init(provider: config.provider, model: model, language: config.language, endpoint: endpoint)
    }

    private func checkSession(_ id: UUID) throws {
        try Task.checkCancellation()
        guard sessionID == id, !isShuttingDown else { throw CancellationError() }
    }

    private func recognizeAndSave(_ recording: AudioRecorder.Recording, config: TranscriptionConfig,
                                  operation: UUID, saved: UUID, insert: Bool,
                                  method: TextInjector.Method = .paste, restore: Bool = true,
                                  target: InsertionDestination = .manual(.unknownTarget), verify: Bool = false,
                                  submit: Bool = false, startAttempt: Bool = true) async throws {
        try checkSession(operation)
        let lease = recoveryLease
        if startAttempt { try await dictations.recognizing(saved, lease: lease); try checkSession(operation) }
        let localConfig = localPipelineConfig(for: config)
        var preparedLocalAudio: PreparedLocalAudio?
        let result: SpeechRecognitionResult
        if let recognize {
            // The injected boundary replaces the complete recognition pipeline.
            // Common result validation still applies to fixtures and providers.
            let raw = try await recognize(recording, config)
            result = .init(text: SpeechRecognition.clean(raw, provider: config.provider), requiresReview: false)
        } else {
            let recognized = try await recognizeSpeech(
                recording,
                config: config,
                localConfig: localConfig,
                manualRetry: !startAttempt
            )
            result = recognized.result
            preparedLocalAudio = recognized.preparedLocalAudio
        }
        let raw = result.text
        try checkSession(operation)
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SpeechRecognitionFailure.empty }
        try await dictations.save(saved, raw: raw, text: raw, keepAudio: true, needsReview: result.requiresReview, lease: lease)
        try checkSession(operation)
        var text = try await processText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if recognize == nil {
            text = try await refineRecognizedText(
                text,
                preparedLocalAudio: preparedLocalAudio,
                config: config,
                localConfig: localConfig
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try checkSession(operation)
        var submit = submit
        if voiceCommandsEnabled {
            let commands = VoiceCommands.apply(text)
            text = commands.text.trimmingCharacters(in: .whitespaces)
            if commands.submit { submit = insert; log("voice command: send") }
        }
        try checkSession(operation)
        guard !text.isEmpty else { throw SpeechRecognitionFailure.empty }
        try await dictations.save(saved, raw: raw, text: text, keepAudio: result.requiresReview, needsReview: result.requiresReview, lease: lease)
        try checkSession(operation)
        let analyticsTrial = onboardingTrial?.contains(recording: saved) == true
        var analyticsDelivery: AnalyticsClient.Delivery = .notAttempted
        if result.requiresReview {
            transient(SpeechRecognition.reviewMessage, isError: true)
        } else if insert {
            phase = .inserting
            try await dictations.recordInsertion(saved, outcome: .attemptedUnverified, lease: lease)
            try checkSession(operation)
            let isTrial = onboardingTrial?.permitsVerification(recording: saved, target: target) == true
            let outcome = try await deliver(text, method: method, restore: restore, target: target, verify: verify,
                                            operation: operation, trialRecording: saved)
            switch outcome {
            case .inserted: analyticsDelivery = .verified
            case .attemptedUnverified: analyticsDelivery = .unverified
            case .requiresManualCopy: analyticsDelivery = .manual
            case .failed: analyticsDelivery = .failed
            case .typingInterrupted: analyticsDelivery = .interrupted
            }
            try await dictations.recordInsertion(saved, outcome: outcome, lease: lease)
            try checkSession(operation)
            onboardingTrial?.accept(text: text, outcome: outcome, recording: saved, target: target)
            // An unconfirmed paste is not a warning: the overlay says it is inserted,
            // and the unconfirmed status stays in Dictations history.
            var submitted = false
            if submit, !isTrial, !outcome.isFailure, case .target(let destination) = target {
                // Give the app a moment to take the paste before Return.
                try await Task.sleep(nanoseconds: SubmitKey.delayNanoseconds)
                try checkSession(operation)
                pressReturn(destination.pid)
                submitted = true
            }
            showOutcome(outcome, text: text, submitted: submitted)
        } else { transient(String(localized: "Text ready in Dictations")) }
        if self === AppState.shared, analyticsFinishedOperation != operation {
            analyticsFinishedOperation = operation
            AnalyticsClient.shared.recordDictation(trial: analyticsTrial, delivery: analyticsDelivery)
        }
        await dictations.finish(saved, insertionRequested: false, lease: lease)
        try checkSession(operation)
    }

    /// One insertion attempt with the session's leases; shared by dictation and
    /// Paste Last Dictation.
    private func deliver(_ text: String, method: TextInjector.Method, restore: Bool, target: InsertionDestination,
                         verify: Bool, operation: UUID, trialRecording: UUID? = nil) async throws -> InsertionOutcome {
        let execution = SessionLease()
        insertionLease = execution
        typingProgress = method == .type ? .init(sentUTF16: 0, totalUTF16: text.utf16.count) : nil
        let consent = SessionLease()
        verificationLease = consent
        let trialVerification = trialRecording.map { onboardingTrial?.permitsVerification(recording: $0, target: target) == true } ?? false
        let currentlyAllowed = (verify && verifyInsertedText) || trialVerification
        if !currentlyAllowed { consent.cancel() }
        if systemIntegration, case .target(let destination) = target { await reclaimFocus(for: destination.pid) }
        let outcome: InsertionOutcome
        if let insertText { outcome = try await insertText(text, method, restore, target, currentlyAllowed) }
        else {
            outcome = try await TextInjector.insert(text, method: method, restoreClipboard: restore,
                target: target, verify: currentlyAllowed, verificationLease: consent, client: insertionClient,
                executionLease: execution, relaxedTarget: insertionReliability.relaxedTarget,
                trust: systemIntegration ? TextInjector.pasteTrust : nil, onTypingProgress: { [weak self] progress in
                    guard let self, self.sessionID == operation, self.insertionLease === execution else { return }
                    self.typingProgress = progress
                })
        }
        if verificationLease === consent { verificationLease = nil }
        // Outcome and target app only, never the text: makes an intermittent
        // refusal traceable after the fact.
        let app: String
        switch target {
        case .target(let destination): app = destination.bundleID ?? "unknown"
        case .manual: app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown"
        }
        log("insertion outcome: \(outcome.code); reason=\(outcome.reason?.rawValue ?? "none"); method=\(method.rawValue); app=\(app)")
        try checkSession(operation)
        if TextInjector.clipboardRestorationFailed {
            dictations.warning = String(localized: "The previous clipboard could not be restored. Check the destination and use Restore Previous Clipboard in History.")
        }
        if insertionLease === execution { insertionLease = nil; typingProgress = nil }
        return outcome
    }

    /// Frazia itself may have become frontmost during the dictation (a
    /// click on the overlay). That is not the user choosing another app, so
    /// hand focus back to the original target; strict validation of the field
    /// and caret still runs afterwards. A key settings window or any other
    /// app in front is left alone.
    private func reclaimFocus(for pid: pid_t) async {
        let me = ProcessInfo.processInfo.processIdentifier
        guard pid != me, NSWorkspace.shared.frontmostApplication?.processIdentifier == me,
              !NSApp.windows.contains(where: { $0.isKeyWindow && $0.isVisible && !($0 is NSPanel) }),
              let app = NSRunningApplication(processIdentifier: pid) else { return }
        log("insertion: Frazia was frontmost, returning focus to \(app.bundleIdentifier ?? "target")")
        app.activate()
        for _ in 0..<10 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: - Paste Last Dictation

    /// ⌥⇧V: pastes the newest dictation with text into whatever field has focus
    /// now. The original target is deliberately not checked again.
    func pasteLastDictation() {
        guard phase == .idle, !isShuttingDown else { transient(String(localized: "Wait for the dictation to finish")); return }
        guard let record = dictations.latest else { transient(String(localized: "No dictation to paste")); return }
        paste(record)
    }

    /// Pastes a saved dictation into the currently focused field.
    func paste(_ record: SavedDictation) {
        guard let text = record.bestText else { transient(String(localized: "No dictation to paste")); return }
        paste(text, recordID: record.id)
    }

    private func paste(_ text: String, recordID: UUID?) {
        guard phase == .idle, !isShuttingDown else { transient(String(localized: "Wait for the dictation to finish")); return }
        let operation = UUID()
        let method = insertMethod, restore = restoreClipboard, verify = verifyInsertedText
        sessionID = operation; savedSessionID = nil
        hudWork?.cancel(); hudResult = .none
        if systemIntegration { HUDPanel.shared.beginSession(mode: overlayMode == .hidden ? .hidden : .bottom) }
        phase = .inserting
        finishWork = Task { [self] in
            do {
                let target = await captureInsertionTarget()
                try checkSession(operation)
                let outcome = try await deliver(text, method: method, restore: restore, target: target, verify: verify, operation: operation)
                if let recordID { await dictations.recordRepeatPaste(recordID, outcome: outcome) }
                try checkSession(operation)
                showOutcome(outcome, text: text)
            } catch is CancellationError {
                guard sessionID == operation else { return }
                cancelDictation(); return
            } catch {
                guard sessionID == operation else { return }
                transient(error.localizedDescription, isError: true)
            }
            guard sessionID == operation else { return }
            sessionID = nil; phase = .idle
        }
    }

    // MARK: - Refusal card

    /// A refusal waits as a card with the text; success and unconfirmed pastes
    /// show the short result. With the overlay hidden a refusal never holds Esc.
    private func showOutcome(_ outcome: InsertionOutcome, text: String, submitted: Bool = false) {
        if let action = NeedsAction(outcome, text: text) {
            show(overlayMode == .hidden ? .failure(outcome.message) : .needsAction(action))
        } else {
            show(.inserted(words: Self.wordCount(text), submitted: submitted))
        }
    }

    /// "Paste Here": the focused field now, without re-checking the original.
    func pasteFromCard() {
        guard let action = hudResult.needsAction else { return }
        if action.opensAccessibilitySettings {
            requestAccessibilitySettings()
            dismissHUD(); return
        }
        dismissHUD()
        paste(action.text, recordID: nil)
    }

    func copyFromCard() {
        guard let action = hudResult.needsAction else { return }
        copy(action.text)
    }

    private func copy(_ text: String) {
        do {
            if systemIntegration {
                let snapshot = try PasteboardSnapshot(pasteboard: .general)
                try ClipboardWriter.copy(text, to: .general, snapshot: snapshot)
            }
            show(.copied)
        } catch {
            transient(String(localized: "Could not copy the text. Select it and copy it manually."), isError: true)
        }
    }

    func copyLastDictation() {
        guard let text = dictations.latest?.bestText else { transient(String(localized: "No dictation to copy")); return }
        copy(text)
    }

    private static func frontmostApp() -> TargetApp? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return TargetApp(name: app.localizedName, bundleID: app.bundleIdentifier)
    }

    /// The view confirms cloud transmission before calling this explicit action.
    /// Recovered results are never automatically inserted into the active app.
    func retryDictation(_ record: SavedDictation) {
        guard phase == .idle, !isShuttingDown, dictations.store != nil else { return }
        guard !record.config.endpointWasRedacted else { dictations.error = SessionStoreError.unsafeEndpoint.localizedDescription; return }
        let saved = record.config
        let config = TranscriptionConfig(provider: saved.provider, modelID: saved.model, language: saved.language,
            openAI: .init(baseURL: saved.endpoint ?? "https://api.openai.com/v1", apiKey: openAIKey, model: saved.model, language: saved.language),
            deepgram: .init(apiKey: deepgramKey, model: saved.model, language: saved.language, baseURL: saved.endpoint))
        let operation = UUID()
        let lease = SessionLease()
        recoveryLease = lease
        sessionID = operation; savedSessionID = record.id; activeConfig = config
        phase = .transcribing; hudWork?.cancel(); hudResult = .none
        finishWork = Task { [self] in
            do {
                try checkSession(operation)
                try await dictations.recognizing(record.id, lease: lease); try checkSession(operation)
                guard let store = dictations.store else { throw SessionStoreError.missing }
                let audio = try await store.audio(record.id); try checkSession(operation)
                try await recognizeAndSave(audio, config: config, operation: operation, saved: record.id, insert: false, startAttempt: false)
            } catch is CancellationError {
                guard sessionID == operation else { return }
                cancelDictation()
            } catch {
                guard sessionID == operation, !Task.isCancelled else { return }
                fail(error.localizedDescription, code: DictationLibrary.failureCode(error))
            }
            guard sessionID == operation else { return }
            sessionID = nil; savedSessionID = nil; activeConfig = nil; phase = .idle
            recoveryLease = nil
        }
    }

    private var transcriptionConfig: TranscriptionConfig {
        .init(provider: provider, modelID: localModelID, language: languageCode,
              openAI: .init(baseURL: openAIBaseURL, apiKey: openAIKey, model: openAIModel, language: languageCode),
              deepgram: .init(apiKey: deepgramKey, model: deepgramModel, language: languageCode,
                  baseURL: UserDefaults.standard.string(forKey: "deepgramBaseURL")))
    }

    func transcribe(_ recording: AudioRecorder.Recording, provider: STTProvider? = nil, modelID: String? = nil) async throws -> String {
        var config = transcriptionConfig
        if let provider { config.provider = provider }
        if let modelID { config.modelID = modelID }
        return try await recognizeSpeech(recording, config: config, localConfig: localPipelineConfig(for: config)).result.text
    }

    private func localPipelineConfig(for config: TranscriptionConfig) -> LocalPipelineConfig {
        LocalPipelineConfig(
            modelID: config.modelID,
            language: config.language,
            customWords: customWords,
            trimSilence: vadTrimSilenceEnabled,
            useVADChunking: vadTrimSilenceEnabled,
            cleanupMode: textCleanupMode,
            cleanupModelID: textCleanupMode == .off ? nil : cleanupModelID,
            secondaryModelID: (config.provider == .local && crossCheckEnabled) ? secondaryLocalModelID : nil,
            useWhisperBeamSearch: LocalTranscriptionPipeline.shouldUseBeamSearch(
                for: config.modelID,
                hardware: localPipelineDependencies.hardware
            )
        )
    }

    private func recognizeSpeech(
        _ recording: AudioRecorder.Recording,
        config: TranscriptionConfig,
        localConfig: LocalPipelineConfig,
        manualRetry: Bool = false
    ) async throws -> (result: SpeechRecognitionResult, preparedLocalAudio: PreparedLocalAudio?) {
        var preparedLocalAudio: PreparedLocalAudio?
        let result = try await SpeechRecognition.perform(
            samples: recording.samples,
            provider: config.provider,
            manualRetry: manualRetry,
            alreadyStreaming: config.provider == .deepgram && deepgram != nil,
            assess: assessSpeech,
            transcribe: {
                let outcome = try await self.requestTranscription(
                    recording,
                    config: config,
                    localConfig: localConfig
                )
                preparedLocalAudio = outcome.preparedLocalAudio
                return outcome.text
            }
        )
        return (result, preparedLocalAudio)
    }

    private func requestTranscription(
        _ recording: AudioRecorder.Recording,
        config: TranscriptionConfig,
        localConfig: LocalPipelineConfig
    ) async throws -> (text: String, preparedLocalAudio: PreparedLocalAudio?) {
        switch config.provider {
        case .local:
            let prepared = try await LocalTranscriptionPipeline.prepareSamples(
                recording.samples,
                trimSilence: localConfig.trimSilence,
                dependencies: localPipelineDependencies
            )
            let raw = try await LocalTranscriptionPipeline.transcribePrimary(
                prepared: prepared,
                config: localConfig,
                store: modelStore,
                dependencies: localPipelineDependencies
            )
            return (raw, prepared)

        case .openai:
            return (try await OpenAITranscriber.transcribe(recording, config: config.openAI), nil)

        case .deepgram:
            if let deepgram {
                return (try await deepgram.finish(), nil)
            }
            return (try await transcribeWithDeepgramStream(recording, config: config.deepgram), nil)
        }
    }

    private func refineRecognizedText(
        _ primaryText: String,
        preparedLocalAudio: PreparedLocalAudio?,
        config: TranscriptionConfig,
        localConfig: LocalPipelineConfig
    ) async throws -> String {
        let refinement = try await LocalTranscriptionPipeline.refine(
            primaryText: primaryText,
            prepared: preparedLocalAudio,
            allowCrossCheck: config.provider == .local,
            config: localConfig,
            store: modelStore,
            dependencies: localPipelineDependencies
        )
        return refinement.finalText
    }

    /// One-shot Deepgram transcription (file input, tests): opens a stream,
    /// feeds the whole recording and closes it. Live dictation streams chunks
    /// from the recorder instead and reuses `finish()`.
    private func transcribeWithDeepgramStream(_ recording: AudioRecorder.Recording, config: DeepgramStream.Config) async throws -> String {
        let stream = DeepgramStream(config: config)
        defer { stream.abort() }
        try stream.connect()

        let samples = recording.samples
        var index = 0
        while index < samples.count {
            let count = min(3200, samples.count - index)
            var chunk = [Int16](repeating: 0, count: count)
            for j in 0..<count {
                let s = max(-1, min(1, samples[index + j]))
                chunk[j] = Int16(s * 32767)
            }
            guard stream.send(chunk.withUnsafeBufferPointer { Data(buffer: $0) }) else { throw ResourceLimitError.streamBacklog }
            index += count
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return try await stream.finish()
    }

    // MARK: - Auto-stop

    private func feedAutoStop(_ value: Float) {
        guard phase == .recording, var detector = autoStop else { return }
        let now = Date()
        // Holding the dictation key means the user decides when to stop.
        if startedByPushToTalk || pressAndHold.keyDown {
            if autoStopProgress != nil { autoStopProgress = nil }
            return
        }
        let decision = detector.feed(value, at: now.timeIntervalSince(recordingStartedAt))
        autoStop = detector
        switch decision {
        case .listening: if autoStopProgress != nil { autoStopProgress = nil }
        case .countdown(let remaining): autoStopProgress = remaining
        case .stop:
            log("auto-stop after \(autoStopDelay.rawValue)s pause")
            finishDictation()
        }
    }

    // MARK: - HUD helpers

    /// Names the microphone at the start of a recording only when it is not
    /// the obvious one: Auto skipped a virtual default, the input is virtual
    /// or external, or it changed since the last dictation.
    nonisolated static func microphoneNotice(input: AudioInputDevice, previous: AudioInputDevice?, substituted: Bool) -> String? {
        if substituted { return String(localized: "Mic: \(input.name) (virtual default skipped)") }
        let changed = previous.map { $0.uid != input.uid } ?? false
        let external = input.transport != nil && !input.isBuiltIn
        guard input.isVirtual || external || changed else { return nil }
        return String(localized: "Mic: \(input.displayName)")
    }

    /// Added to "no speech" failures so a silent virtual input is easy to spot.
    nonisolated static func inputHint(_ input: AudioInputDevice?) -> String? {
        guard let input else { return nil }
        guard input.isVirtual else { return String(localized: "Input: \(input.name).") }
        return String(localized: "Input: \(input.name). This looks like a virtual device; choose a microphone in the menu bar → Microphone.")
    }

    private func audioInterrupted(_ reason: AudioInterruption) {
        if isTestingMicrophone {
            stopMicrophoneTest()
            microphoneTestMessage = reason.message
        }
        guard isAudioCaptureActive, sessionID != nil else { return }
        fail(reason.message + " " + String(localized: "Available audio is in Dictations. Use Recognize Again to recover it."), code: reason.code, interrupted: true)
    }

    func handleModelDownloadEnded(modelID: String, completed: Bool) {
        if simulatedDownloadingModel?.id == modelID {
            simulatedDownloadingModel = nil
        }
        guard let pending = pendingModelSession, pending.config.modelID == modelID else { return }
        pendingModelSession = nil
        // A failed download, or a new dictation already under way: keep the
        // recording in History instead of dropping it with its lease open.
        guard completed, phase == .idle, !isShuttingDown else {
            if hudResult.problem?.isModelDownloading == true { dismissHUD() }
            Task { await dictations.finish(pending.id, insertionRequested: false, lease: pending.lease) }
            return
        }
        let operation = UUID()
        sessionID = operation
        savedSessionID = pending.id
        recoveryLease = pending.lease
        activeConfig = pending.config
        phase = .transcribing
        hudWork?.cancel()
        hudResult = .none
        finishWork = Task { [self] in
            do {
                try await recognizeAndSave(
                    pending.recording,
                    config: pending.config,
                    operation: operation,
                    saved: pending.id,
                    insert: true,
                    method: pending.method,
                    restore: pending.restore,
                    target: pending.target,
                    verify: pending.verify,
                    submit: pending.submit
                )
            } catch is CancellationError {
                guard sessionID == operation else { return }
                cancelDictation()
            } catch {
                guard sessionID == operation, !Task.isCancelled else { return }
                fail(error.localizedDescription, code: DictationLibrary.failureCode(error, inserting: phase == .inserting))
            }
            guard sessionID == operation else { return }
            sessionID = nil
            savedSessionID = nil
            activeConfig = nil
            recoveryLease = nil
            phase = .idle
        }
    }

    func openSettings(tab: SettingsTab) {
        settingsTab = tab
        dismissHUD()
        if systemIntegration {
            (NSApp.delegate as? AppDelegate)?.showSettingsWindow()
        }
    }

    func downloadMissingModelFromHUD(
        _ modelID: String,
        store: ModelStore? = nil,
        hardware: MacHardware = .current
    ) {
        let models = store ?? ModelStore.shared
        dismissHUD()
        if let preset = activeLocalPreset(hardware: hardware, isDownloaded: { models.isDownloaded($0) }) {
            let spec = preset.resolve(hardware: hardware, isDownloaded: { models.isDownloaded($0) })
            if spec.isSupported, spec.missingModelIDs.contains(modelID) {
                models.downloadPreset(preset, modelIDs: spec.missingModelIDs) { [weak self] in
                    self?.applyLocalPreset(preset, hardware: hardware, isDownloaded: { models.isDownloaded($0) })
                }
                openSettings(tab: .recognition)
                return
            }
        }
        if let model = models.model(for: modelID) {
            models.download(model)
        }
        openSettings(tab: .recognition)
    }

    private func fail(_ message: String, code: String = "recognition", interrupted: Bool = false, problem: Problem? = nil) {
        if self === AppState.shared, let saved = savedSessionID {
            let trial = onboardingTrial?.contains(recording: saved) == true
            let stage: AnalyticsClient.ErrorStage
            switch phase {
            case .recording: stage = .recording
            case .transcribing: stage = .recognition
            case .inserting: stage = .insertion
            case .idle: stage = .other
            }
            AnalyticsClient.shared.recordDictationFailure(trial: trial, stage: stage, code: code)
            if phase == .transcribing, let operation = sessionID, analyticsFinishedOperation != operation {
                analyticsFinishedOperation = operation
                let isEmpty = ["speech-empty", "speech-noSpeech", "speech-lowSignal"].contains(code)
                AnalyticsClient.shared.recordUnsuccessfulDictation(trial: trial, outcome: isEmpty ? .empty : .failed)
            } else if phase == .inserting, let operation = sessionID, analyticsFinishedOperation != operation {
                analyticsFinishedOperation = operation
                AnalyticsClient.shared.recordDictation(trial: trial, delivery: .failed)
            }
        }
        pressAndHold.reset()
        insertionLease?.cancel(); insertionLease = nil; typingProgress = nil
        verificationLease?.cancel(); verificationLease = nil
        recoveryLease?.cancel(); recoveryLease = nil
        if let saved = savedSessionID {
            let recording = isAudioCaptureActive ? recorder.stop() : stoppedRecording
            dictations.failed(saved, recording: recording, code: code, interrupted: interrupted)
        }
        isAudioCaptureActive = false
        audioDevices.endUse()
        sessionID = nil
        savedSessionID = nil
        stoppedRecording = nil
        activeConfig = nil
        startWork?.cancel()
        finishWork?.cancel()
        log("dictation failed (see application UI)")
        deepgram?.abort()
        deepgram = nil
        recorder.cancel()
        recorder.onInterruption = nil
        level = 0
        interimText = ""
        phase = .idle
        if let problem {
            show(overlayMode == .hidden ? .failure(message) : .problem(problem))
        } else {
            transient(message, isError: true)
        }
    }

    private func transient(_ message: String, isError: Bool = false) {
        show(isError ? .failure(message) : .notice(message))
    }

    /// Shows a result for its display time. Failures stay longer so they can be read.
    private func show(_ result: HUDResult) {
        hudWork?.cancel()
        hudResult = result
        guard let duration = result.displayDuration else { return }
        hudWork = Task {
            do { try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000)) }
            catch { return }
            if self.hudResult == result { self.hudResult = .none }
        }
    }

    nonisolated static func wordCount(_ text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }

    /// "Local Whisper · small" for the overlay's slow-recognition hint.
    var activeEngineLabel: String {
        let config = activeConfig ?? transcriptionConfig
        let model: String
        switch config.provider {
        case .local: model = config.modelID
        case .openai: model = config.openAI.model
        case .deepgram: model = config.deepgram.model
        }
        return "\(config.provider.shortLabel) · \(model)"
    }

    /// Reads the caret/field rects once; the overlay never follows the pointer.
    private func placeOverlay(near destination: InsertionDestination, session id: UUID) async {
        var anchor = OverlayAnchor.screen(near: nil)
        if case .target(let target) = destination {
            let rects = await target.overlayRects()
            let screens = NSScreen.screens.map { OverlayScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
            anchor = OverlayPlacement.anchor(caretAX: rects.caret, fieldAX: rects.field, screens: screens)
        }
        guard sessionID == id else { return }
        HUDPanel.shared.setAnchor(anchor)
    }

    var isHUDVisible: Bool {
        phase != .idle || hudResult != .none
    }

    var languageName: String {
        LanguageChoice.all.first { $0.code == languageCode }?.name ?? languageCode
    }

    // MARK: - Persistence

    private func persist(_ value: Any, _ key: String) {
        guard !suppressPersist, systemIntegration else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    private func persistHotkey(_ hotkey: Hotkey?, _ key: String) {
        guard !suppressPersist, systemIntegration else { return }
        if let hotkey {
            UserDefaults.standard.set(Int(hotkey.keyCode), forKey: key + ".code")
            UserDefaults.standard.set(Int(hotkey.modifiers), forKey: key + ".mods")
        } else {
            UserDefaults.standard.removeObject(forKey: key + ".code")
            UserDefaults.standard.removeObject(forKey: key + ".mods")
        }
    }

    private func load() {
        let d = UserDefaults.standard
        settingsTab = SettingsTab.migrated(stored: d.string(forKey: "settingsTab"))
        if let raw = d.string(forKey: "provider"), let value = STTProvider(rawValue: raw) {
            provider = value
        }
        if let value = d.string(forKey: "language") { languageCode = value }
        if let raw = d.string(forKey: "insertMethod"), let value = TextInjector.Method(rawValue: raw) {
            insertMethod = value
        }
        if d.object(forKey: "restoreClipboard") != nil { restoreClipboard = d.bool(forKey: "restoreClipboard") }
        verifyInsertedText = d.bool(forKey: "verifyInsertedText")
        insertionReliability = InsertionReliability.migrated(stored: d.string(forKey: "insertionReliability"), legacyVerify: verifyInsertedText)
        playSounds = d.bool(forKey: "playSounds")
        if d.object(forKey: "submitWithModifier") != nil { submitWithModifier = d.bool(forKey: "submitWithModifier") }
        autoStopDelay = AutoStopDelay(rawValue: d.double(forKey: "autoStopAfterSilence")) ?? .off
        if d.object(forKey: "voiceCommands") != nil { voiceCommandsEnabled = d.bool(forKey: "voiceCommands") }
        overlayMode = OverlayMode.migrated(stored: d.string(forKey: "overlayMode"),
                                           legacyShowOverlay: d.object(forKey: "showOverlay") == nil ? nil : d.bool(forKey: "showOverlay"))
        if d.object(forKey: "launchAtLogin") != nil { launchAtLogin = d.bool(forKey: "launchAtLogin") }
        if let value = d.string(forKey: "localModelID") { localModelID = value }
        if d.object(forKey: "vadTrimSilenceEnabled") != nil { vadTrimSilenceEnabled = d.bool(forKey: "vadTrimSilenceEnabled") }
        if let raw = d.string(forKey: "textCleanupMode"), let value = TextCleanupMode(rawValue: raw) {
            textCleanupMode = value
        }
        if let value = d.string(forKey: "cleanupModelID") { cleanupModelID = value }
        if let value = d.string(forKey: "customWords") { customWords = value }
        if d.object(forKey: "crossCheckEnabled") != nil { crossCheckEnabled = d.bool(forKey: "crossCheckEnabled") }
        if let value = d.string(forKey: "secondaryLocalModelID") { secondaryLocalModelID = value }
        if let value = d.string(forKey: "openAIBaseURL") { openAIBaseURL = value }
        if let value = d.string(forKey: "openAIModel") { openAIModel = value }
        if let value = d.string(forKey: "deepgramModel") { deepgramModel = value }

        if d.object(forKey: "toggleHotkey.code") != nil {
            toggleHotkey = Hotkey(
                keyCode: UInt32(d.integer(forKey: "toggleHotkey.code")),
                modifiers: UInt32(d.integer(forKey: "toggleHotkey.mods"))
            )
        }
        if d.object(forKey: "pttHotkey.code") != nil {
            pushToTalkHotkey = Hotkey(
                keyCode: UInt32(d.integer(forKey: "pttHotkey.code")),
                modifiers: UInt32(d.integer(forKey: "pttHotkey.mods"))
            )
        }
        hotkeyMode = HotkeyMode.migrated(stored: d.string(forKey: "hotkeyMode"), hasPushToTalk: pushToTalkHotkey != nil)
        if d.bool(forKey: "pasteLastHotkey.configured") {
            pasteLastHotkey = d.object(forKey: "pasteLastHotkey.code") == nil ? nil : Hotkey(
                keyCode: UInt32(d.integer(forKey: "pasteLastHotkey.code")),
                modifiers: UInt32(d.integer(forKey: "pasteLastHotkey.mods")))
        } else {
            pasteLastHotkey = Hotkey.migratedPasteLast(toggle: toggleHotkey, pushToTalk: pushToTalkHotkey)
            pasteLastHotkeyNeedsChoice = pasteLastHotkey == nil
        }

        openAIKey = KeychainStore.get("openai_api_key")
        deepgramKey = KeychainStore.get("deepgram_api_key")

        // Test hooks: env vars override stored keys (used by --transcribe-test).
        if let key = ProcessInfo.processInfo.environment["VH_OPENAI_KEY"], !key.isEmpty {
            openAIKey = key
        }
        if let key = ProcessInfo.processInfo.environment["VH_DEEPGRAM_KEY"], !key.isEmpty {
            deepgramKey = key
        }
    }

    private func reregisterHotkeys() {
        guard !suppressPersist, systemIntegration else { return }
        let errors = HotkeyManager.shared.register(toggle: toggleHotkey,
                                                   pushToTalk: hotkeyMode == .separateKeys ? pushToTalkHotkey : nil,
                                                   pasteLast: pasteLastHotkey)
        shortcutConflicts = HotkeyManager.shared.conflicts
        shortcutError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        syncCancelHotkey()
    }

    private func applyLoginItem() {
        guard !suppressPersist, systemIntegration else { return }
        // Only meaningful when running from a real .app bundle.
        guard Bundle.main.bundleIdentifier != nil else { return }
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Not fatal (e.g. running via `swift run`).
        }
    }
    private func saveKey(_ value: String, key: String) -> String? {
        guard !suppressPersist, systemIntegration else { return nil }
        do { try KeychainStore.set(value, forKey: key); return nil }
        catch { return error.localizedDescription }
    }

    func waitForStartup() async { await startWork?.value }
    func waitForCompletion() async { await finishWork?.value }

    private func stoppedTypingOutcome() -> InsertionOutcome? {
        guard phase == .inserting, let progress = typingProgress else { return nil }
        return progress.sentUTF16 > 0 ? .typingInterrupted(progress, .cancelled) : .requiresManualCopy(.cancelled)
    }

    func shutdown() {
        stopMicrophoneTest()
        let stoppedTyping = stoppedTypingOutcome()
        insertionLease?.cancel(); insertionLease = nil; typingProgress = nil
        verificationLease?.cancel(); verificationLease = nil
        recoveryLease?.cancel(); recoveryLease = nil
        guard !isShuttingDown else { return }
        isShuttingDown = true
        if let saved = savedSessionID {
            let recording = isAudioCaptureActive ? recorder.stop() : stoppedRecording
            dictations.store?.preserveOnExit(saved, recording: recording, insertionOutcome: stoppedTyping)
        }
        sessionID = nil
        savedSessionID = nil
        stoppedRecording = nil
        startWork?.cancel()
        finishWork?.cancel()
        hudWork?.cancel()
        recorder.cancel()
        isAudioCaptureActive = false
        audioDevices.shutdown()
        recorder.onChunk = nil
        recorder.onLevel = nil
        recorder.onInterruption = nil
        deepgram?.abort()
        deepgram = nil
        if systemIntegration { HotkeyManager.shared.setCancelEnabled(false); HUDPanel.shared.hide() }
        phase = .idle
    }

    func flushDictations(completion: @escaping @Sendable () -> Void) {
        if let store = dictations.store { store.flush(completion: completion) }
        else { completion() }
    }

}
