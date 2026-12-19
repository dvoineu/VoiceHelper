import AppKit
import SwiftUI

/// Orchestrates the animated handoff of a permission card from Onboarding or
/// Settings → General to a floating guide dock pinned to macOS System Settings,
/// and flies the card back on completion, cancel (`<`), or Settings close.
@MainActor
final class PermissionGuideCoordinator: ObservableObject {
    static let shared = PermissionGuideCoordinator()

    enum Phase: Equatable {
        case idle
        case openingSettings(PermissionGuideTarget)
        case flyingOut(PermissionGuideTarget)
        case attached(PermissionGuideTarget)
        case granted(PermissionGuideTarget)
        case returning(PermissionGuideTarget)

        var target: PermissionGuideTarget? {
            switch self {
            case .idle: return nil
            case .openingSettings(let t), .flyingOut(let t), .attached(let t), .granted(let t), .returning(let t):
                return t
            }
        }
    }

    enum PanelAppearance: Equatable {
        case card
        case dock
        case granted
    }

    private final class WeakAnchor {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var activeSourceID: String?
    @Published private(set) var appearance: PanelAppearance = .card
    @Published private(set) var allowAppDrop: Bool = true
    @Published private(set) var isDraggingApp: Bool = false
    @Published private(set) var showPostDropFallback: Bool = false
    @Published private(set) var isResettingEntry: Bool = false
    @Published private(set) var nudgeToken: Int = 0

    var activeTarget: PermissionGuideTarget? { phase.target }
    var isActive: Bool { phase != .idle }
    var activePanelFrame: CGRect? { panel?.frame }

    func isDetached(sourceID: String) -> Bool {
        guard activeSourceID == sourceID else { return false }
        switch phase {
        case .flyingOut, .attached, .granted, .returning:
            return true
        case .idle, .openingSettings:
            return false
        }
    }

    func isOpening(sourceID: String) -> Bool {
        activeSourceID == sourceID && phase == .openingSettings(activeTarget ?? .accessibility)
    }

    func isAnotherCardActive(excluding sourceID: String) -> Bool {
        guard isActive, let activeSourceID else { return false }
        return activeSourceID != sourceID
    }

    private let tracker: any SystemSettingsTracking
    private let openSettings: (Permissions.Pane) -> Void
    private let checkGranted: (PermissionGuideTarget) -> Bool
    private let resetAccessibility: () async -> Bool
    private let reduceMotionProvider: () -> Bool
    private let screenProvider: () -> [OverlayScreen]
    private let bundleURLProvider: () -> URL

    private var anchors: [String: WeakAnchor] = [:]
    private var panel: PermissionGuideWindow?
    private var sessionTask: Task<Void, Never>?
    private var postDropTask: Task<Void, Never>?
    private var currentOnReset: (() -> Void)?
    private var currentOnGranted: (() -> Void)?
    private var lastKnownSourceRect: CGRect?
    private weak var lastKnownSourceWindow: NSWindow?
    private var sessionID = UUID()

