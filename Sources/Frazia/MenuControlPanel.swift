import AppKit
import Combine
import SwiftUI

// MARK: - Pure Panel Models (#214, #215, #216, #217, #218)

enum MenuPanelPlacement {
    static let panelWidth: CGFloat = 356
    static let maxPanelHeight: CGFloat = 680

    /// Computes a clamped screen-space frame anchored below the status bar item,
    /// staying strictly inside `screenVisibleFrame` across multi-monitor and notch setups.
    static func frame(
        for contentSize: CGSize,
        anchorRect: CGRect?,
        screenVisibleFrame: CGRect,
        margin: CGFloat = 8,
        gapBelowMenuBar: CGFloat = 6
    ) -> CGRect {
        let width = min(contentSize.width, max(240, screenVisibleFrame.width - margin * 2))
        let height = min(contentSize.height, max(220, screenVisibleFrame.height - margin * 2))

        let desiredX: CGFloat
        let desiredTopY: CGFloat
        if let anchor = anchorRect {
            // Right-align gently near the status icon so it feels anchored to the menu bar.
            desiredX = anchor.maxX - width + 24
            desiredTopY = min(anchor.minY - gapBelowMenuBar, screenVisibleFrame.maxY - gapBelowMenuBar)
        } else {
            desiredX = screenVisibleFrame.maxX - width - margin
            desiredTopY = screenVisibleFrame.maxY - gapBelowMenuBar
        }

        let clampedX = min(
            max(desiredX, screenVisibleFrame.minX + margin),
            screenVisibleFrame.maxX - width - margin
        )
        let rawY = desiredTopY - height
        let clampedY = min(
            max(rawY, screenVisibleFrame.minY + margin),
            screenVisibleFrame.maxY - height - margin
        )
        return CGRect(x: floor(clampedX), y: floor(clampedY), width: ceil(width), height: ceil(height))
    }
}

enum MenuPanelModel {
    struct StatusHeader: Equatable, Sendable {
        let text: String
        let tone: Tone
        let showsOfflineBadge: Bool
    }

    static func statusHeader(
        phase: AppState.Phase,
        provider: STTProvider,
        hasSetupProblem: Bool
    ) -> StatusHeader {
        switch phase {
        case .idle:
            if hasSetupProblem {
                return StatusHeader(text: String(localized: "Action needed"), tone: .attention, showsOfflineBadge: false)
            }
            if provider == .local {
                return StatusHeader(text: String(localized: "Ready · works offline"), tone: .success, showsOfflineBadge: true)
            }
            return StatusHeader(
                text: String(localized: "Ready · \(provider.shortLabel)"),
                tone: .accent,
                showsOfflineBadge: false
            )
        case .recording:
            return StatusHeader(text: String(localized: "Recording"), tone: .recording, showsOfflineBadge: false)
        case .transcribing:
            return StatusHeader(text: String(localized: "Recognizing…"), tone: .accent, showsOfflineBadge: false)
        case .inserting:
            return StatusHeader(text: String(localized: "Inserting text…"), tone: .accent, showsOfflineBadge: false)
        }
    }

    /// Always returns "auto" plus up to 3 recent languages (guaranteeing the active language is visible).
    static func visibleLanguageChips(currentCode: String, recentCodes: [String], maxRecent: Int = 3) -> [LanguageChoice] {
        let lookup = Dictionary(uniqueKeysWithValues: LanguageChoice.all.map { ($0.code, $0) })
        var codes: [String] = ["auto"]
        if currentCode != "auto", lookup[currentCode] != nil {
            codes.append(currentCode)
        }
        for code in recentCodes where code != "auto" && lookup[code] != nil && !codes.contains(code) {
            if codes.count >= 1 + maxRecent { break }
            codes.append(code)
        }
        for fallback in ["ru", "en", "de"] where !codes.contains(fallback) {
            if codes.count >= 1 + maxRecent { break }
            codes.append(fallback)
        }
        return codes.compactMap { lookup[$0] }
    }

    /// Up to `limit` newest dictations that have recognized text.
    static func recentDictations(from records: [SavedDictation], limit: Int = 3) -> [SavedDictation] {
        var result: [SavedDictation] = []
        result.reserveCapacity(limit)
        for record in records {
            if let text = record.bestText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(record)
                if result.count == limit { break }
            }
        }
        return result
    }

    /// Honest privacy / storage caption matching the actual `DictationRetention` setting.
    static func retentionCaption(for retention: DictationRetention) -> String {
        switch retention {
        case .off:
            return String(localized: "Kept in memory until you quit Frazia")
        case .oneDay:
            return String(localized: "Saved encrypted on this Mac for 24 hours")
        case .sevenDays:
            return String(localized: "Text saved 7 days, audio 24 hours (encrypted)")
        }
    }
}

