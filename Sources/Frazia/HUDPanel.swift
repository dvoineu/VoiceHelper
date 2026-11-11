import AppKit
import Combine
import SwiftUI

/// Floating dictation overlay. Its position is chosen once per dictation —
/// caret, then focused field, then the bottom of the screen — and never
/// follows the pointer. Size changes keep the top-left corner when it fits.
@MainActor
final class HUDPanel {
    static let shared = HUDPanel()

    let panel: NSPanel
    private var isShown = false
    private var revealed = false
    private var awaitingAnchor = false
    private var anchor: OverlayAnchor = .screen(near: nil)
    private var topLeft: CGPoint?
    private var placementScreen: OverlayScreen?
    private var revealWork: DispatchWorkItem?
    private let screenProvider: @MainActor () -> [OverlayScreen]

    init(state: AppState? = nil, screenProvider: @escaping @MainActor () -> [OverlayScreen] = {
        NSScreen.screens.map { OverlayScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }) {
        self.screenProvider = screenProvider
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        panel.becomesKeyOnlyIfNeeded = true
        let host = HUDHostingView(rootView: HUDView(state: state ?? .shared, onSizeChange: { [weak self] in self?.resize(to: $0) }))
        host.autoresizingMask = [.width, .height]
        host.frame = NSRect(x: 0, y: 0, width: 380, height: 72)
        panel.contentView = host
    }

    nonisolated static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A new dictation: forget the last position. Near-text mode waits briefly
    /// for the target so a fast capture shows the overlay at the caret at once.
    func beginSession(mode: OverlayMode) {
        anchor = .screen(near: nil)
        topLeft = nil
        placementScreen = nil
        awaitingAnchor = mode == .nearText
        if revealed { place(animated: false) }
    }

    /// Called once per dictation when the target's rects are known.
    func setAnchor(_ next: OverlayAnchor) {
        guard awaitingAnchor else { return }
        awaitingAnchor = false
        anchor = next
        trace("overlay anchor: \(next.name)")
        if revealed { place(animated: !Self.reduceMotion) }
        else if isShown { revealWork?.cancel(); reveal() }
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        if awaitingAnchor {
            let work = DispatchWorkItem { [weak self] in self?.reveal() }
            revealWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + OverlayPlacement.directPlacementWindow, execute: work)
        } else {
            reveal()
        }
    }

    func hide() {
        revealWork?.cancel(); revealWork = nil
        guard isShown else { return }
        isShown = false
        guard revealed else { return }
        revealed = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.reduceMotion ? 0 : 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { [self] in
                guard !self.isShown else { return }
                self.panel.orderOut(nil)
                self.topLeft = nil
                self.anchor = .screen(near: nil)
            }
        })
    }

    /// Keep the panel inside its original screen as its content changes size.
    func resize(to size: CGSize) {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return }
        let corner = topLeft ?? CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        var frame = NSRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height)
        if let screen = placementScreen {
            frame = OverlayPlacement.frame(topLeft: corner, size: size, in: screen.visibleFrame)
        }
        topLeft = CGPoint(x: frame.minX, y: frame.maxY)
        // NSHostingView can update the window size before this callback. Even
        // then its position still needs clamping; compare the entire frame.
        guard panel.frame != frame else { return }
        // Resizing the window also resizes its content view. Updating the host
        // first would temporarily put drawing and hit testing in different frames.
        defer { panel.invalidateShadow() }
        guard revealed, panel.screen != nil, !Self.reduceMotion else { panel.setFrame(frame, display: true); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func reveal() {
        revealWork = nil
        guard isShown, !revealed else { return }
        awaitingAnchor = false
        revealed = true
        place(animated: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.reduceMotion ? 0 : 0.15
            panel.animator().alphaValue = 1
        }
    }

    private func place(animated: Bool) {
        let screens = screenProvider()
        let pointer = NSEvent.mouseLocation
        let fallback = screens.first { $0.frame.contains(pointer) }
        let size = panel.frame.size
        let corner = OverlayPlacement.topLeft(for: anchor, size: size, screens: screens, fallback: fallback)
        placementScreen = OverlayPlacement.screen(containing: anchor.rect, screens: screens, fallback: fallback)
        let frame = placementScreen.map { OverlayPlacement.frame(topLeft: corner, size: size, in: $0.visibleFrame) }
            ?? CGRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height)
        topLeft = CGPoint(x: frame.minX, y: frame.maxY)
        let origin = frame.origin
        guard animated else { panel.setFrameOrigin(origin); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().setFrameOrigin(origin)
        }
    }

    /// VoiceOver hears state changes without the overlay taking focus.
    func announce(_ text: String) {
        guard !text.isEmpty else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func trace(_ message: String) {
        if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1" { log(message) }
    }
}

