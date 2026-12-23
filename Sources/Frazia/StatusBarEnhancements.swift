import AppKit
import Combine
import SwiftUI

// MARK: - Live Status Bar Icon (#211)

enum StatusBarVisualState: Equatable, Sendable {
    case idle
    case attention(hasSetupProblem: Bool)
    case recording(level: Float, elapsedSeconds: Int)
    case busy(step: Int)

    var requiresAnimationTimer: Bool {
        switch self {
        case .recording, .busy: return true
        case .idle, .attention: return false
        }
    }

    var animationInterval: TimeInterval? {
        switch self {
        case .recording: return 1.0 / 15.0 // <= 15 Hz while recording
        case .busy: return 0.14            // ~7 Hz while recognizing / inserting
        case .idle, .attention: return nil
        }
    }
}

enum StatusBarIconRenderer {
    static let barCount = 5

    static func formattedElapsed(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    /// Computes normalized 5-bar waveform heights in [0.18, 1.0] from the current input level.
    static func waveformBars(level: Float, phaseStep: Int) -> [CGFloat] {
        let clamped = level.isFinite ? CGFloat(min(1, max(0, level))) : 0
        let profile: [CGFloat] = [0.55, 0.85, 1.0, 0.82, 0.52]
        return (0..<barCount).map { index in
            let wave = 0.5 + 0.5 * sin(Double(phaseStep) * 0.45 + Double(index) * 1.15)
            let floor: CGFloat = 0.22
            let dynamic = clamped * profile[index] * (0.65 + 0.35 * CGFloat(wave))
            let subtleBreath = CGFloat(wave) * 0.12
            return min(1.0, max(floor, floor + dynamic + subtleBreath))
        }
    }

    @MainActor
    static func makeImage(
        for visualState: StatusBarVisualState,
        accessibilityLabel: String,
        reduceMotion: Bool,
        phaseStep: Int
    ) -> (image: NSImage?, title: String) {
        switch visualState {
        case .idle:
            let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: accessibilityLabel)
            image?.isTemplate = true
            return (image, "")

        case .attention:
            let size = NSSize(width: 20, height: 18)
            let image = NSImage(size: size, flipped: false) { rect in
                if let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 13.5, weight: .regular)) {
                    let symSize = symbol.size
                    let origin = NSPoint(
                        x: (rect.width - symSize.width) * 0.5 - 1,
                        y: (rect.height - symSize.height) * 0.5
                    )
                    symbol.isTemplate = true
                    NSColor.labelColor.set()
                    symbol.draw(in: NSRect(origin: origin, size: symSize), from: .zero, operation: .sourceOver, fraction: 1.0)
                }
                let dotRect = NSRect(x: rect.maxX - 6.5, y: rect.maxY - 6.5, width: 5.5, height: 5.5)
                Tone.attention.nsColor.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
                return true
            }
            image.isTemplate = false
            image.accessibilityDescription = accessibilityLabel
            return (image, "")