struct MenuScenarioCardModel: Identifiable, Equatable, Sendable {
    enum Availability: Equatable, Sendable {
        case ready
        case needsDownload(byteCountLabel: String)
        case downloading(progress: Double)
        case unsupported(reason: String, badge: String)
    }

    let preset: LocalRecognitionPreset
    let title: String
    let description: String
    let qualityLabel: String
    let symbol: String
    let ramLabel: String
    let isActive: Bool
    let isRecommended: Bool
    let availability: Availability

    var id: LocalRecognitionPreset { preset }

    static func makeAll(
        hardware: MacHardware,
        activePreset: LocalRecognitionPreset?,
        isDownloaded: (String) -> Bool,
        remainingDownloadBytes: ([String]) -> Int64,
        activeDownload: (preset: LocalRecognitionPreset, progress: Double)? = nil
    ) -> [MenuScenarioCardModel] {
        let recommended = LocalRecognitionPreset.recommended(for: hardware)
        return LocalRecognitionPreset.allCases.map { preset in
            let spec = preset.resolve(hardware: hardware, isDownloaded: isDownloaded)
            let ramLabel = String(format: "~%.1f GB", spec.estimatedRAMGB)
            let availability: Availability
            if !spec.isSupported {
                let badge = spec.requiresAppleSilicon && !hardware.isAppleSilicon
                    ? String(localized: "Apple Silicon")
                    : String(localized: "\(String(preset.minimumMemoryGB)) GB+ RAM")
                availability = .unsupported(reason: spec.unsupportedReason ?? badge, badge: badge)
            } else if let batch = activeDownload, batch.preset == preset {
                availability = .downloading(progress: batch.progress)
            } else if !spec.missingModelIDs.isEmpty {
                let bytes = remainingDownloadBytes(spec.requiredModelIDs)
                let label = ModelCatalog.formatByteCount(bytes)
                availability = .needsDownload(byteCountLabel: label)
            } else {
                availability = .ready
            }

            return MenuScenarioCardModel(
                preset: preset,
                title: preset.title,
                description: preset.whenToUse,
                qualityLabel: preset.qualityLabel,
                symbol: preset.symbol,
                ramLabel: ramLabel,
                isActive: activePreset == preset && spec.missingModelIDs.isEmpty,
                isRecommended: preset == recommended,
                availability: availability
            )
        }
    }
}

// MARK: - Panel Window & Controller (#214)

final class MenuPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class MenuPanelController {
    struct Actions {
        var setupProblem: () -> (title: String, section: AppState.SettingsTab)?
        var isMicrophoneDenied: () -> Bool
        var onToggleDictation: () -> Void
        var onCancelDictation: () -> Void
        var onFixProblem: (AppState.SettingsTab) -> Void
        var onSelectPreset: (LocalRecognitionPreset) -> Void
        var onOpenRecognitionSettings: () -> Void
        var onPasteRecord: (SavedDictation) -> Void
        var onCopyRecord: (SavedDictation) -> Void
        var onOpenDictations: () -> Void
        var onOpenSettings: () -> Void
        var onOpenCommandPalette: () -> Void
        var onCheckForUpdates: () -> Void
        var onOpenOnboarding: () -> Void
        var onOpenClassicMenu: () -> Void
        var onQuit: () -> Void
    }

    private let state: AppState
    private let updates: UpdateController
    private let actions: Actions
    private(set) var panel: MenuPanelWindow?
    private var host: NSHostingView<MenuControlPanelView>?
    private weak var anchorButton: NSStatusBarButton?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var workspaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var resizeObserver: AnyCancellable?
    private(set) var isShown = false
    var onDismiss: (() -> Void)?

    init(state: AppState, updates: UpdateController, actions: Actions) {
        self.state = state
        self.updates = updates
        self.actions = actions
    }

    func toggle(relativeTo button: NSStatusBarButton?) {
        if isShown {
            close()
        } else {
            show(relativeTo: button)
        }
    }

    func show(relativeTo button: NSStatusBarButton?) {
        anchorButton = button
        if state.microphoneUnavailable { state.audioDevices.scheduleRefresh() }
        ensurePanel()
        guard let panel else { return }
        reposition()
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        isShown = true
        installDismissMonitors()
    }

    func close() {
        guard isShown || panel?.isVisible == true else { return }
        isShown = false
        removeDismissMonitors()
        state.stopMicrophoneTest()
        panel?.orderOut(nil)
        onDismiss?()
    }

    func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard isShown else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Esc cancels active dictation or closes the panel.
        if event.keyCode == 53 {
            if state.phase != .idle {
                actions.onCancelDictation()
            } else {
                close()
            }
            return true
        }