/// Clicks reach the overlay's buttons without activating Frazia, so the
/// target app keeps focus. Hover is tracked here because a non-key panel gets
/// no SwiftUI hover events.
final class HUDHostingView<Content: View>: NSHostingView<Content> {
    private var hoverArea: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); HUDInteraction.shared.hovering = true }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); HUDInteraction.shared.hovering = false }
}

@MainActor
final class HUDInteraction: ObservableObject {
    static let shared = HUDInteraction()
    @Published var hovering = false
}

private struct HUDSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

/// A decorative AppKit view must never become the mouse event's hit view.
final class HUDMaterialView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct HUDBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = HUDMaterialView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Compact capsule while recording or working; a 360 pt card for live text,
/// errors and actions. Only the recording dot and errors are red.
struct HUDView: View {
    @ObservedObject private var state: AppState
    @ObservedObject private var levels: LevelHistory
    @ObservedObject private var interaction = HUDInteraction.shared
    /// Keeps the download card's progress live while a dictation waits for the model.
    @ObservedObject private var models = ModelStore.shared
    @Environment(\.colorSchemeContrast) private var contrast
    private let onSizeChange: @MainActor (CGSize) -> Void

    @MainActor
    init(state: AppState, onSizeChange: @escaping @MainActor (CGSize) -> Void) {
        self.state = state
        self.levels = state.levels
        self.onSizeChange = onSizeChange
    }

    static let cardWidth: CGFloat = 360

    var body: some View {
        content
            .padding(.horizontal, isCard ? 14 : 12)
            .padding(.vertical, isCard ? 12 : 0)
            .frame(height: isCard ? nil : 32)
            .frame(width: isCard ? Self.cardWidth : nil)
            .fixedSize()
            .background(
                ZStack {
                    HUDBackground()
                        .allowsHitTesting(false)
                    // Cards carry text the user must read: an opaque surface
                    // keeps it legible over any window, dark IDEs included.
                    if isCard { Color(nsColor: .windowBackgroundColor) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isAttentionCard ? 1.5 : 1)
            )
            .background(GeometryReader { Color.clear.preference(key: HUDSizeKey.self, value: $0.size) })
            .onPreferenceChange(HUDSizeKey.self) { size in Task { @MainActor in onSizeChange(size) } }
            .accessibilityElement(children: .contain)
    }

    private var isAttentionCard: Bool {
        if case .needsAction = state.hudResult { return true }
        return false
    }

    private var borderColor: Color {
        if isAttentionCard { return Tone.attention.color.opacity(contrast == .increased ? 1 : 0.7) }
        return Color.primary.opacity(contrast == .increased ? 0.45 : 0.1)
    }

    private var isCard: Bool {
        switch state.hudResult {
        case .failure, .needsAction, .problem: return true
        default: break
        }
        return state.phase == .recording && !state.interimText.isEmpty
    }

    @ViewBuilder private var content: some View {
        switch state.hudResult {
        case .failure(let message):
            failureCard(message)
        case .needsAction(let action):
            actionCard(action)
        case .problem(let problem):
            problemCard(problem)
        case .copied(let noField):
            capsule {
                Image(systemName: "doc.on.doc").foregroundStyle(Tone.accent.color)
            } label: {
                Text(noField ? String(localized: "Copied · ⌘V to paste") : String(localized: "Copied"))
            }
        case .inserted:
            capsule { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Tone.success.color) } label: {
                Text(state.hudMessage)
            }
        case .notice(let message):
            capsule { Image(systemName: "info.circle").foregroundColor(.secondary) } label: { Text(message).lineLimit(1) }
        case .none:
            switch state.phase {
            case .recording:
                if state.interimText.isEmpty { recordingRow } else { liveTextCard }
            case .transcribing:
                capsule { ThinkingDots() } label: {
                    TimelineView(.periodic(from: state.phaseChangedAt, by: 1)) { context in
                        HStack(spacing: 6) {
                            Text(String(localized: "Recognizing…"))
                            if context.date.timeIntervalSince(state.phaseChangedAt) >= 3 {
                                Text(state.activeEngineLabel).foregroundColor(.secondary).lineLimit(1)
                            }
                            KeyCap("esc")
                        }
                    }
                }
            case .inserting:
                capsule { ProgressView().controlSize(.small) } label: { Text(String(localized: "Inserting text…")) }
            case .idle:
                EmptyView()
            }
        }
    }

