import AppKit
import SwiftUI

/// Floating recording pill shown near the caret while dictating:
/// mic state, waveform level, timer and live interim text (Deepgram).
@MainActor
final class HUDPanel {
    static let shared = HUDPanel()

    private let panel: NSPanel
    private var monitor: Any?
    private var isShown = false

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

        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] _ in
            self?.reposition()
        }
    }

    func show() {
        guard !isShown else {
            reposition()
            return
        }
        isShown = true
        reposition()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { [self] in
                guard !self.isShown else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    /// Follows the mouse caret — the overlay sits right above where the text lands.
    private func reposition() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main else { return }

        let mouse = NSEvent.mouseLocation
        let size = panel.frame.size
        let margin: CGFloat = 24

        var x = mouse.x - size.width / 2
        x = max(screen.visibleFrame.minX + margin, min(x, screen.visibleFrame.maxX - size.width - margin))

        // Prefer above the caret; flip below when close to the menu bar.
        var y = mouse.y + 64
        if y + size.height > screen.visibleFrame.maxY - margin {
            y = mouse.y - size.height - 40
        }

        panel.setFrameOrigin(NSPoint(x: x, y: y))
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
                    .foregroundColor(detailColor)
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
        if state.hudNeedsAction { return String(localized: "Insertion needs attention") }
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
        // Amber marks an insertion the user can still save; red is reserved for
        // recording and recognition errors.
        if state.hudNeedsAction { return .orange }
        if state.hudIsError { return .red }
        switch state.phase {
        case .recording: return .red
        case .transcribing, .inserting: return .orange
        case .idle: return state.hudMessage.isEmpty ? .secondary : .green
        }
    }

    private var detailColor: Color {
        if state.hudNeedsAction { return .orange.opacity(0.95) }
        return state.hudIsError ? Color.red.opacity(0.9) : Color.secondary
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