    init(
        tracker: (any SystemSettingsTracking)? = nil,
        openSettings: @escaping (Permissions.Pane) -> Void = { Permissions.openSystemSettings($0) },
        checkGranted: @escaping (PermissionGuideTarget) -> Bool = { target in
            switch target {
            case .microphone: return Permissions.microphoneAuthorized
            case .accessibility: return Permissions.accessibilityTrusted
            }
        },
        resetAccessibility: @escaping () async -> Bool = {
            await Permissions.resetAccessibilityForGuidedSetupAsync()
        },
        reduceMotionProvider: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
        screenProvider: @escaping () -> [OverlayScreen] = {
            NSScreen.screens.map { OverlayScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        },
        bundleURLProvider: @escaping () -> URL = { Bundle.main.bundleURL }
    ) {
        self.tracker = tracker ?? LiveSystemSettingsTracker()
        self.openSettings = openSettings
        self.checkGranted = checkGranted
        self.resetAccessibility = resetAccessibility
        self.reduceMotionProvider = reduceMotionProvider
        self.screenProvider = screenProvider
        self.bundleURLProvider = bundleURLProvider
    }

    // MARK: - Source Anchors

    func registerAnchor(_ view: NSView, for sourceID: String) {
        anchors[sourceID] = WeakAnchor(view)
    }

    func unregisterAnchor(_ view: NSView, for sourceID: String) {
        if anchors[sourceID]?.view === view {
            anchors.removeValue(forKey: sourceID)
        }
    }

    func currentSourceGeometry(for sourceID: String) -> (rect: CGRect, window: NSWindow)? {
        guard let view = anchors[sourceID]?.view,
              let window = view.window,
              window.isVisible else {
            return nil
        }
        let inWindow = view.convert(view.bounds, to: nil)
        let inScreen = window.convertToScreen(inWindow)
        guard inScreen.width > 10, inScreen.height > 10 else { return nil }
        return (inScreen, window)
    }

    // MARK: - Lifecycle

    func start(
        target: PermissionGuideTarget,
        sourceID: String,
        allowAppDrop: Bool? = nil,
        onResetRequested: (() -> Void)? = nil,
        onGranted: (() -> Void)? = nil
    ) {
        if checkGranted(target) {
            onGranted?()
            return
        }

        cancelImmediate()

        let effectiveDrop = (allowAppDrop ?? target.supportsAppDrop)
            && target.supportsAppDrop
            && bundleURLProvider().pathExtension == "app"

        let currentSession = UUID()
        sessionID = currentSession
        activeSourceID = sourceID
        self.allowAppDrop = effectiveDrop
        currentOnReset = onResetRequested
        currentOnGranted = onGranted
        isDraggingApp = false
        showPostDropFallback = false
        isResettingEntry = false
        appearance = .card
        phase = .openingSettings(target)

        if let initial = currentSourceGeometry(for: sourceID) {
            lastKnownSourceRect = initial.rect
            lastKnownSourceWindow = initial.window
        } else {
            lastKnownSourceRect = nil
            lastKnownSourceWindow = nil
        }

        let settingsAlreadyVisible = tracker.currentSnapshot() != nil
        openSettings(target.pane)

        sessionTask = Task { @MainActor [weak self] in
            await self?.runSession(
                sessionID: currentSession,
                target: target,
                sourceID: sourceID,
                settingsAlreadyVisible: settingsAlreadyVisible
            )
        }
    }

    func returnToSource() {
        guard let target = activeTarget else { return }
        switch phase {
        case .returning, .idle:
            return
        case .openingSettings:
            cancelImmediate()
            return
        case .flyingOut, .attached, .granted:
            break
        }

        let currentSession = sessionID
        sessionTask?.cancel()
        postDropTask?.cancel()
        sessionTask = Task { @MainActor [weak self] in
            await self?.performReturn(sessionID: currentSession, target: target, activateSource: true)
        }
    }

    func cancel(ifSourcePrefix prefix: String) {
        guard let activeSourceID, activeSourceID.hasPrefix(prefix) else { return }
        cancelImmediate()
    }

    func cancelImmediate() {
        sessionID = UUID()
        sessionTask?.cancel()
        sessionTask = nil
        postDropTask?.cancel()
        postDropTask = nil
        let oldPanel = panel
        panel = nil
        oldPanel?.orderOut(nil)
        phase = .idle
        activeSourceID = nil
        appearance = .card
        isDraggingApp = false
        showPostDropFallback = false
        isResettingEntry = false
        currentOnReset = nil
        currentOnGranted = nil
        lastKnownSourceRect = nil
        lastKnownSourceWindow = nil
    }

    // MARK: - Drag & Fallback Callbacks

    func handleDragBegan() {
        isDraggingApp = true
        postDropTask?.cancel()
    }

    func handleDragEnded(_ operation: NSDragOperation) {
        isDraggingApp = false
        guard case .attached(.accessibility) = phase else { return }
        let currentSession = sessionID
        postDropTask?.cancel()
        postDropTask = Task { @MainActor [weak self] in
            // Give Touch ID / password authentication a moment before showing
            // the "Already in the list?" fallback hint.
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard let self, !Task.isCancelled, self.sessionID == currentSession else { return }
            while self.tracker.isSystemAuthActive() {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled || self.sessionID != currentSession { return }
            }
            guard case .attached(.accessibility) = self.phase,
                  !self.checkGranted(.accessibility) else { return }
            withAnimation(.easeInOut(duration: 0.22)) {
                self.showPostDropFallback = true
            }
            self.repositionPanelToCurrentSettings(animated: true)
        }
    }

    func handlePillTappedWithoutDrag() {
        nudgeToken &+= 1
    }

    func handleResetEntryTapped() {
        guard !isResettingEntry, case .attached(.accessibility) = phase else { return }
        let currentSession = sessionID
        isResettingEntry = true
        currentOnReset?()
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.resetAccessibility()
            guard self.sessionID == currentSession else { return }
            self.isResettingEntry = false
            withAnimation(.easeInOut(duration: 0.2)) {
                self.showPostDropFallback = false
            }
            self.repositionPanelToCurrentSettings(animated: true)
            self.nudgeToken &+= 1
        }
    }

