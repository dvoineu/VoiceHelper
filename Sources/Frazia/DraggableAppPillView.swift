import AppKit
import SwiftUI

/// Draggable app pill that initiates a native macOS file-URL drag session for
/// `Bundle.main.bundleURL` inside a non-activating floating panel without
/// stealing focus from System Settings.
struct DraggableAppPillView: NSViewRepresentable {
    let appName: String
    let bundleURL: URL
    let appIcon: NSImage
    let onDragBegan: () -> Void
    let onDragEnded: (NSDragOperation) -> Void
    let onTappedWithoutDrag: () -> Void

    func makeNSView(context: Context) -> DraggableAppBundleNSView {
        let view = DraggableAppBundleNSView(
            appName: appName,
            bundleURL: bundleURL,
            appIcon: appIcon
        )
        view.onDragBegan = onDragBegan
        view.onDragEnded = onDragEnded
        view.onTappedWithoutDrag = onTappedWithoutDrag
        return view
    }

    func updateNSView(_ nsView: DraggableAppBundleNSView, context: Context) {
        nsView.appName = appName
        nsView.bundleURL = bundleURL
        nsView.appIcon = appIcon
        nsView.onDragBegan = onDragBegan
        nsView.onDragEnded = onDragEnded
        nsView.onTappedWithoutDrag = onTappedWithoutDrag
        nsView.refreshAppearance()
    }
}

final class DraggableAppBundleNSView: NSView, NSDraggingSource {
    var appName: String
    var bundleURL: URL
    var appIcon: NSImage
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((NSDragOperation) -> Void)?
    var onTappedWithoutDrag: (() -> Void)?

    private var hostingView: NSHostingView<DraggablePillContent>!
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var isHovered = false
    private var isDragging = false
    private var cursorPushed = false
    private var trackingArea: NSTrackingArea?

    init(appName: String, bundleURL: URL, appIcon: NSImage) {
        self.appName = appName
        self.bundleURL = bundleURL
        self.appIcon = appIcon
        super.init(frame: .zero)
        wantsLayer = true

        let host = NSHostingView(rootView: makeContent())
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        self.hostingView = host

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "Drag \(appName) into the list above"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Required inside a `.nonactivatingPanel` so the very first click-and-drag
    /// starts the drag session while System Settings stays focused.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }

    /// Route all pointer hits inside our bounds directly to this NSView so
    /// SwiftUI subviews never swallow drag events.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        pushClosedHandCursor()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag else { return }
        let current = convert(event.locationInWindow, from: nil)
        if let start = mouseDownPoint {
            let distance = hypot(current.x - start.x, current.y - start.y)
            guard distance >= 2 else { return }
        }
        didStartDrag = true
        isDragging = true
        refreshAppearance()
        window?.invalidateCursorRects(for: self)

        let item = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: snapshotImage())
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        onDragBegan?()
    }

    override func mouseUp(with event: NSEvent) {
        popClosedHandCursor()
        if !didStartDrag {
            onTappedWithoutDrag?()
        }
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        popClosedHandCursor()
        isDragging = false
        mouseDownPoint = nil
        didStartDrag = false
        refreshAppearance()
        window?.invalidateCursorRects(for: self)
        onDragEnded?(operation)
    }

    private func pushClosedHandCursor() {
        guard !cursorPushed else { return }
        NSCursor.closedHand.push()
        cursorPushed = true
    }

    private func popClosedHandCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }

    func refreshAppearance() {
        hostingView?.rootView = makeContent()
        setAccessibilityLabel(String(localized: "Drag \(appName) into the list above"))
    }

    private func makeContent() -> DraggablePillContent {
        DraggablePillContent(
            appName: appName,
            appIcon: appIcon,
            isHovered: isHovered,
            isDragging: isDragging
        )
    }

    private func snapshotImage() -> NSImage {
        let size = bounds.size
        guard size.width > 1, size.height > 1,
              let rep = bitmapImageRepForCachingDisplay(in: bounds) else {
            return appIcon
        }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}

private struct DraggablePillContent: View {
    let appName: String
    let appIcon: NSImage
    let isHovered: Bool
    let isDragging: Bool

    var body: some View {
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
            Image(systemName: "line.3.horizontal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.96 : 0.84))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovered || isDragging
                        ? Tone.accent.color.opacity(0.45)
                        : Color.primary.opacity(0.10),
                    lineWidth: 1
                )
        )
        .opacity(isDragging ? 0.55 : 1)
    }
}
