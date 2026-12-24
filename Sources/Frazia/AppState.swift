import AppKit
import Combine

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    let dictations: DictationLibrary
    let audioDevices: AudioDeviceManager
    private let manageAudioInput: Bool
    var microphoneUnavailable: Bool { manageAudioInput && audioDevices.isInputUnavailable }
    var microphoneAccessDenied: Bool { systemIntegration && Permissions.microphoneDenied }
    private var isAudioCaptureActive = false
    @Published private(set) var isTestingMicrophone = false
    @Published private(set) var microphoneTestLevel: Float = 0
    @Published private(set) var microphoneTestMessage = ""
    @Published private(set) var microphoneVerdict: MicLevelVerdict = .quiet
    private var microphoneMonitor: MicrophoneMonitorController!
    @Published var settingsTab: SettingsTab = .general {
        didSet { persist(settingsTab.rawValue, "settingsTab") }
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
    @Published var hudResult: HUDResult = .none { didSet { syncCancelHotkey() } }
    var onboardingTrial: OnboardingTrial?
    var hudMessage: String { hudResult.message }
    var hudIsError: Bool { hudResult.isFailure }
    @Published var recordingStartedAt = Date()

    // MARK: Settings (persisted)

    @Published var provider: STTProvider = .local {
        didSet {
            persist(provider.rawValue, "provider")
            keyCheckController.cancel()
            keyCheck = .idle
        }
    }
    @Published var languageCode: String = "auto" {
        didSet {
            persist(languageCode, "language")
            recordRecentLanguage(languageCode)
        }
    }
    /// Up to 5 recently used non-auto language codes, newest first, for menu chips and icon gestures.
    @Published var recentLanguageCodes: [String] = ["ru", "en", "de"] {
        didSet { persist(recentLanguageCodes, "recentLanguageCodes") }
    }

    private func recordRecentLanguage(_ code: String) {
        guard code != "auto", LanguageChoice.all.contains(where: { $0.code == code }) else { return }
        var updated = recentLanguageCodes.filter { $0 != code }
        updated.insert(code, at: 0)
        if updated.count > 5 { updated = Array(updated.prefix(5)) }
        if updated != recentLanguageCodes { recentLanguageCodes = updated }
    }
    @Published var insertMethod: TextInjector.Method = .paste { didSet { persist(insertMethod.rawValue, "insertMethod") } }
    @Published var restoreClipboard = true { didSet { persist(restoreClipboard, "restoreClipboard") } }
    @Published var verifyInsertedText = false {
        didSet {
            persist(verifyInsertedText, "verifyInsertedText")
            if !verifyInsertedText {
                verificationLease?.cancel()
                restrictSessionPermissions()
            }
        }
    }
    @Published var overlayMode: OverlayMode = .nearText { didSet { persist(overlayMode.rawValue, "overlayMode") } }
    /// Replaces the separate "Verify inserted text" switch: Strict verifies,
    /// Balanced is the previous default, Fast skips the target re-check while
    /// the same app stays in front.
    @Published var insertionReliability: InsertionReliability = .balanced {
        didSet {
            persist(insertionReliability.rawValue, "insertionReliability")
            if verifyInsertedText != insertionReliability.verifies { verifyInsertedText = insertionReliability.verifies }
            if !insertionReliability.relaxedTarget { restrictSessionPermissions() }
        }
    }
    @Published var playSounds = false { didSet { persist(playSounds, "playSounds") } }
    /// Holding the submit modifier (⇧, or ⌃ when the shortcut uses ⇧) while
    /// stopping presses Return after a successful insertion.
    @Published var submitWithModifier = true {
        didSet {
            persist(submitWithModifier, "submitWithModifier")
            if !submitWithModifier { restrictSessionPermissions() }
        }
    }
    /// "New line", "new paragraph" and a final "send it" (ru and en).
    @Published var voiceCommandsEnabled = true {
        didSet {
            persist(voiceCommandsEnabled, "voiceCommands")
            if !voiceCommandsEnabled { restrictSessionPermissions() }
        }
    }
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
    private let pressReturn: @MainActor (pid_t) -> Bool
    @Published var launchAtLogin = false { didSet { persist(launchAtLogin, "launchAtLogin"); applyLoginItem() } }
    @Published var useClassicMenu = false { didSet { persist(useClassicMenu, "useClassicMenu") } }
    @Published var menuBarGesturesEnabled = true { didSet { persist(menuBarGesturesEnabled, "menuBarGesturesEnabled") } }
    @Published var hideDictationTextInPanel = false { didSet { persist(hideDictationTextInPanel, "hideDictationTextInPanel") } }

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
    @Published var commandPaletteHotkey: Hotkey? = nil {
        didSet {
            persistHotkey(commandPaletteHotkey, "commandPaletteHotkey")
            reregisterHotkeys()
        }
    }
    var onCommandPaletteRequested: (() -> Void)?
    /// ⌥⇧V was taken by another Frazia shortcut when the feature arrived.
    @Published private(set) var pasteLastHotkeyNeedsChoice = false
    func applyMigratedPasteLastHotkey(_ hotkey: Hotkey?) {
        pasteLastHotkey = hotkey
        pasteLastHotkeyNeedsChoice = hotkey == nil
    }
    /// Name and bundle ID of the app that was frontmost when dictation started.
    private var targetApp: TargetApp?

    @Published var localModelID: String = "base" { didSet { persist(localModelID, "localModelID") } }
    @Published var vadTrimSilenceEnabled: Bool = true { didSet { persist(vadTrimSilenceEnabled, "vadTrimSilenceEnabled") } }
    @Published var textCleanupMode: TextCleanupMode = .off { didSet { persist(textCleanupMode.rawValue, "textCleanupMode") } }
    @Published var cleanupModelID: String = "qwen3.5-4b-4bit" { didSet { persist(cleanupModelID, "cleanupModelID") } }
    @Published var customWords: String = "" { didSet { persist(customWords, "customWords") } }
    @Published var crossCheckEnabled: Bool = false { didSet { persist(crossCheckEnabled, "crossCheckEnabled") } }
    @Published var secondaryLocalModelID: String = "" { didSet { persist(secondaryLocalModelID, "secondaryLocalModelID") } }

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
    private let keyCheckController = KeyCheckController()

    // MARK: Internals

    private let recorder: any AudioRecording
    private let requestMicrophone: () async -> Bool
    private let systemIntegration: Bool
    typealias TranscriptionConfig = DictationTranscriptionConfig
    typealias Recognition = @MainActor (AudioRecorder.Recording, TranscriptionConfig) async throws -> String
    private let recognize: Recognition?
    private let processText: @MainActor (String) async throws -> String
    let modelStore: ModelStore
    private let validateLocalFiles: Bool
    private let transcriptionCoordinator: DictationTranscriptionCoordinator
    typealias Insertion = @MainActor (String, TextInjector.Method, Bool, InsertionDestination, Bool) async throws -> InsertionOutcome
    private let insertText: Insertion?
    private let insertionClient: InsertionClient?
    private var verificationLease: SessionLease?
    private var insertionLease: SessionLease?
    private var typingProgress: TypingProgress?
    private let captureInsertionTarget: @MainActor () async -> InsertionDestination
    private let requestAccessibilitySettings: @MainActor () -> Void
    private let targetCaptureTimeout: Duration
    private var targetCapture: Task<InsertionDestination, Never>?
    private let makeStream: (DeepgramStream.Config) -> DeepgramStream
    private var hudWork: Task<Void, Never>?
    private var sessionID: UUID? {
        didSet {
            if oldValue != sessionID {
                targetCapture?.cancel()
                targetCapture = nil
            }
        }
    }
    private var savedSessionID: UUID?
    private var analyticsFinishedOperation: UUID?
    private var recoveryLease: SessionLease?
    private var stoppedRecording: AudioRecorder.Recording?
    private var activeSettings: SessionSettings?
    private var finishWork: Task<Void, Never>?
    private var isShuttingDown = false
    @Published var shortcutError: String?
    @Published var shortcutConflicts: [ShortcutAction: ShortcutConflict] = [:]
    @Published var openAIKeyError: String?

    /// Kept in memory only. The recording, download wait and any suspended
    /// delivery share the same permissions, which can only become stricter.
    @MainActor
    private final class SessionSettings {
        let config: TranscriptionConfig
        let local: LocalPipelineConfig
        let method: TextInjector.Method
        let restore: Bool
        private(set) var relaxedTarget: Bool
        private(set) var verify: Bool
        private(set) var modifier: Bool
        private(set) var voiceCommands: Bool

        init(_ state: AppState, config: TranscriptionConfig) {
            self.config = config
            local = state.localPipelineConfig(for: config)
            method = state.insertMethod
            restore = state.restoreClipboard
            relaxedTarget = state.insertionReliability.relaxedTarget
            verify = state.verifyInsertedText
            modifier = state.submitWithModifier
            voiceCommands = state.voiceCommandsEnabled
        }

        func restrict(to state: AppState) {
            relaxedTarget = relaxedTarget && state.insertionReliability.relaxedTarget
            verify = verify && state.verifyInsertedText
            modifier = modifier && state.submitWithModifier
            voiceCommands = voiceCommands && state.voiceCommandsEnabled
        }
    }

    private func restrictSessionPermissions() {
        activeSettings?.restrict(to: self)
        pendingModelSession?.settings.restrict(to: self)
    }

    private struct PendingModelSession {
        let id: UUID
        let recording: AudioRecorder.Recording
        let settings: SessionSettings
        let lease: SessionLease?
        let target: InsertionDestination
        let submit: Bool
    }
    private var pendingModelSession: PendingModelSession?
    /// Test hook for simulating an in-progress local model download.
    var simulatedDownloadingModel: (id: String, progress: Double)?

    func downloadingProgress(for modelID: String) -> Double? {
        if let sim = simulatedDownloadingModel, sim.id == modelID {
            return sim.progress
        }
        if validateLocalFiles,
           let row = modelStore.rows.first(where: { $0.model.id == modelID }),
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
         targetCaptureTimeout: Duration = .seconds(5),
         makeStream: @escaping (DeepgramStream.Config) -> DeepgramStream = { DeepgramStream(config: $0) },
         audioDevices: AudioDeviceManager? = nil,
         sessionStore: SessionStore? = nil,
         modelStore: ModelStore? = nil,
         localPipelineDependencies: LocalTranscriptionPipeline.Dependencies? = nil,
         assessSpeech: (@MainActor ([Float]) async throws -> SpeechAssessment)? = nil,
         modifierFlags: (() -> CGEventFlags)? = nil,
         pressReturn: (@MainActor (pid_t) -> Bool)? = nil,
         requestAccessibilitySettings: (@MainActor () -> Void)? = nil) {
        self.modifierFlags = modifierFlags ?? (systemIntegration ? { CGEventSource.flagsState(.combinedSessionState) } : { [] })
        self.pressReturn = pressReturn ?? (systemIntegration ? { pid in SubmitKey.postReturn(to: pid) } : { _ in false })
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
        let resolvedModelStore = modelStore ?? .shared
        let resolvedPipelineDeps = localPipelineDependencies ?? .live
        let resolvedAssessSpeech: @MainActor ([Float]) async throws -> SpeechAssessment = assessSpeech ?? {
            try await SpeechDetector.shared.assess($0)
        }
        self.modelStore = resolvedModelStore
        self.validateLocalFiles = systemIntegration || modelStore != nil
        self.transcriptionCoordinator = DictationTranscriptionCoordinator(
            modelStore: resolvedModelStore,
            localPipelineDependencies: resolvedPipelineDeps,
            assessSpeech: resolvedAssessSpeech,
            makeDeepgramStream: makeStream
        )
        self.insertText = insertText
        self.insertionClient = insertionClient
        self.captureInsertionTarget = captureInsertionTarget ?? (systemIntegration ? { await TextInjector.captureTarget() } : { .manual(.unknownTarget) })
        self.targetCaptureTimeout = targetCaptureTimeout
        self.makeStream = makeStream
        let policy = DictationRetention(rawValue: UserDefaults.standard.string(forKey: "dictationRetention") ?? "off") ?? .off
        dictations = DictationLibrary(store: sessionStore ?? (systemIntegration ? .standard(retention: policy) : nil), persistSettings: systemIntegration)
        if systemIntegration { load() }
        else { overlayMode = .hidden; hotkeyMode = .toggleOnly }

        suppressPersist = false
        self.microphoneMonitor = MicrophoneMonitorController(
            recorder: self.recorder,
            audioDevices: self.audioDevices,
            requestMicrophone: self.requestMicrophone,
            onInterruption: { [weak self] reason in self?.audioInterrupted(reason) },
            onStateChange: { [weak self] next in
                guard let self else { return }
                if self.isTestingMicrophone != next.isTesting { self.isTestingMicrophone = next.isTesting }
                if self.microphoneTestLevel != next.level { self.microphoneTestLevel = next.level }
                if self.microphoneTestMessage != next.message { self.microphoneTestMessage = next.message }
                if self.microphoneVerdict != next.verdict { self.microphoneVerdict = next.verdict }
            }
        )
        self.audioDevices.onInterruption = { [weak self] reason in self?.audioInterrupted(reason) }
        self.audioDevices.acceptsInitialConfiguration = { [weak self] in self?.recorder.canAcceptInitialConfiguration == true }

        guard systemIntegration else { return }

        // Reflect device changes, including the first response with no inputs.
        Publishers.CombineLatest3(self.audioDevices.$snapshot, self.audioDevices.$selectedUID, self.audioDevices.$error)
            .receive(on: DispatchQueue.main)
            .map { [weak self] snapshot, uid, _ in (snapshot, uid, self?.microphoneUnavailable ?? false) }
            .removeDuplicates(by: ==)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        self.modelStore.objectWillChange
            .receive(on: DispatchQueue.main)
            .map { [weak self] _ -> RecognitionReadiness? in
                guard let self, self.provider == .local else { return nil }
                return self.recognitionReadiness(isDownloaded: self.modelStore.isInstalledInSnapshot)
            }
            .removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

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
        hotkeys.onCommandPalettePressed = { [weak self] in self?.onCommandPaletteRequested?() }
        reregisterHotkeys()

        self.modelStore.downloadEvents
            .sink { [weak self] event in
                self?.handleModelDownloadEnded(modelID: event.modelID, completed: event.completed)
            }
            .store(in: &cancellables)
    }

    // MARK: - Key Probe & Microphone

    private var currentKeyCheckTarget: KeyCheckController.Target {
        KeyCheckController.Target(
            provider: provider,
            key: provider == .deepgram ? deepgramKey : openAIKey,
            baseURL: openAIBaseURL,
            model: provider == .deepgram ? deepgramModel : openAIModel
        )
    }

    func scheduleKeyCheck() {
        keyCheckController.schedule(
            target: currentKeyCheckTarget,
            currentTarget: { [weak self] in
                self?.currentKeyCheckTarget ?? KeyCheckController.Target(provider: .local, key: "", baseURL: "", model: "")
            },
            onState: { [weak self] state in
                self?.keyCheck = state
            }
        )
    }

    func checkKey(session: URLSession = .shared) async {
        await keyCheckController.check(
            target: currentKeyCheckTarget,
            currentTarget: { [weak self] in
                self?.currentKeyCheckTarget ?? KeyCheckController.Target(provider: .local, key: "", baseURL: "", model: "")
            },
            session: session,
            onState: { [weak self] state in
                self?.keyCheck = state
            }
        )
    }

    func startMicrophoneMonitor() {
        microphoneMonitor.startMonitor { [weak self] in
            guard let self else { return false }
            return self.phase == .idle && !self.isShuttingDown
        }
    }

    func startMicrophoneTest() {
        microphoneMonitor.startTest(duration: 5) { [weak self] in
            guard let self else { return false }
            return self.phase == .idle && !self.isShuttingDown
        }
    }

    func stopMicrophoneTest() {
        microphoneMonitor.stop()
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
        guard let settings = activeSettings, settings.verify, settings.modifier else { return false }
        return SubmitKey.isHeld(modifierFlags(), stoppingWith: hotkey)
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
                let armed = self.submitRequested(stoppedWith: self.startedByPushToTalk ? self.pushToTalkHotkey : stopKey)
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
        guard phase == .recording else { return }
        startedByPushToTalk = true; autoStop = nil
    }

    func handlePTTReleased() {
        if phase == .recording { finishDictation(submit: submitRequested(stoppedWith: pushToTalkHotkey)) }
    }

    // MARK: - Dictation lifecycle

    func startDictation() {
        guard phase == .idle, !isShuttingDown else { return }
        // Do not open a stream, touch the editor or create a history row for
        // an invalid engine. Hardware is refreshed separately in beginUseAsync.
        let readiness = recognitionReadiness { !validateLocalFiles || modelStore.isInstalledInSnapshot($0) }
        switch readiness {
        case .configurationRequired(let message):
            transient(message, isError: true)
            return
        case .missingModel(let model):
            let problem = Problem(kind: .modelMissing(model: model))
            show(overlayMode == .hidden ? .failure(TranscriptionError.modelMissing(model).localizedDescription) : .problem(problem))
            return
        case .ready, .downloading: break
        }
        stopMicrophoneTest()
        isAudioCaptureActive = true
        let id = UUID()
        onboardingTrial?.begin(recording: id)
        hudWork?.cancel()
        sessionID = id
        savedSessionID = id
        recoveryLease = SessionLease()
        stoppedRecording = nil
        let settings = SessionSettings(self, config: transcriptionConfig)
        activeSettings = settings
        let selectedProvider = settings.config.provider
        let requiredModels = selectedProvider == .local && validateLocalFiles ? activeLocalModelIDs : []
        let modelDirectory = modelStore.directory
        let streamConfig = settings.config.deepgram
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

        // Only delivery depends on the editor. Neither audio nor recognition
        // waits for AX tree recovery or for the overlay's caret geometry.
        targetCapture = Task { [weak self, captureInsertionTarget, targetCaptureTimeout] in
            let destination = await TextInjector.boundedTarget(timeout: targetCaptureTimeout, capture: captureInsertionTarget)
            guard !Task.isCancelled, let self, self.sessionID == id else { return .manual(.unknownTarget) }
            if self.systemIntegration, overlay == .nearText {
                Task { [weak self] in await self?.placeOverlay(near: destination, session: id) }
            }
            return destination
        }
        startWork = Task { [self] in
            log("start task begin")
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

                if !requiredModels.isEmpty {
                    // Revalidate metadata once per recording, away from the main thread.
                    let missing = await Task.detached(priority: .userInitiated) {
                        requiredModels.filter { !ModelCatalog.isDownloaded($0, in: modelDirectory) }
                    }.value
                    try checkSession(id)
                    if let model = missing.sorted().first(where: { $0 != settings.config.modelID || downloadingProgress(for: $0) == nil }),
                       !modelStore.isDownloaded(model) {
                        modelStore.markMissing(model)
                        fail(TranscriptionError.modelMissing(model).localizedDescription,
                             problem: .init(kind: .modelMissing(model: model)))
                        return
                    }
                }

                try await dictations.begin(id, config: settings.config.savedConfig)
                guard !Task.isCancelled, sessionID == id else { dictations.discardRecording(id); return }
                if let targetApp { await dictations.setTargetApp(id, app: targetApp) }
                try checkSession(id)

                if manageAudioInput {
                    let input = try await audioDevices.beginUseAsync()
                    guard !Task.isCancelled, sessionID == id else {
                        if sessionID == id {
                            audioDevices.endUse()
                            dictations.discardRecording(id)
                        }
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
                    return
                }
                log("audio engine running")
            } catch is CancellationError {
                if sessionID == id { cancelDictation() }
            } catch {
                log("start failed: \(error.localizedDescription)")
                guard sessionID == id, !Task.isCancelled else { return }
                fail(error.localizedDescription, code: DictationLibrary.failureCode(error))
            }
        }
    }

    func finishDictation(submit: Bool = false) {
        guard phase == .recording, let id = sessionID, let settings = activeSettings else { return }
        submitPoll?.invalidate(); submitPoll = nil; submitArmed = false
        if systemIntegration, playSounds { NSSound(named: "Pop")?.play() }
        phase = .transcribing
        let pendingStart = startWork
        let config = settings.config
        let lease = recoveryLease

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
                // Freeze the original destination before parking a recording.
                // The download can complete while AX is still resolving it.
                if config.provider == .local, downloadingProgress(for: config.modelID) != nil,
                   let insertionTarget = await targetCapture?.value,
                   let progress = downloadingProgress(for: config.modelID) {
                    try checkSession(id)
                    // Only one dictation waits for the model; an earlier one stays
                    // in History with its audio so it can be recognized from there.
                    if let earlier = pendingModelSession {
                        Task { await dictations.finish(earlier.id, insertionRequested: false, lease: earlier.lease) }
                    }
                    pendingModelSession = PendingModelSession(
                        id: id,
                        recording: recording,
                        settings: settings,
                        lease: lease,
                        target: insertionTarget,
                        submit: submit
                    )
                    deepgram?.abort()
                    deepgram = nil
                    interimText = ""
                    level = 0
                    sessionID = nil
                    savedSessionID = nil
                    activeSettings = nil
                    recoveryLease = nil
                    phase = .idle
                    let problem = Problem(kind: .modelDownloading(progress: progress, model: config.modelID))
                    show(overlayMode == .hidden ? .failure(problem.title) : .problem(problem))
                    return
                }
                try await recognizeAndSave(recording, settings: settings, operation: id, saved: id,
                                           insert: true, submit: submit)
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
            activeSettings = nil
            recoveryLease = nil
            phase = .idle
        }
    }

    func cancelDictation() {
        log("cancel requested (phase: \(phase))")
        pressAndHold.reset()
        switch phase {
        case .recording, .transcribing, .inserting:
            let stoppedTyping = stoppedTypingOutcome()
            if systemIntegration, self === AppState.shared, let saved = savedSessionID, let operation = sessionID,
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
            activeSettings = nil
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
            if let pending = pendingModelSession {
                pendingModelSession = nil
                pending.lease?.cancel()
                dictations.failed(pending.id, code: "cancelled", cancelled: true)
            }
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

    private func checkSession(_ id: UUID) throws {
        try Task.checkCancellation()
        guard sessionID == id, !isShuttingDown else { throw CancellationError() }
    }

    private func recognizeAndSave(_ recording: AudioRecorder.Recording, settings: SessionSettings,
                                  operation: UUID, saved: UUID, insert: Bool,
                                  target savedTarget: InsertionDestination? = nil,
                                  submit: Bool = false, startAttempt: Bool = true) async throws {
        try checkSession(operation)
        let lease = recoveryLease
        if startAttempt { try await dictations.recognizing(saved, lease: lease); try checkSession(operation) }
        let config = settings.config
        let localConfig = settings.local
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
        var voiceSubmit = false
        if settings.voiceCommands {
            var commands = VoiceCommands.apply(text)
            // Text cleanup must never turn regular dictation into an action.
            if commands.submit, text != raw, !VoiceCommands.apply(raw).submit {
                commands = VoiceCommands.apply(text, allowSubmit: false)
            }
            text = commands.text.trimmingCharacters(in: .whitespaces)
            if commands.submit { voiceSubmit = true; log("voice command: send") }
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
            let target = if let savedTarget { savedTarget } else { await targetCapture?.value ?? .manual(.unknownTarget) }
            try checkSession(operation)
            phase = .inserting
            try await dictations.recordInsertion(saved, outcome: .attemptedUnverified, lease: lease)
            try checkSession(operation)
            let isTrial = onboardingTrial?.permitsVerification(recording: saved, target: target) == true
            let outcome = try await deliver(text, method: settings.method, restore: settings.restore, target: target,
                                            verify: settings.verify, relaxedTarget: settings.relaxedTarget,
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
            // Only confirmed text can be submitted. Persistence above can
            // suspend, so check the current field again just before Return.
            var canSubmit: Bool {
                settings.verify && ((submit && settings.modifier) || (voiceSubmit && settings.voiceCommands))
            }
            var submitted = false
            if canSubmit, !isTrial, outcome == .inserted,
               case .target(let destination) = target, destination.caretTracked {
                let client = insertionClient ?? (systemIntegration ? InsertionClient.system : nil)
                let recapture = client?.recapture ?? client?.capture ?? captureInsertionTarget
                let current = await TextInjector.boundedTarget(timeout: .milliseconds(500), capture: recapture)
                try checkSession(operation)
                if canSubmit, case .target(let field) = current,
                   destination.canSubmit(field, insertedUTF16: text.utf16.count) {
                    submitted = pressReturn(destination.pid)
                }
            }
            showOutcome(outcome, text: text, submitted: submitted)
        } else { transient(String(localized: "Text ready in Dictations")) }
        if systemIntegration, self === AppState.shared, analyticsFinishedOperation != operation {
            analyticsFinishedOperation = operation
            AnalyticsClient.shared.recordDictation(trial: analyticsTrial, delivery: analyticsDelivery)
        }
        await dictations.finish(saved, insertionRequested: false, lease: lease)
        try checkSession(operation)
    }

    /// One insertion attempt with the session's leases; shared by dictation and
    /// Paste Last Dictation.
    private func deliver(_ text: String, method: TextInjector.Method, restore: Bool, target: InsertionDestination,
                         verify: Bool, relaxedTarget: Bool, operation: UUID, trialRecording: UUID? = nil) async throws -> InsertionOutcome {
        let execution = SessionLease()
        insertionLease = execution
        typingProgress = method == .type ? .init(sentUTF16: 0, totalUTF16: text.utf16.count) : nil
        let consent = SessionLease()
        verificationLease = consent
        let trialVerification = trialRecording.map { onboardingTrial?.permitsVerification(recording: $0, target: target) == true } ?? false
        let requested = (verify && verifyInsertedText) || trialVerification
        if !requested { consent.cancel() }
        if systemIntegration, case .target(let destination) = target {
            await reclaimFocus(for: destination.pid)
            try checkSession(operation)
        }
        let currentlyAllowed = requested && (try? consent.check()) != nil
        let outcome: InsertionOutcome
        if let insertText { outcome = try await insertText(text, method, restore, target, currentlyAllowed) }
        else {
            outcome = try await TextInjector.insert(text, method: method, restoreClipboard: restore,
                target: target, verify: currentlyAllowed, verificationLease: consent, client: insertionClient,
                executionLease: execution, relaxedTarget: relaxedTarget && insertionReliability.relaxedTarget,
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
            dictations.warning = String(localized: "The previous clipboard could not be restored. Check the destination and use Restore Previous Clipboard in Dictations.")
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
        let relaxedTarget = insertionReliability.relaxedTarget
        sessionID = operation; savedSessionID = nil
        hudWork?.cancel(); hudResult = .none
        if systemIntegration { HUDPanel.shared.beginSession(mode: overlayMode == .hidden ? .hidden : .bottom) }
        phase = .inserting
        finishWork = Task { [self] in
            do {
                let target = await TextInjector.boundedTarget(timeout: targetCaptureTimeout, capture: captureInsertionTarget)
                try checkSession(operation)
                let outcome = try await deliver(text, method: method, restore: restore, target: target,
                                                verify: verify, relaxedTarget: relaxedTarget, operation: operation)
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

    /// Use the existing neutral notice when the recipient did not confirm delivery.
    private func showOutcome(_ outcome: InsertionOutcome, text: String, submitted: Bool = false) {
        if outcome == .attemptedUnverified {
            show(.notice(outcome.shortMessage))
        } else if let action = NeedsAction(outcome, text: text) {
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

    func copy(_ record: SavedDictation) {
        guard let text = record.bestText else { transient(String(localized: "No dictation to copy")); return }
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
        // A manual retry takes ownership of this row. A late download callback
        // must never recognize it a second time or insert it into the old target.
        if let pending = pendingModelSession, pending.id == record.id {
            pendingModelSession = nil
            pending.lease?.cancel()
        }
        let saved = record.config
        let config = TranscriptionConfig(provider: saved.provider, modelID: saved.model, language: saved.language,
            openAI: .init(baseURL: saved.endpoint ?? "https://api.openai.com/v1", apiKey: openAIKey, model: saved.model, language: saved.language),
            deepgram: .init(apiKey: deepgramKey, model: saved.model, language: saved.language, baseURL: saved.endpoint))
        // Explicit retry keeps the saved engine identity but uses the dictionary
        // and processing options at the click. No private settings go into history.
        let settings = SessionSettings(self, config: config)
        let operation = UUID()
        let lease = SessionLease()
        recoveryLease = lease
        sessionID = operation; savedSessionID = record.id; activeSettings = settings
        phase = .transcribing; hudWork?.cancel(); hudResult = .none
        finishWork = Task { [self] in
            do {
                try checkSession(operation)
                try await dictations.recognizing(record.id, lease: lease); try checkSession(operation)
                guard let store = dictations.store else { throw SessionStoreError.missing }
                let audio = try await store.audio(record.id); try checkSession(operation)
                try await recognizeAndSave(audio, settings: settings, operation: operation, saved: record.id,
                                           insert: false, startAttempt: false)
            } catch is CancellationError {
                guard sessionID == operation else { return }
                cancelDictation()
            } catch {
                guard sessionID == operation, !Task.isCancelled else { return }
                fail(error.localizedDescription, code: DictationLibrary.failureCode(error))
            }
            guard sessionID == operation else { return }
            sessionID = nil; savedSessionID = nil; activeSettings = nil; phase = .idle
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
        return try await transcriptionCoordinator.recognize(
            recording,
            config: config,
            localConfig: localPipelineConfig(for: config),
            activeDeepgram: deepgram
        ).result.text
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
                hardware: transcriptionCoordinator.localPipelineDependencies.hardware
            )
        )
    }

    private func recognizeSpeech(
        _ recording: AudioRecorder.Recording,
        config: TranscriptionConfig,
        localConfig: LocalPipelineConfig,
        manualRetry: Bool = false
    ) async throws -> DictationTranscriptionCoordinator.RecognitionOutcome {
        try await transcriptionCoordinator.recognize(
            recording,
            config: config,
            localConfig: localConfig,
            activeDeepgram: deepgram,
            manualRetry: manualRetry
        )
    }

    private func refineRecognizedText(
        _ primaryText: String,
        preparedLocalAudio: PreparedLocalAudio?,
        config: TranscriptionConfig,
        localConfig: LocalPipelineConfig
    ) async throws -> String {
        try await transcriptionCoordinator.refine(
            primaryText,
            preparedLocalAudio: preparedLocalAudio,
            config: config,
            localConfig: localConfig
        )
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

    // MARK: - HUD & Interruption Handling

    private func audioInterrupted(_ reason: AudioInterruption) {
        microphoneMonitor.handleInterruption(reason)
        guard isAudioCaptureActive, sessionID != nil else { return }
        fail(reason.message + " " + String(localized: "Available audio is in Dictations. Use Recognize Again to recover it."), code: reason.code, interrupted: true)
    }

    func handleModelDownloadEnded(modelID: String, completed: Bool) {
        if simulatedDownloadingModel?.id == modelID {
            simulatedDownloadingModel = nil
        }
        guard let pending = pendingModelSession, pending.settings.config.modelID == modelID else { return }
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
        activeSettings = pending.settings
        phase = .transcribing
        hudWork?.cancel()
        hudResult = .none
        finishWork = Task { [self] in
            do {
                try await recognizeAndSave(
                    pending.recording,
                    settings: pending.settings,
                    operation: operation,
                    saved: pending.id,
                    insert: true,
                    target: pending.target,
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
            activeSettings = nil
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

    private func fail(_ message: String, code: String = "recognition", interrupted: Bool = false, problem: Problem? = nil) {
        if systemIntegration, self === AppState.shared, let saved = savedSessionID {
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
        activeSettings = nil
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

    /// "Local Whisper · small" for the overlay's slow-recognition hint.
    var activeEngineLabel: String {
        (activeSettings?.config ?? transcriptionConfig).engineLabel
    }

    /// Reads the caret/field rects once; the overlay never follows the pointer.
    private func placeOverlay(near destination: InsertionDestination, session id: UUID) async {
        guard sessionID == id else { return }
        var anchor = OverlayAnchor.screen(near: nil)
        if case .target(let target) = destination {
            let rects = await target.overlayRects()
            let screens = NSScreen.screens.map { OverlayScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
            anchor = OverlayPlacement.anchor(caretAX: rects.caret, fieldAX: rects.field, screens: screens)
        }
        guard sessionID == id else { return }
        HUDPanel.shared.setAnchor(anchor)
    }

    // MARK: - Persistence

    private func persist(_ value: Any, _ key: String) {
        guard !suppressPersist, systemIntegration else { return }
        AppSettingsPersistence.set(value, key: key)
    }

    private func persistHotkey(_ hotkey: Hotkey?, _ key: String) {
        guard !suppressPersist, systemIntegration else { return }
        AppSettingsPersistence.setHotkey(hotkey, key: key)
    }

    private func load() {
        AppSettingsPersistence.load(into: self)
    }

    private func reregisterHotkeys() {
        guard !suppressPersist, systemIntegration else { return }
        let errors = HotkeyManager.shared.register(toggle: toggleHotkey,
                                                   pushToTalk: hotkeyMode == .separateKeys ? pushToTalkHotkey : nil,
                                                   pasteLast: pasteLastHotkey,
                                                   commandPalette: commandPaletteHotkey)
        shortcutConflicts = HotkeyManager.shared.conflicts
        shortcutError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        syncCancelHotkey()
    }

    private func applyLoginItem() {
        guard !suppressPersist, systemIntegration else { return }
        AppSettingsPersistence.applyLoginItem(enabled: launchAtLogin)
    }

    private func saveKey(_ value: String, key: String) -> String? {
        guard !suppressPersist, systemIntegration else { return nil }
        return AppSettingsPersistence.saveKey(value, key: key)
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
        if let pending = pendingModelSession {
            pendingModelSession = nil
            pending.lease?.cancel()
            dictations.store?.preserveOnExit(pending.id, recording: nil)
        }
        activeSettings = nil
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