        case .recording(let level, let elapsedSeconds):
            let title = " " + formattedElapsed(elapsedSeconds)
            if reduceMotion {
                let image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: accessibilityLabel)?
                    .withSymbolConfiguration(.init(paletteColors: [Tone.recording.nsColor]))
                image?.isTemplate = false
                return (image, title)
            }
            let bars = waveformBars(level: level, phaseStep: phaseStep)
            let size = NSSize(width: 19, height: 16)
            let image = NSImage(size: size, flipped: false) { rect in
                let barWidth: CGFloat = 2.2
                let spacing: CGFloat = 1.6
                let totalWidth = CGFloat(bars.count) * barWidth + CGFloat(bars.count - 1) * spacing
                let startX = (rect.width - totalWidth) * 0.5
                let maxBarHeight: CGFloat = 13.0
                Tone.recording.nsColor.setFill()
                for (index, heightFactor) in bars.enumerated() {
                    let h = max(3.0, maxBarHeight * heightFactor)
                    let x = startX + CGFloat(index) * (barWidth + spacing)
                    let y = (rect.height - h) * 0.5
                    let path = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: barWidth, height: h), xRadius: 1.1, yRadius: 1.1)
                    path.fill()
                }
                return true
            }
            image.isTemplate = false
            image.accessibilityDescription = accessibilityLabel
            return (image, title)

        case .busy(let step):
            if reduceMotion {
                let image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: accessibilityLabel)
                image?.isTemplate = true
                return (image, "")
            }
            let size = NSSize(width: 18, height: 16)
            let image = NSImage(size: size, flipped: false) { rect in
                let dotSize: CGFloat = 3.2
                let spacing: CGFloat = 2.6
                let totalWidth = 3 * dotSize + 2 * spacing
                let startX = (rect.width - totalWidth) * 0.5
                let activeDot = step % 3
                for index in 0..<3 {
                    let x = startX + CGFloat(index) * (dotSize + spacing)
                    let lift: CGFloat = index == activeDot ? 1.8 : 0
                    let y = (rect.height - dotSize) * 0.5 + lift
                    let alpha: CGFloat = index == activeDot ? 1.0 : 0.42
                    NSColor.labelColor.withAlphaComponent(alpha).setFill()
                    NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dotSize, height: dotSize)).fill()
                }
                return true
            }
            image.isTemplate = true
            image.accessibilityDescription = accessibilityLabel
            return (image, "")
        }
    }
}

// MARK: - Status Bar Gestures (#212)

/// Debounces trackpad/mouse wheel scrolling over the status bar icon into at most one
/// language step per gesture, ignoring inertial momentum coasting.
struct StatusBarLanguageScroller: Sendable {
    let cooldown: TimeInterval
    let preciseThreshold: CGFloat
    private var accumulatedDelta: CGFloat = 0
    private var lastTriggerAt: Date?

    init(cooldown: TimeInterval = 0.35, preciseThreshold: CGFloat = 12) {
        self.cooldown = cooldown
        self.preciseThreshold = preciseThreshold
    }

    static func cycleOrder(recentCodes: [String], currentCode: String) -> [String] {
        let validCodes = Set(LanguageChoice.all.map(\.code))
        var result: [String] = ["auto"]
        for code in recentCodes where code != "auto" && validCodes.contains(code) && !result.contains(code) {
            result.append(code)
            if result.count >= 4 { break }
        }
        if currentCode != "auto", validCodes.contains(currentCode), !result.contains(currentCode) {
            result.append(currentCode)
        }
        if result.count < 2 {
            for fallback in ["ru", "en"] where !result.contains(fallback) {
                result.append(fallback)
            }
        }
        return result
    }

    mutating func reset() {
        accumulatedDelta = 0
    }

    /// Returns the next language code if this scroll event crosses the single-step threshold,
    /// or `nil` when ignored (momentum coasting, within cooldown, or below threshold).
    mutating func handleScroll(
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        isMomentum: Bool,
        phaseEnded: Bool,
        now: Date = Date(),
        currentCode: String,
        recentCodes: [String]
    ) -> String? {
        if phaseEnded {
            accumulatedDelta = 0
            return nil
        }
        guard !isMomentum else { return nil }
        if let last = lastTriggerAt, now.timeIntervalSince(last) < cooldown {
            accumulatedDelta = 0
            return nil
        }
        let stepDirection: Int
        if hasPreciseDeltas {
            accumulatedDelta += deltaY
            guard abs(accumulatedDelta) >= preciseThreshold else { return nil }
            stepDirection = accumulatedDelta > 0 ? -1 : 1
            accumulatedDelta = 0
        } else {
            guard abs(deltaY) >= 0.5 else { return nil }
            stepDirection = deltaY > 0 ? -1 : 1
        }
        let order = Self.cycleOrder(recentCodes: recentCodes, currentCode: currentCode)
        guard order.count > 1 else { return nil }
        let currentIndex = order.firstIndex(of: currentCode) ?? 0
        let nextIndex = (currentIndex + stepDirection + order.count) % order.count
        lastTriggerAt = now
        return order[nextIndex]
    }
}