    // MARK: - Session Orchestration

    private func runSession(
        sessionID: UUID,
        target: PermissionGuideTarget,
        sourceID: String,
        settingsAlreadyVisible: Bool
    ) async {
        // 1. Wait for System Settings window to appear on screen.
        guard let initialSnapshot = await waitForSystemSettings(
            sessionID: sessionID,
            alreadyVisible: settingsAlreadyVisible
        ) else {
            guard self.sessionID == sessionID else { return }
            cancelImmediate()
            return
        }

        // If the user already granted permission before animation starts, finish cleanly.
        if checkGranted(target) {
            guard self.sessionID == sessionID else { return }
            let onGranted = currentOnGranted
            cancelImmediate()
            onGranted?()
            return
        }

        let screens = screenProvider()

        // 2. Slide Frazia's window aside only if System Settings overlaps it.
        var startRect: CGRect
        if let geom = currentSourceGeometry(for: sourceID) {
            lastKnownSourceWindow = geom.window
            if let companion = PermissionGuidePlacement.companionWindowFrame(
                sourceFrame: geom.window.frame,
                avoiding: initialSnapshot.frame,
                screens: screens
            ) {
                let deltaX = companion.origin.x - geom.window.frame.origin.x
                let deltaY = companion.origin.y - geom.window.frame.origin.y
                if reduceMotionProvider() {
                    geom.window.setFrame(companion, display: true)
                } else {
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.24
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        geom.window.animator().setFrame(companion, display: true)
                    }, completionHandler: nil)
                    try? await Task.sleep(nanoseconds: 140_000_000)
                    guard !Task.isCancelled, self.sessionID == sessionID else { return }
                }
                startRect = geom.rect.offsetBy(dx: deltaX, dy: deltaY)
            } else {
                startRect = geom.rect
            }
            lastKnownSourceRect = startRect
        } else if let cached = lastKnownSourceRect {
            startRect = cached
        } else {
            // No visible source card to fly from; stay clean.
            guard self.sessionID == sessionID else { return }
            cancelImmediate()
            return
        }

        let latestSnapshot = tracker.currentSnapshot() ?? initialSnapshot
        let targetRect = PermissionGuidePlacement.dockFrame(
            for: latestSnapshot.frame,
            height: desiredDockHeight(for: target),
            screens: screens
        )

        // 3. Spawn floating panel over the exact source card and swap the slot to dashed placeholder.
        let guideWindow = makePanel(initialFrame: startRect, target: target)
        panel = guideWindow