    private func capsule<Icon: View, Label: View>(@ViewBuilder icon: () -> Icon, @ViewBuilder label: () -> Label) -> some View {
        HStack(spacing: 8) {
            icon().frame(width: 16)
            label().font(.system(size: 12, weight: .medium))
        }
    }

    private var recordingRow: some View {
        HStack(spacing: 8) {
            RecordingDot()
            Waveform(values: levels.values).frame(width: 64, height: 18)
            TimelineView(.periodic(from: state.recordingStartedAt, by: 1)) { context in
                Text(Self.timer(since: state.recordingStartedAt, now: context.date))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            if !state.recordingHint.isEmpty, !interaction.hovering {
                if state.recordingHintShowsKeyCap, let key = state.toggleHotkey {
                    HStack(spacing: 4) {
                        KeyCap(key.keyCapDisplay)
                        Text(String(localized: "to stop"))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(state.recordingHint).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                }
            }
            if let remaining = state.autoStopProgress {
                // Shrinks during the last 0.7 s before an auto-stop; speech resets it.
                Circle().trim(from: 0, to: remaining)
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 12, height: 12)
                    .accessibilityLabel(Text(String(localized: "Stopping after the pause")))
            }
            if state.submitArmed {
                Text(String(localized: "↩ send")).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
            }
            if interaction.hovering {
                HUDButton(systemImage: "stop.fill", label: String(localized: "Stop and insert")) { state.finishDictation() }
                HUDButton(systemImage: "xmark", label: String(localized: "Cancel")) { state.cancelDictation() }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(String(localized: "Recording")))
    }

    private var liveTextCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            recordingRow
            Text(state.interimText)
                .font(.system(size: 12))
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask(LinearGradient(colors: [.black.opacity(0.35), .black], startPoint: .top, endPoint: .center))
        }
    }

