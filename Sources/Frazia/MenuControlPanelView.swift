import AppKit
import SwiftUI

struct MenuControlPanelView: View {
    struct ViewActions {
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
        var onContentHeightChanged: () -> Void
    }

    @ObservedObject var state: AppState
    @ObservedObject var updates: UpdateController
    @ObservedObject private var models = ModelStore.shared
    let actions: ViewActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @FocusState private var orbFocused: Bool
    @State private var microphoneExpanded = false
    @State private var copiedFeedback: String?

    private var setupProblem: (title: String, section: AppState.SettingsTab)? {
        actions.setupProblem()
    }

    private var isMicrophoneDenied: Bool {
        actions.isMicrophoneDenied()
    }

    private var canToggleDictation: Bool {
        if state.phase == .recording { return true }
        guard state.phase == .idle else { return false }
        if isMicrophoneDenied { return false }
        if state.provider == .local, setupProblem?.section == .recognition { return false }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            statusHeaderRow
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 12) {
                    heroOrbSection

                    if let problem = setupProblem {
                        InlineNotice(
                            tone: .attention,
                            text: problem.title,
                            action: (String(localized: "Open"), { actions.onFixProblem(problem.section) })
                        )
                        .padding(.horizontal, 12)
                    }

                    Divider().padding(.horizontal, 12)

                    scenarioSection
                        .padding(.horizontal, 12)

                    languageChipsSection
                        .padding(.horizontal, 12)

                    microphoneSection
                        .padding(.horizontal, 12)

                    Divider().padding(.horizontal, 12)

                    recentDictationsSection
                        .padding(.horizontal, 12)
                }
                .padding(.bottom, 10)
            }
            .frame(maxHeight: 580)

            Divider()

            footerToolbar
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(width: MenuPanelPlacement.panelWidth)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(colorSchemeContrast == .increased ? 0.35 : 0.14),
                    lineWidth: colorSchemeContrast == .increased ? 1.5 : 1
                )
        )
        .overlay(alignment: .bottom) {
            if let copiedFeedback {
                Text(copiedFeedback)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75))
                    .padding(.bottom, 48)
                    .transition(.opacity)
            }
        }
        .onAppear {
            orbFocused = true
        }
        .onChange(of: microphoneExpanded) { expanded in
            reconcilePanelMicMonitor(expanded: expanded)
            actions.onContentHeightChanged()
        }
        .onChange(of: state.phase) { phase in
            if phase != .idle {
                state.stopMicrophoneTest()
            } else if microphoneExpanded {
                reconcilePanelMicMonitor(expanded: true)
            }
        }
        .onChange(of: state.audioDevices.selectedUID) { _ in
            if microphoneExpanded, state.phase == .idle {
                state.stopMicrophoneTest()
                reconcilePanelMicMonitor(expanded: true)
            }
        }
        .onDisappear {
            microphoneExpanded = false
            state.stopMicrophoneTest()
        }
    }

    @ViewBuilder
    private var panelBackground: some View {
        if reduceTransparency {
            Color(nsColor: .windowBackgroundColor)
        } else {
            Rectangle().fill(.regularMaterial)
        }
    }

    // MARK: - Header & Hero Orb (#215)

    private var statusHeaderRow: some View {
        let header = MenuPanelModel.statusHeader(
            phase: state.phase,
            provider: state.provider,
            hasSetupProblem: setupProblem != nil
        )
        return HStack(spacing: 7) {
            Circle()
                .fill(header.tone.color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(header.text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let hotkey = state.toggleHotkey {
                KeyCap(hotkey.keyCapDisplay)
            }
        }
    }

    private var heroOrbSection: some View {
        VStack(spacing: 8) {
            ZStack {
                if state.phase == .recording && !reduceMotion {
                    TimelineView(.periodic(from: .now, by: 1.0 / 15.0)) { context in
                        OrbLevelRing(
                            level: state.level,
                            isRecording: true,
                            phase: context.date.timeIntervalSinceReferenceDate
                        )
                    }
                    .frame(width: 108, height: 108)
                    .allowsHitTesting(false)
                } else {
                    OrbLevelRing(
                        level: state.phase == .recording ? state.level : 0,
                        isRecording: state.phase == .recording,
                        phase: 0
                    )
                    .frame(width: 108, height: 108)
                    .allowsHitTesting(false)
                }

                Button(action: actions.onToggleDictation) {
                    ZStack {
                        Circle()
                            .fill(orbGradient)
                            .frame(width: 68, height: 68)
                            .shadow(color: orbShadowColor, radius: 10, y: 4)

                        switch state.phase {
                        case .idle:
                            Image(systemName: "mic.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(.white)
                        case .recording:
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(.white)
                                .frame(width: 20, height: 20)
                        case .transcribing, .inserting:
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canToggleDictation)
                .focused($orbFocused)
                .accessibilityLabel(Text(orbTitle))
                .accessibilityHint(Text(state.toggleHotkey?.keyCapDisplay ?? ""))
            }

            if state.phase == .recording {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    let elapsed = max(0, Int(context.date.timeIntervalSince(state.recordingStartedAt)))
                    Text(StatusBarIconRenderer.formattedElapsed(elapsed))
                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 8) {
                    Button(String(localized: "Done")) { actions.onToggleDictation() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button(String(localized: "Cancel")) { actions.onCancelDictation() }
                        .controlSize(.small)
                }
            } else if state.phase == .transcribing || state.phase == .inserting {
                Text(orbTitle)
                    .font(.subheadline.weight(.semibold))
                Button(String(localized: "Cancel")) { actions.onCancelDictation() }
                    .controlSize(.small)
            } else {
                Text(orbTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canToggleDictation ? .primary : .secondary)
                if let hotkey = state.toggleHotkey {
                    Text(String(localized: "or press \(hotkey.display) in any app"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private var orbTitle: String {
        switch state.phase {
        case .idle: return String(localized: "Start Dictation")
        case .recording: return String(localized: "Stop Dictation")
        case .transcribing: return String(localized: "Recognizing…")
        case .inserting: return String(localized: "Inserting text…")
        }
    }

    private var orbGradient: LinearGradient {
        if !canToggleDictation && state.phase == .idle {
            return LinearGradient(colors: [Color.secondary.opacity(0.45), Color.secondary.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        switch state.phase {
        case .recording:
            return LinearGradient(colors: [Tone.recording.color.opacity(0.95), Tone.recording.color], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .idle, .transcribing, .inserting:
            return LinearGradient(colors: [Tone.accent.color, Tone.accent.color.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var orbShadowColor: Color {
        if !canToggleDictation && state.phase == .idle { return .clear }
        return (state.phase == .recording ? Tone.recording.color : Tone.accent.color).opacity(0.32)
    }

    // MARK: - Scenario Cards (#216)

    @ViewBuilder
    private var scenarioSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(String(localized: "Recognition mode"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if state.provider == .local {
                    let activeModelName = models.model(for: state.localModelID)?.displayName ?? state.localModelID
                    Text(activeModelName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            if state.provider == .local {
                let hardware = MacHardware.current
                let activePreset = state.activeLocalPreset(hardware: hardware, isDownloaded: { models.isDownloaded($0) })
                let batch = models.presetDownload.map { ($0.preset, $0.overallProgress) }
                let cards = MenuScenarioCardModel.makeAll(
                    hardware: hardware,
                    activePreset: activePreset,
                    isDownloaded: { models.isDownloaded($0) },
                    remainingDownloadBytes: { models.remainingDownloadBytes(for: $0) },
                    activeDownload: batch
                )
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(cards) { card in
                        ScenarioCardButton(
                            card: card,
                            disabled: state.phase != .idle
                        ) {
                            handleScenarioTap(card)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.provider.shortLabel)
                            .font(.callout.weight(.semibold))
                        Text(state.provider == .openai ? state.openAIModel : state.deepgramModel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(String(localized: "On this Mac")) {
                        state.provider = .local
                    }
                    .controlSize(.small)
                    .disabled(state.phase != .idle)
                    Button(String(localized: "Change…")) {
                        actions.onOpenRecognitionSettings()
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
        }
    }

    private func handleScenarioTap(_ card: MenuScenarioCardModel) {
        switch card.availability {
        case .ready:
            actions.onSelectPreset(card.preset)
        case .needsDownload:
            actions.onOpenRecognitionSettings()
        case .downloading, .unsupported:
            break
        }
    }

    // MARK: - Language Chips (#217)

    private var languageChipsSection: some View {
        let chips = MenuPanelModel.visibleLanguageChips(
            currentCode: state.languageCode,
            recentCodes: state.recentLanguageCodes
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Language"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            HStack(spacing: 5) {
                ForEach(chips) { lang in
                    let isSelected = lang.code == state.languageCode
                    Button {
                        state.languageCode = lang.code
                    } label: {
                        Text(lang.code == "auto" ? String(localized: "Auto") : lang.name)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? Tone.accent.color : Color.primary.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(state.phase != .idle)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }

                Spacer(minLength: 0)

                Menu {
                    ForEach(LanguageChoice.all) { lang in
                        Button {
                            state.languageCode = lang.code
                        } label: {
                            if lang.code == state.languageCode {
                                Label(lang.name, systemImage: "checkmark")
                            } else {
                                Text(lang.name)
                            }
                        }
                    }
                } label: {
                    Text(String(localized: "More…"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(state.phase != .idle)
            }
        }
    }

    // MARK: - Inline Microphone Row & Drawer (#217)

    private var microphoneSection: some View {
        let devices = state.audioDevices
        let currentName = devices.currentInput?.name ?? String(localized: "Unavailable")
        return VStack(spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    microphoneExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "mic")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(currentName)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isMicrophoneDenied {
                        StatusBadge(String(localized: "No access"), tone: .attention)
                    } else if microphoneExpanded || state.phase == .recording {
                        CompactLevelBars(level: state.phase == .recording ? state.level : state.microphoneTestLevel)
                            .frame(width: 56, height: 12)
                    }
                    Image(systemName: microphoneExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .disabled(state.phase != .idle && !microphoneExpanded)
            .accessibilityLabel(Text(String(localized: "Microphone: \(currentName)")))

            if microphoneExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    if !isMicrophoneDenied && state.phase == .idle {
                        HStack(spacing: 8) {
                            LevelMeter(level: state.microphoneTestLevel)
                            StatusBadge(state.microphoneVerdict.title, tone: state.microphoneVerdict.tone)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                    }

                    microphoneOptionRow(
                        title: AppDelegate.autoMicrophoneTitle(devices),
                        isSelected: devices.selectedUID.isEmpty
                    ) {
                        devices.selectedUID = ""
                    }

                    ForEach(devices.snapshot.orderedForPicker) { input in
                        microphoneOptionRow(
                            title: input.displayName,
                            isSelected: input.uid == devices.selectedUID
                        ) {
                            devices.selectedUID = input.uid
                        }
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
            }
        }
    }

    private func microphoneOptionRow(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Tone.accent.color)
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 12)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Tone.accent.fill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state.phase != .idle)
    }

    private func reconcilePanelMicMonitor(expanded: Bool) {
        if expanded && state.phase == .idle && !isMicrophoneDenied {
            state.startMicrophoneMonitor()
        } else {
            state.stopMicrophoneTest()
        }
    }

    // MARK: - Recent Dictations Mini-Feed (#218)

    private var recentDictationsSection: some View {
        let recent = MenuPanelModel.recentDictations(from: state.dictations.records, limit: 3)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(String(localized: "Recent dictations"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if !recent.isEmpty {
                    Text("⌥1–⌥\(recent.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            if recent.isEmpty {
                VStack(spacing: 4) {
                    Text(AppDelegate.emptyDictationHint(toggleHotkey: state.toggleHotkey))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                )
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(recent.enumerated()), id: \.element.id) { index, record in
                        RecentDictationCard(
                            record: record,
                            slotIndex: index,
                            hideText: state.hideDictationTextInPanel,
                            pasteDisabled: state.phase != .idle,
                            onPaste: { actions.onPasteRecord(record) },
                            onCopy: {
                                actions.onCopyRecord(record)
                                showCopiedFeedback(String(localized: "Copied"))
                            }
                        )
                    }
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(MenuPanelModel.retentionCaption(for: state.dictations.retention))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.top, 2)
        }
    }

    private func showCopiedFeedback(_ message: String) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
            copiedFeedback = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                if copiedFeedback == message { copiedFeedback = nil }
            }
        }
    }

    // MARK: - Footer Toolbar (#214)

    private var footerToolbar: some View {
        HStack(spacing: 4) {
            Button(action: actions.onOpenDictations) {
                Label(String(localized: "All Dictations…"), systemImage: "list.bullet")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "All Dictations…"))
            .accessibilityLabel(Text(String(localized: "All Dictations…")))

            Button(action: actions.onOpenSettings) {
                Label(String(localized: "Settings…"), systemImage: "gearshape")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Settings…"))
            .accessibilityLabel(Text(String(localized: "Settings…")))

            Button(action: actions.onOpenCommandPalette) {
                Label(String(localized: "Command Palette…"), systemImage: "magnifyingglass")
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Command Palette…"))
            .accessibilityLabel(Text(String(localized: "Command Palette…")))

            Spacer(minLength: 4)

            if let version = updates.availableUpdateVersion {
                Button(String(localized: "Install Update \(version)…")) {
                    actions.onCheckForUpdates()
                }
                .controlSize(.small)
                .disabled(state.phase != .idle || !updates.canCheckForUpdates)
            }

            Menu {
                if updates.availableUpdateVersion == nil && updates.eligibility.isEnabled {
                    Button(String(localized: "Check for Updates…")) {
                        actions.onCheckForUpdates()
                    }
                    .disabled(state.phase != .idle || !updates.canCheckForUpdates)
                }
                Button(String(localized: "Repeat Initial Setup…")) {
                    actions.onOpenOnboarding()
                }
                .disabled(state.phase != .idle)
                Button(String(localized: "Open Classic Menu")) {
                    actions.onOpenClassicMenu()
                }
                Divider()
                Button(String(localized: "Quit Frazia")) {
                    actions.onQuit()
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15))
                        .frame(width: 28, height: 26)
                    if updates.availableUpdateVersion != nil {
                        Circle()
                            .fill(Tone.success.color)
                            .frame(width: 6, height: 6)
                            .offset(x: -2, y: 2)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(String(localized: "More"))
            .accessibilityLabel(Text(String(localized: "More")))
        }
    }
}

// MARK: - Subviews

private struct OrbLevelRing: View {
    let level: Float
    let isRecording: Bool
    let phase: Double
    private let barCount = 28

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let radius = min(size.width, size.height) * 0.42
            let clamped = level.isFinite ? Double(min(1, max(0, level))) : 0
            let tint = isRecording ? Tone.recording.color.opacity(0.75) : Tone.accent.color.opacity(0.28)

            for index in 0..<barCount {
                let angle = (Double(index) / Double(barCount)) * (.pi * 2)
                let wave = isRecording ? (0.45 + 0.55 * abs(sin(phase * 6.0 + Double(index) * 0.5))) : 0.25
                let length = isRecording ? (5.0 + clamped * 11.0 * wave) : 5.0
                let inner = CGPoint(
                    x: center.x + cos(angle) * radius,
                    y: center.y + sin(angle) * radius
                )
                let outer = CGPoint(
                    x: center.x + cos(angle) * (radius + length),
                    y: center.y + sin(angle) * (radius + length)
                )
                var path = Path()
                path.move(to: inner)
                path.addLine(to: outer)
                context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ScenarioCardButton: View {
    let card: MenuScenarioCardModel
    let disabled: Bool
    let action: () -> Void

    private var isInteractive: Bool {
        guard !disabled else { return false }
        switch card.availability {
        case .ready, .needsDownload: return true
        case .downloading, .unsupported: return false
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: card.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(card.isActive ? Tone.accent.color : .secondary)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    if card.isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Tone.accent.color)
                            .accessibilityHidden(true)
                    } else if case .unsupported(_, let badge) = card.availability {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Tone.attention.color)
                    }
                }

                Text(card.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(card.description)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 2)

                switch card.availability {
                case .ready:
                    HStack(spacing: 4) {
                        pill(card.qualityLabel)
                        pill(card.ramLabel)
                    }
                case .needsDownload(let size):
                    Text(String(localized: "Download \(size)"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Tone.accent.color)
                case .downloading(let progress):
                    ProgressView(value: progress)
                        .controlSize(.mini)
                case .unsupported(let reason, _):
                    Text(reason)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(card.isActive ? Tone.accent.fill : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        card.isActive ? Tone.accent.color : Color.primary.opacity(0.1),
                        lineWidth: card.isActive ? 1.5 : 1
                    )
            )
            .opacity(isInteractive || card.isActive ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(card.isActive ? .isSelected : [])
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

private struct CompactLevelBars: View {
    let level: Float
    private let count = 10

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                let threshold = Float(index + 1) / Float(count)
                let clamped = level.isFinite ? min(1, max(0, level)) : 0
                let active = clamped >= threshold - (0.5 / Float(count))
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(active ? (index < 7 ? Tone.success.color : Tone.attention.color) : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: active ? 11 : 5)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct RecentDictationCard: View {
    let record: SavedDictation
    let slotIndex: Int
    let hideText: Bool
    let pasteDisabled: Bool
    let onPaste: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                appIcon
                Text(metaLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityValue(Text(record.displayStatus))
                    .help(record.displayStatus)
                Spacer(minLength: 4)
                Text("⌥\(slotIndex + 1)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.07)))
            }

            if hideText {
                Text(String(localized: "Text hidden — open Dictations to view"))
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(record.bestText ?? "")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Button(action: onPaste) {
                    Label(String(localized: "Paste"), systemImage: "arrow.right.to.line")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .disabled(pasteDisabled)

                Button(action: onCopy) {
                    Label(String(localized: "Copy"), systemImage: "doc.on.doc")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private var metaLine: String {
        var parts: [String] = []
        if let app = record.targetApp?.name, !app.isEmpty {
            parts.append(app)
        }
        parts.append(record.createdAt.formatted(date: .omitted, time: .shortened))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var appIcon: some View {
        if let bundleID = record.targetApp?.bundleID,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "text.bubble")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)
        }
    }
}