        if reduceMotionProvider() {
            appearance = .dock
            applyPanelFrame(targetRect, to: guideWindow)
            guideWindow.alphaValue = 0
            guideWindow.orderFront(nil)
            phase = .flyingOut(target)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                guideWindow.animator().alphaValue = 1
            }, completionHandler: nil)
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled, self.sessionID == sessionID else { return }
        } else {
            appearance = .card
            applyPanelFrame(startRect, to: guideWindow)
            guideWindow.alphaValue = 1
            guideWindow.orderFront(nil)
            phase = .flyingOut(target)

            // Let SwiftUI present one frame of the card before morphing into the dock.
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, self.sessionID == sessionID else { return }

            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                appearance = .dock
            }
            await animatePanelFrame(
                guideWindow,
                from: startRect,
                to: targetRect,
                duration: 0.40,
                sessionID: sessionID
            )
            guard !Task.isCancelled, self.sessionID == sessionID else { return }
        }

        phase = .attached(target)
        await trackSystemSettingsAndPermission(sessionID: sessionID, target: target)
    }

    private func waitForSystemSettings(sessionID: UUID, alreadyVisible: Bool) async -> SystemSettingsWindowSnapshot? {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if Task.isCancelled || self.sessionID != sessionID { return nil }
            if let snapshot = tracker.currentSnapshot() {
                if !alreadyVisible {
                    // Let freshly launched System Settings finish positioning & pane navigation.
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    if Task.isCancelled || self.sessionID != sessionID { return nil }
                    return tracker.currentSnapshot() ?? snapshot
                }
                return snapshot
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return nil
    }

    private func trackSystemSettingsAndPermission(sessionID: UUID, target: PermissionGuideTarget) async {
        var missingTicks = 0
        var permissionTick = 0
        var wasHiddenForOcclusion = false

        while !Task.isCancelled && self.sessionID == sessionID {
            // Check permission roughly every 250ms (every 8 * 33ms).
            if permissionTick % 8 == 0 && checkGranted(target) {
                await completeWithSuccess(sessionID: sessionID, target: target)
                return
            }
            permissionTick &+= 1

            if let snapshot = tracker.currentSnapshot() {
                missingTicks = 0
                let hidden = snapshot.isOccludedByUnrelatedWindow && !tracker.isAllowedAppFrontmost()
                if let panel {
                    if hidden != wasHiddenForOcclusion {
                        wasHiddenForOcclusion = hidden
                        panel.ignoresMouseEvents = hidden
                        NSAnimationContext.runAnimationGroup({ ctx in
                            ctx.duration = 0.14
                            panel.animator().alphaValue = hidden ? 0 : 1
                        }, completionHandler: nil)
                    }
                    let desired = PermissionGuidePlacement.dockFrame(
                        for: snapshot.frame,
                        height: desiredDockHeight(for: target),
                        screens: screenProvider()
                    )
                    if !framesApproximatelyEqual(desired, panel.frame) {
                        applyPanelFrame(desired, to: panel)
                    }
                }
            } else if !tracker.isSystemAuthActive() {
                missingTicks += 1
                if missingTicks >= 4 {
                    // System Settings was closed, minimized, or moved off this Space.
                    await performReturn(sessionID: sessionID, target: target, activateSource: false)
                    return
                }
            }

            try? await Task.sleep(nanoseconds: 33_000_000)
        }
    }

    private func completeWithSuccess(sessionID: UUID, target: PermissionGuideTarget) async {
        guard self.sessionID == sessionID else { return }
        postDropTask?.cancel()
        phase = .granted(target)
        showPostDropFallback = false
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            appearance = .granted
        }
        repositionPanelToCurrentSettings(animated: true)
        currentOnGranted?()

        try? await Task.sleep(nanoseconds: reduceMotionProvider() ? 250_000_000 : 480_000_000)
        guard !Task.isCancelled, self.sessionID == sessionID else { return }
        await performReturn(sessionID: sessionID, target: target, activateSource: true)
    }

    private func performReturn(sessionID: UUID, target: PermissionGuideTarget, activateSource: Bool) async {
        guard self.sessionID == sessionID else { return }
        phase = .returning(target)

        let sourceWindow = activeSourceID.flatMap { currentSourceGeometry(for: $0)?.window } ?? lastKnownSourceWindow
        let destinationRect = activeSourceID.flatMap { currentSourceGeometry(for: $0)?.rect } ?? lastKnownSourceRect

        if let panel, let destinationRect, panel.alphaValue > 0.05 {
            if reduceMotionProvider() {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.14
                    panel.animator().alphaValue = 0
                }, completionHandler: nil)
                try? await Task.sleep(nanoseconds: 140_000_000)
            } else {
                withAnimation(.easeInOut(duration: 0.24)) {
                    appearance = .card
                }
                await animatePanelFrame(
                    panel,
                    from: panel.frame,
                    to: destinationRect,
                    duration: 0.34,
                    sessionID: sessionID
                )
            }
        }

        guard self.sessionID == sessionID else { return }
        cancelImmediate()

        if activateSource, let sourceWindow, sourceWindow.isVisible {
            NSApp?.activate(ignoringOtherApps: true)
            sourceWindow.makeKeyAndOrderFront(nil)
        }
    }

    private func repositionPanelToCurrentSettings(animated: Bool) {
        guard let target = activeTarget,
              let panel,
              let snapshot = tracker.currentSnapshot() else {
            return
        }
        let targetFrame = PermissionGuidePlacement.dockFrame(
            for: snapshot.frame,
            height: desiredDockHeight(for: target),
            screens: screenProvider()
        )
        if animated && !reduceMotionProvider() {
            let start = panel.frame
            let currentSession = sessionID
            Task { @MainActor [weak self, weak panel] in
                guard let self, let panel else { return }
                await self.animatePanelFrame(
                    panel,
                    from: start,
                    to: targetFrame,
                    duration: 0.18,
                    sessionID: currentSession
                )
            }
        } else {
            applyPanelFrame(targetFrame, to: panel)
        }
    }

    private func applyPanelFrame(_ frame: CGRect, to window: PermissionGuideWindow) {
        window.lockedFrame = frame
        window.setFrame(frame, display: true)
    }

    private func desiredDockHeight(for target: PermissionGuideTarget) -> CGFloat {
        if appearance == .granted {
            return PermissionGuidePlacement.dockHeightGranted
        }
        if target == .accessibility && allowAppDrop {
            return showPostDropFallback
                ? PermissionGuidePlacement.dockHeightDragWithFallback
                : PermissionGuidePlacement.dockHeightDrag
        }
        return PermissionGuidePlacement.dockHeightToggle
    }

    private func makePanel(initialFrame: CGRect, target: PermissionGuideTarget) -> PermissionGuideWindow {
        let window = PermissionGuideWindow(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isFloatingPanel = true
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true

        let host = PermissionGuideHostingView(
            rootView: PermissionGuidePanelView(
                coordinator: self,
                target: target,
                appName: Self.appDisplayName,
                bundleURL: bundleURLProvider(),
                appIcon: NSApplication.shared.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
            )
        )
        host.autoresizingMask = [.width, .height]
        host.frame = CGRect(origin: .zero, size: initialFrame.size)
        window.lockedFrame = initialFrame
        window.contentView = host
        return window
    }

    private func animatePanelFrame(
        _ panel: PermissionGuideWindow,
        from start: CGRect,
        to end: CGRect,
        duration: TimeInterval,
        sessionID: UUID
    ) async {
        let startTime = CACurrentMediaTime()
        let frameIntervalNs: UInt64 = 8_000_000 // ~120 Hz
        while !Task.isCancelled && self.sessionID == sessionID {
            let elapsed = CACurrentMediaTime() - startTime
            let progress = duration > 0 ? CGFloat(min(1, elapsed / duration)) : 1
            let rect = PermissionGuidePlacement.interpolatedRect(from: start, to: end, progress: progress)
            applyPanelFrame(rect, to: panel)
            if progress >= 1 { break }
            try? await Task.sleep(nanoseconds: frameIntervalNs)
        }
    }

    private func framesApproximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.origin.x - b.origin.x) < 0.5
            && abs(a.origin.y - b.origin.y) < 0.5
            && abs(a.size.width - b.size.width) < 0.5
            && abs(a.size.height - b.size.height) < 0.5
    }

    static var appDisplayName: String {
        if let display = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !display.isEmpty {
            return display
        }
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
            return name
        }
        let stem = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "Frazia" : stem
    }
}