    private func failureCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Tone.failure.color)
            VStack(alignment: .leading, spacing: 3) {
                Text(message).font(.system(size: 12, weight: .semibold)).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(String(localized: "Press esc to close")).font(.system(size: 11)).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            HUDButton(systemImage: "xmark", label: String(localized: "Close")) { state.dismissHUD() }
        }
    }

    /// Amber card that keeps the text until the user acts or presses Esc.
    /// Everything readable sits on an opaque surface in label colours; amber
    /// marks only the icon and the border, never body text.
    private func actionCard(_ action: AppState.NeedsAction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Tone.attention.color)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Tone.attention.fill))
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title).font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(action.detail).font(.system(size: 12))
                        .foregroundColor(.primary.opacity(contrast == .increased ? 0.9 : 0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HUDButton(systemImage: "xmark", label: String(localized: "Close")) { state.dismissHUD() }
            }
            Text(action.text)
                .font(.system(size: 13))
                .foregroundColor(.primary)
                .lineLimit(3)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
                .accessibilityLabel(Text(action.text))
            if let warning = action.warning {
                Label {
                    Text(warning).font(.system(size: 11)).foregroundColor(.primary.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Tone.attention.color)
                }
            }
            HStack(spacing: 8) {
                if action.opensAccessibilitySettings {
                    Button(String(localized: "Open Accessibility Settings")) { state.pasteFromCard() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else if !action.partial {
                    Button(pasteHereTitle) { state.pasteFromCard() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                Button(action.partial ? String(localized: "Copy All") : String(localized: "Copy")) { state.copyFromCard() }
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
            }
            .controlSize(.regular)
        }
        .accessibilityElement(children: .contain)
    }

    private func problemCard(_ problem: AppState.Problem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: problem.symbol)
                    .foregroundStyle(problem.tone.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(problemTitle(problem))
                        .font(.system(size: 12, weight: .semibold))
                    Text(problem.detail)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HUDButton(systemImage: "xmark", label: String(localized: "Close")) { state.dismissHUD() }
            }

            switch problem.kind {
            case .noSpeech:
                HStack(spacing: 8) {
                    Button(String(localized: "Check Microphone")) {
                        state.openSettings(tab: .microphone)
                    }
                    .keyboardShortcut(.defaultAction)
                    Menu(String(localized: "Change Microphone")) {
                        Button(AppDelegate.autoMicrophoneTitle(state.audioDevices)) {
                            state.audioDevices.selectedUID = ""
                            state.dismissHUD()
                        }
                        ForEach(state.audioDevices.snapshot.orderedForPicker) { input in
                            Button(input.displayName) {
                                state.audioDevices.selectedUID = input.uid
                                state.dismissHUD()
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
            case .microphoneDenied:
                HStack(spacing: 8) {
                    Button(String(localized: "Open Settings")) {
                        Permissions.openSystemSettings(.microphone)
                        state.dismissHUD()
                    }
                    .keyboardShortcut(.defaultAction)
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
            case .modelDownloading(let progress, let model):
                ProgressView(value: liveProgress(model: model, fallback: progress))
                    .controlSize(.small)
            case .modelMissing(let model):
                HStack(spacing: 8) {
                    Button(String(localized: "Download \(model)")) {
                        state.downloadMissingModelFromHUD(model)
                    }
                    .keyboardShortcut(.defaultAction)
                    Button(String(localized: "Use Cloud")) {
                        state.openSettings(tab: .recognition)
                    }
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func liveProgress(model: String, fallback: Double) -> Double {
        return state.downloadingProgress(for: model) ?? fallback
    }

    private func problemTitle(_ problem: AppState.Problem) -> String {
        guard case .modelDownloading(let progress, let model) = problem.kind else { return problem.title }
        let percent = Int((liveProgress(model: model, fallback: progress) * 100).rounded())
        return "\(problem.title) · \(percent)%"
    }

    private var pasteHereTitle: String {
        let base = String(localized: "Paste Here")
        guard let key = state.pasteLastHotkey else { return base }
        return "\(base) \(key.display)"
    }

    nonisolated static func timer(since start: Date, now: Date) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", elapsed / 60, elapsed % 60)
    }
}

struct HUDButton: View {
    let systemImage: String
    let label: String
    var prominent = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(Text(label))
    }
}

private struct RecordingDot: View {
    @State private var pulse = false
    var body: some View {
        Circle().fill(Tone.recording.color).frame(width: 8, height: 8)
            .opacity(pulse ? 0.45 : 1)
            .onAppear {
                guard !HUDPanel.reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
            }
            .accessibilityHidden(true)
    }
}

/// Bars from the real level history, newest on the right.
private struct Waveform: View {
    let values: [Float]
    var body: some View {
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Capsule().fill(Color.primary.opacity(0.75))
                    .frame(width: 1.5, height: 2 + 16 * CGFloat(value))
            }
        }
        .animation(HUDPanel.reduceMotion ? nil : .linear(duration: 0.05), value: values)
        .accessibilityHidden(true)
    }
}

private struct ThinkingDots: View {
    @State private var phase = 0
    private let timer = Timer.publish(every: 0.35, on: .main, in: .common).autoconnect()
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Circle().fill(Color.secondary).frame(width: 4, height: 4)
                    .opacity(HUDPanel.reduceMotion || index == phase ? 1 : 0.35)
            }
        }
        .onReceive(timer) { _ in phase = (phase + 1) % 3 }
        .accessibilityHidden(true)
    }
}