        // ⌘, opens Settings; ⌘Q quits Frazia.
        if modifiers == .command {
            if event.charactersIgnoringModifiers == "," {
                close()
                actions.onOpenSettings()
                return true
            }
            if event.charactersIgnoringModifiers?.lowercased() == "q" {
                close()
                actions.onQuit()
                return true
            }
        }

        // ⌥1 / ⌥2 / ⌥3 paste one of the 3 recent dictations directly.
        if modifiers == .option {
            let slotIndex: Int?
            switch event.keyCode {
            case 18: slotIndex = 0 // 1
            case 19: slotIndex = 1 // 2
            case 20: slotIndex = 2 // 3
            default: slotIndex = nil
            }
            if let slotIndex {
                let recent = MenuPanelModel.recentDictations(from: state.dictations.records, limit: 3)
                if slotIndex < recent.count, state.phase == .idle {
                    let record = recent[slotIndex]
                    close()
                    actions.onPasteRecord(record)
                    return true
                }
            }
        }

        return false
    }

    private func ensurePanel() {
        if panel != nil { return }
        let window = MenuPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: MenuPanelPlacement.panelWidth, height: 540),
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
        window.hidesOnDeactivate = false
        // Exclude the panel (and its dictation previews) from screen capture / screen sharing.
        window.sharingType = .none

        let rootView = MenuControlPanelView(
            state: state,
            updates: updates,
            actions: makePanelViewActions()
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = hostingView

        self.panel = window
        self.host = hostingView

        resizeObserver = Publishers.Merge3(
            state.objectWillChange.map { _ in () },
            state.dictations.objectWillChange.map { _ in () },
            updates.objectWillChange.map { _ in () }
        )
        .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self, self.isShown else { return }
            self.reposition()
        }
    }

    private func makePanelViewActions() -> MenuControlPanelView.ViewActions {
        .init(
            setupProblem: actions.setupProblem,
            isMicrophoneDenied: actions.isMicrophoneDenied,
            onToggleDictation: actions.onToggleDictation,
            onCancelDictation: actions.onCancelDictation,
            onFixProblem: { [weak self] tab in
                self?.close()
                self?.actions.onFixProblem(tab)
            },
            onSelectPreset: actions.onSelectPreset,
            onOpenRecognitionSettings: { [weak self] in
                self?.close()
                self?.actions.onOpenRecognitionSettings()
            },
            onPasteRecord: { [weak self] record in
                self?.close()
                self?.actions.onPasteRecord(record)
            },
            onCopyRecord: actions.onCopyRecord,
            onOpenDictations: { [weak self] in
                self?.close()
                self?.actions.onOpenDictations()
            },
            onOpenSettings: { [weak self] in
                self?.close()
                self?.actions.onOpenSettings()
            },
            onOpenCommandPalette: { [weak self] in
                self?.close()
                self?.actions.onOpenCommandPalette()
            },
            onCheckForUpdates: { [weak self] in
                self?.close()
                self?.actions.onCheckForUpdates()
            },
            onOpenOnboarding: { [weak self] in
                self?.close()
                self?.actions.onOpenOnboarding()
            },
            onOpenClassicMenu: { [weak self] in
                self?.close()
                DispatchQueue.main.async { self?.actions.onOpenClassicMenu() }
            },
            onQuit: { [weak self] in
                self?.close()
                self?.actions.onQuit()
            },
            onContentHeightChanged: { [weak self] in
                guard let self, self.isShown else { return }
                self.reposition()
            }
        )
    }

    func reposition() {
        guard let panel, let host else { return }
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let targetSize = CGSize(
            width: MenuPanelPlacement.panelWidth,
            height: min(max(fitting.height, 260), MenuPanelPlacement.maxPanelHeight)
        )
        let anchorRect: CGRect?
        let screen: NSScreen?
        if let button = anchorButton, let buttonWindow = button.window {
            anchorRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            screen = buttonWindow.screen ?? NSScreen.screens.first { $0.frame.intersects(anchorRect!) } ?? NSScreen.main
        } else {
            anchorRect = nil
            screen = NSScreen.main ?? NSScreen.screens.first
        }
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let frame = MenuPanelPlacement.frame(for: targetSize, anchorRect: anchorRect, screenVisibleFrame: visibleFrame)
        panel.setFrame(frame, display: true)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event) ? nil : event
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if activated?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                Task { @MainActor [weak self] in
                    self?.close()
                }
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isShown else { return }
                self.reposition()
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor); self.globalMouseMonitor = nil }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor); self.localKeyMonitor = nil }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver); self.workspaceObserver = nil }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver); self.screenObserver = nil }
    }

    deinit {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }
}