/// Compact non-activating toast shown briefly below the status bar icon after a gesture.
@MainActor
final class StatusBarToastPanel {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(text: String, below statusButton: NSStatusBarButton?) {
        hideWork?.cancel()
        let content = HStack(spacing: 6) {
            Image(systemName: "globe")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Tone.accent.color)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))

        let host = NSHostingView(rootView: content)
        let size = host.fittingSize
        let window = panel ?? {
            let p = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.isReleasedWhenClosed = false
            panel = p
            return p
        }()
        window.contentView = host
        window.setContentSize(size)

        if let button = statusButton, let buttonWindow = button.window {
            let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            var origin = NSPoint(
                x: buttonFrame.midX - size.width * 0.5,
                y: buttonFrame.minY - size.height - 6
            )
            if let screen = buttonWindow.screen ?? NSScreen.main {
                let visible = screen.visibleFrame
                origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
                origin.y = max(origin.y, visible.minY + 8)
            }
            window.setFrameOrigin(origin)
        }

        window.alphaValue = 1
        window.orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        panel?.orderOut(nil)
    }
}

// MARK: - Live Microphone Level Meter in Classic NSMenu (#213)

/// Manages privacy-safe microphone monitoring inside NSMenu: starts only when the user
/// hovers/selects the microphone row or opens its submenu, never while recording or denied,
/// and stops immediately on unhighlight or menu close.
@MainActor
final class MenuMicrophoneMonitorCoordinator {
    private(set) var isMonitoringForMenu = false
    private var rowHighlighted = false
    private var submenuOpen = false

    private let canMonitor: () -> Bool
    private let startMonitor: () -> Void
    private let stopMonitor: () -> Void

    init(
        canMonitor: @escaping () -> Bool,
        startMonitor: @escaping () -> Void,
        stopMonitor: @escaping () -> Void
    ) {
        self.canMonitor = canMonitor
        self.startMonitor = startMonitor
        self.stopMonitor = stopMonitor
    }

    func setRowHighlighted(_ highlighted: Bool) {
        rowHighlighted = highlighted
        reconcile()
    }

    func setSubmenuOpen(_ open: Bool) {
        submenuOpen = open
        reconcile()
    }

    func menuDidClose() {
        rowHighlighted = false
        submenuOpen = false
        reconcile()
    }

    func restartIfActive() {
        guard isMonitoringForMenu else { return }
        stopMonitor()
        if canMonitor() {
            startMonitor()
        } else {
            isMonitoringForMenu = false
        }
    }

    private func reconcile() {
        let shouldMonitor = (rowHighlighted || submenuOpen) && canMonitor()
        if shouldMonitor, !isMonitoringForMenu {
            isMonitoringForMenu = true
            startMonitor()
        } else if !shouldMonitor, isMonitoringForMenu {
            isMonitoringForMenu = false
            stopMonitor()
        }
    }
}

/// Custom NSMenuItem view showing the active microphone name and a 10-segment live input meter.
@MainActor
final class MicrophoneMenuRowView: NSView {
    static let segmentCount = 10
    static let greenLimit = 7 // 7 / 10 == 70%

    private let titleText: String
    private let isAccessDenied: Bool
    private let isRowEnabled: Bool
    private var level: Float = 0
    private var hasLiveSignal = false
    private var isActive = false
    private var cancellables: Set<AnyCancellable> = []