// MARK: - Non-Activating Floating Window & First-Mouse Hosting View

private final class PermissionGuideWindow: NSPanel {
    /// Explicit frame owned by `PermissionGuideCoordinator`. Prevents AppKit or
    /// `NSHostingView` Auto Layout from ever resizing or shifting the panel.
    var lockedFrame: CGRect?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        lockedFrame ?? frameRect
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(lockedFrame ?? frameRect, display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(lockedFrame ?? frameRect, display: displayFlag, animate: animateFlag)
    }

    override func setContentSize(_ size: NSSize) {
        super.setContentSize(lockedFrame?.size ?? size)
    }
}

private final class PermissionGuideHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        // Coordinator owns `panel.frame` explicitly; never let SwiftUI state
        // updates (hover/click/nudge) resize the floating panel via Auto Layout.
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

// MARK: - Anchor View

/// Registers a SwiftUI permission card's live AppKit view with
/// `PermissionGuideCoordinator` so flights start and land pixel-accurately.
struct PermissionCardAnchor: NSViewRepresentable {
    let id: String
    let coordinator: PermissionGuideCoordinator

    func makeNSView(context: Context) -> AnchorNSView {
        let view = AnchorNSView(id: id, coordinator: coordinator)
        coordinator.registerAnchor(view, for: id)
        return view
    }

