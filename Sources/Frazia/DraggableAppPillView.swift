import AppKit
import SwiftUI

/// Draggable app pill that initiates a native macOS file-URL drag session for
/// `Bundle.main.bundleURL` inside a non-activating floating panel without
/// stealing focus from System Settings.
///
/// Built in pure AppKit (no nested `NSHostingView`) with an explicit fixed
/// height so clicks, hover highlights, and drag state changes can never trigger
/// `NSHostingView` Auto Layout window-sizing feedback loops on the host panel.
struct DraggableAppPillView: NSViewRepresentable {
    static let pillHeight: CGFloat = 40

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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DraggableAppBundleNSView, context: Context) -> CGSize? {
        CGSize(
            width: proposal.width ?? 360,
            height: proposal.height ?? Self.pillHeight
        )
    }
}

final class DraggableAppBundleNSView: NSView, NSDraggingSource {
    var appName: String
    var bundleURL: URL
    var appIcon: NSImage
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((NSDragOperation) -> Void)?
    var onTappedWithoutDrag: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let gripView = NSImageView()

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
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: DraggableAppPillView.pillHeight))

        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 6
        iconView.layer?.masksToBounds = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        gripView.translatesAutoresizingMaskIntoConstraints = false
        gripView.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        gripView.contentTintColor = .tertiaryLabelColor
        gripView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        gripView.setAccessibilityElement(false)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(gripView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: gripView.leadingAnchor, constant: -8),

            gripView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            gripView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: DraggableAppPillView.pillHeight)
    }

    /// Required inside a `.nonactivatingPanel` so the very first click-and-drag
    /// starts the drag session while System Settings stays focused.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }

    /// Route all pointer hits inside our bounds directly to this NSView so
    /// subviews never swallow drag events.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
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
        updateLayerColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateLayerColors()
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
        let dragSnapshot = snapshotImage()
        isDragging = true
        updateLayerColors()
        window?.invalidateCursorRects(for: self)

        let item = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: dragSnapshot)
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
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        popClosedHandCursor()
        isDragging = false
        mouseDownPoint = nil
        didStartDrag = false
        updateLayerColors()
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
        iconView.image = appIcon
        titleLabel.stringValue = appName
        setAccessibilityLabel(String(localized: "Drag \(appName) into the list above"))
        updateLayerColors()
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fillAlpha: CGFloat = isHovered ? 0.96 : 0.84
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(fillAlpha).cgColor
            if isHovered || isDragging {
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
            } else {
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            }
            alphaValue = isDragging ? 0.55 : 1.0
        }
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