    init(
        title: String,
        isAccessDenied: Bool,
        isEnabled: Bool,
        state: AppState,
        width: CGFloat = 310
    ) {
        self.titleText = title
        self.isAccessDenied = isAccessDenied
        self.isRowEnabled = isEnabled
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        self.autoresizingMask = [.width]

        setAccessibilityRole(.menuItem)
        updateAccessibility()

        state.$microphoneTestLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] next in
                guard let self else { return }
                self.level = next
                self.hasLiveSignal = next >= MicLevelVerdict.signalFloor
                self.updateAccessibility()
                self.needsDisplay = true
            }
            .store(in: &cancellables)

        state.$isTestingMicrophone
            .receive(on: DispatchQueue.main)
            .sink { [weak self] testing in
                guard let self else { return }
                self.isActive = testing
                if !testing {
                    self.level = 0
                    self.hasLiveSignal = false
                }
                self.updateAccessibility()
                self.needsDisplay = true
            }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { nil }

    override var allowsVibrancy: Bool { true }

    private func updateAccessibility() {
        let suffix: String
        if isAccessDenied {
            suffix = String(localized: "No access")
        } else if !isActive {
            suffix = String(localized: "Hover to check level")
        } else if hasLiveSignal {
            suffix = String(localized: "Signal detected")
        } else {
            suffix = String(localized: "Quiet")
        }
        setAccessibilityLabel("\(titleText), \(suffix)")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let highlighted = (enclosingMenuItem?.isHighlighted == true) && isRowEnabled
        let pillRect = bounds.insetBy(dx: 5, dy: 1)
        if highlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5).fill()
        }

        let primaryColor: NSColor = {
            if !isRowEnabled { return .disabledControlTextColor }
            return highlighted ? .selectedMenuItemTextColor : .labelColor
        }()
        let secondaryColor: NSColor = highlighted
            ? NSColor.selectedMenuItemTextColor.withAlphaComponent(0.75)
            : .secondaryLabelColor

        let font = NSFont.menuFont(ofSize: 0)
        let rightAreaWidth: CGFloat = isAccessDenied ? 88 : 76
        let textRect = NSRect(x: 14, y: 3, width: max(80, bounds.width - 14 - rightAreaWidth - 18), height: 18)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: primaryColor,
            .paragraphStyle: paragraph,
        ]
        (titleText as NSString).draw(in: textRect, withAttributes: attributes)

        // Right-side live meter or "No access" caption.
        if isAccessDenied {
            let deniedText = String(localized: "No access")
            let deniedAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: highlighted ? primaryColor : Tone.attention.nsColor,
            ]
            let deniedSize = (deniedText as NSString).size(withAttributes: deniedAttrs)
            let deniedOrigin = NSPoint(x: bounds.maxX - 24 - deniedSize.width, y: (bounds.height - deniedSize.height) * 0.5)
            (deniedText as NSString).draw(at: deniedOrigin, withAttributes: deniedAttrs)
        } else {
            let segWidth: CGFloat = 3.0
            let segSpacing: CGFloat = 2.0
            let totalWidth = CGFloat(Self.segmentCount) * segWidth + CGFloat(Self.segmentCount - 1) * segSpacing
            let startX = bounds.maxX - 24 - totalWidth
            let clamped = level.isFinite ? min(1, max(0, level)) : 0
            for index in 0..<Self.segmentCount {
                let threshold = Float(index + 1) / Float(Self.segmentCount)
                let lit = isActive && clamped >= threshold - (0.5 / Float(Self.segmentCount))
                let segHeight: CGFloat = lit ? 10.0 : 5.0
                let x = startX + CGFloat(index) * (segWidth + segSpacing)
                let y = (bounds.height - segHeight) * 0.5
                let color: NSColor
                if lit {
                    if highlighted {
                        color = .selectedMenuItemTextColor
                    } else {
                        color = index < Self.greenLimit ? Tone.success.nsColor : Tone.attention.nsColor
                    }
                } else {
                    color = secondaryColor.withAlphaComponent(0.28)
                }
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: segWidth, height: segHeight), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        // Submenu chevron on far right to match standard NSMenu items.
        if let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) {
            let chevronSize = chevron.size
            let chevronRect = NSRect(
                x: bounds.maxX - 18,
                y: (bounds.height - chevronSize.height) * 0.5,
                width: chevronSize.width,
                height: chevronSize.height
            )
            chevron.isTemplate = true
            secondaryColor.set()
            chevron.draw(in: chevronRect, from: .zero, operation: .sourceOver, fraction: 0.9)
        }
    }
}