    func updateNSView(_ nsView: AnchorNSView, context: Context) {
        if nsView.anchorID != id {
            coordinator.unregisterAnchor(nsView, for: nsView.anchorID)
            nsView.anchorID = id
            coordinator.registerAnchor(nsView, for: id)
        }
    }

    static func dismantleNSView(_ nsView: AnchorNSView, coordinator: ()) {
        nsView.coordinator?.unregisterAnchor(nsView, for: nsView.anchorID)
    }

    final class AnchorNSView: NSView {
        var anchorID: String
        weak var coordinator: PermissionGuideCoordinator?

        init(id: String, coordinator: PermissionGuideCoordinator) {
            self.anchorID = id
            self.coordinator = coordinator
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }
}

// MARK: - Floating Panel SwiftUI Content

private struct PermissionGuidePanelView: View {
    @ObservedObject var coordinator: PermissionGuideCoordinator
    let target: PermissionGuideTarget
    let appName: String
    let bundleURL: URL
    let appIcon: NSImage

    @State private var arrowLifted = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )

            Group {
                switch coordinator.appearance {
                case .card:
                    cardPreview
                        .transition(.opacity)
                case .dock:
                    dockContent
                        .transition(.opacity)
                case .granted:
                    grantedContent
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: coordinator.nudgeToken) { _ in
            triggerArrowNudge()
        }
        .onChange(of: coordinator.isDraggingApp) { dragging in
            withAnimation(.easeInOut(duration: 0.2)) {
                arrowLifted = dragging
            }
        }
    }

    private var cardPreview: some View {
        HStack(spacing: 14) {
            PermissionIconBadge(target: target)
            VStack(alignment: .leading, spacing: 3) {
                Text(target == .microphone ? String(localized: "Microphone") : String(localized: "Accessibility"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(target == .microphone
                     ? String(localized: "Let Frazia hear your voice when you dictate.")
                     : String(localized: "Let Frazia insert text where you are typing."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
        }
    }

    private var dockContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if coordinator.allowAppDrop {
                    Image(systemName: "arrowshape.up.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Tone.accent.color)
                        .offset(y: arrowLifted ? -4 : 0)
                        .padding(.leading, 38)
                        .accessibilityHidden(true)
                    Text(String(localized: "Drag \(appName) into the list above"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Image(systemName: "switch.2")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Tone.accent.color)
                        .padding(.leading, 38)
                        .accessibilityHidden(true)
                    Text(String(localized: "Turn \(appName) on in the list above"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button {
                    coordinator.returnToSource()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Return to Frazia"))
                .accessibilityLabel(String(localized: "Return to Frazia"))

                if coordinator.allowAppDrop {
                    DraggableAppPillView(
                        appName: appName,
                        bundleURL: bundleURL,
                        appIcon: appIcon,
                        onDragBegan: { coordinator.handleDragBegan() },
                        onDragEnded: { coordinator.handleDragEnded($0) },
                        onTappedWithoutDrag: { coordinator.handlePillTappedWithoutDrag() }
                    )
                    .frame(height: 40)
                } else {
                    nonDraggableRowPreview
                        .frame(height: 40)
                }
            }

            if coordinator.showPostDropFallback && target == .accessibility {
                Divider()
                HStack(spacing: 10) {
                    Text(String(localized: "Already in the list? Turn \(appName) on above, or clear the outdated entry."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(String(localized: "Reset Entry")) {
                        coordinator.handleResetEntryTapped()
                    }
                    .controlSize(.small)
                    .disabled(coordinator.isResettingEntry)
                }
            }
        }
    }

    private var nonDraggableRowPreview: some View {
        HStack(spacing: 10) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(appName)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            ZStack(alignment: .trailing) {
                Capsule()
                    .fill(Tone.accent.color)
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.84))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }

    private var grantedContent: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 24))
                .foregroundStyle(Tone.success.color)
            Text(String(localized: "Access granted"))
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 8)
    }

    private func triggerArrowNudge() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            arrowLifted = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            withAnimation(.easeInOut(duration: 0.20)) {
                arrowLifted = false
            }
        }
    }
}
