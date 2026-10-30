import AppKit
import SwiftUI

/// Floating dictation overlay. Its position is chosen once per dictation —
/// caret, then focused field, then the bottom of the screen — and never
/// follows the pointer. Size changes keep the top-left corner in place.
@MainActor
final class HUDPanel {
    static let shared = HUDPanel()

    private let panel: NSPanel
    private var isShown = false
    private var revealed = false
    private var awaitingAnchor = false
    private var anchor: OverlayAnchor = .screen(near: nil)
    private var topLeft: CGPoint?
    private var revealWork: DispatchWorkItem?

    private init() {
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

        let host = NSHostingView(rootView: HUDView())
        host.frame = NSRect(x: 0, y: 0, width: 380, height: 72)
        panel.contentView = host
    }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A new dictation: forget the last position. Near-text mode waits briefly
    /// for the target so a fast capture shows the overlay at the caret at once.
    func beginSession(mode: OverlayMode) {
        anchor = .screen(near: nil)
        topLeft = nil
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

    /// Keeps the top-left corner and moves only the bottom and right edges.
    func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0, panel.frame.size != size else { return }
        let corner = topLeft ?? CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        var frame = NSRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height)
        if let screen = screenFor(frame) {
            frame.origin.x = OverlayPlacement.clampX(frame.minX, width: size.width, in: screen.visibleFrame)
        }
        panel.contentView?.frame = NSRect(origin: .zero, size: size)
        guard revealed, !Self.reduceMotion else { panel.setFrame(frame, display: true); return }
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
        let screens = NSScreen.screens.map { OverlayScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let pointer = NSEvent.mouseLocation
        let fallback = NSScreen.screens.first { $0.frame.contains(pointer) }
            .map { OverlayScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let size = panel.frame.size
        let corner = OverlayPlacement.topLeft(for: anchor, size: size, screens: screens, fallback: fallback)
        topLeft = corner
        let origin = NSPoint(x: corner.x, y: corner.y - size.height)
        guard animated else { panel.setFrameOrigin(origin); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().setFrameOrigin(origin)
        }
    }

    private func screenFor(_ frame: NSRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) } ?? NSScreen.screens.first { $0.frame.intersects(frame) }
    }

    private func trace(_ message: String) {
        if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1" { log(message) }
    }
}

struct HUDView: View {
    @ObservedObject private var state = AppState.shared

    var body: some View {
        HStack(spacing: 12) {
            icon
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(headline)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if state.phase == .recording {
                        Text(timerText)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(state.hudIsError ? Color.red.opacity(0.9) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if state.phase == .recording {
                waveform
                    .frame(width: 56, height: 26)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 380, height: 72)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private var headline: String {
        if !state.hudMessage.isEmpty { return state.hudIsError ? "Dictation failed" : "Done" }
        switch state.phase {
        case .recording: return "Listening…"
        case .transcribing: return "Transcribing…"
        case .inserting: return String(localized: "Inserting text…")
        case .idle: return "VoiceHelper"
        }
    }

    private var detail: String {
        if !state.hudMessage.isEmpty { return state.hudMessage }
        if state.phase == .recording {
            return state.interimText.isEmpty ? (state.phase == .recording ? "Speak now — Esc to cancel" : "") : state.interimText
        }
        if state.phase == .transcribing || state.phase == .inserting { return String(localized: "Esc to cancel") }
        return ""
    }

    private var icon: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.15))
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
        }
    }

    private var tint: Color {
        if state.hudIsError { return .red }
        switch state.phase {
        case .recording: return .red
        case .transcribing, .inserting: return .orange
        case .idle: return state.hudMessage.isEmpty ? .secondary : .green
        }
    }

    private var iconName: String {
        if !state.hudMessage.isEmpty { return state.hudIsError ? "exclamationmark" : "checkmark" }
        switch state.phase {
        case .recording: return "mic.fill"
        case .transcribing: return "waveform.and.magnifyingglass"
        case .inserting: return "text.cursor"
        case .idle: return "mic"
        }
    }

    private var timerText: String {
        let elapsed = max(0, Date().timeIntervalSince(state.recordingStartedAt))
        let minutes = Int(elapsed) / 60
        let seconds = Int(elapsed) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private var waveform: some View {
        let level = CGFloat(min(1, max(0, state.level)))
        return HStack(spacing: 2.5) {
            ForEach(0..<10, id: \.self) { index in
                let weight = 0.35 + 0.65 * CGFloat(sin(Double(index) * 1.7 + 0.6) * 0.5 + 0.5)
                Capsule()
                    .fill(Color.red.opacity(0.85))
                    .frame(width: 3, height: 4 + 18 * level * weight + 2 * (1 - level))
                    .animation(.easeOut(duration: 0.12), value: level)
            }
        }
    }
}
